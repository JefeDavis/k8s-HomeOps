# ADR 0017: Dragonfly as the in-cluster cache/key-value store

## Context

A growing number of apps in the stack want a Redis-protocol cache or key-value store: a session
store, a job/queue broker, a rate-limit or fragment cache, a short-lived lookup table. Until now
each app that needed one either ran its own bundled Redis sidecar/subchart or did without. That has
the familiar downsides of a per-app datastore sprawl: N different Redis versions and configs to
patch, N securityContexts to harden to the cluster baseline, N backup/monitoring stories, and no
single reviewed pattern for "give this app a cache".

We want **one** way to provision a Redis-compatible datastore: operator-managed, declarative, and
hardened once, so an app gets a cache by adding a few lines rather than vendoring a datastore. The
open question was which engine and which operator.

The two realistic engines are **Redis** (or a community fork like Valkey) and **Dragonfly**.
Dragonfly is a from-scratch, Redis- and Memcached-wire-compatible datastore: a single multi-threaded
process that scales vertically across cores, with a drop-in `RESP`/Memcached surface, snapshotting,
and replication. It ships a first-class Kubernetes operator (`dragonflydb/dragonfly-operator`) that
reconciles a `Dragonfly` CRD into a StatefulSet, Service, PDB, and manages failover/replication.

## Decision

Run **Dragonfly** as the cluster's standard Redis-compatible datastore, provisioned through the
**dragonfly-operator**, and expose it to apps as a reusable Kustomize **component**.

Concrete shape:

- **Operator in `dragonfly-system`.** `kubernetes/apps/dragonfly-system/dragonfly-operator` installs
  the operator from the official OCI Helm chart
  (`oci://ghcr.io/dragonflydb/dragonfly-operator/helm/dragonfly-operator`), pinned by chart tag and
  image digest. The chart installs the `dragonflydb.io/v1alpha1` `Dragonfly` CRD. This follows the
  operator-only install pattern of `cloudnative-pg` and `kaniop`: the app dir ships just the
  operator, its PDB, and network policy.
- **Default instance image set at the operator, not per app.** The operator install sets
  `values.dragonflyImage` (rendered as `--dragonfly-image=<img>@sha256:…`), so every `Dragonfly`
  instance the operator creates uses one vetted, digest-pinned server image. Bumping the cache image
  cluster-wide is a one-line change in the HelmRelease; instance manifests omit `spec.image` and
  inherit it.
- **Apps consume a reusable component.** `kubernetes/components/dragonfly` stamps a hardened
  `Dragonfly` custom resource, mirroring the ergonomics of `components/kopiur`. An app opts in with
  `components: [../../../../components/dragonfly]` plus `postBuild.substitute` vars
  (`${APP}`, `${DRAGONFLY_REPLICAS}`, resource vars) and reaches its cache at
  `<name>.<ns>.svc.cluster.local:6379` over the mesh. The component defaults to an **ephemeral
  in-memory cache** (no snapshot PVC); durability is opt-in via `spec.snapshot` + `components/kopiur`.
- **Hardened to the cluster baseline.** The operator runs with the standard restricted
  securityContext, a projected (non-auto-mounted) ServiceAccount token because it genuinely calls the
  Kubernetes API ([ADR 0012](0012-serviceaccount-token-automount-disabled.md)), memory-only limits
  ([ADR 0010](0010-workload-resources-memory-limits.md)), `platform-high` priority as a reconciler
  ([ADR 0011](0011-priority-classes.md)), a PDB and topology spread
  ([ADR 0009](0009-ha-pdb-and-topology-spread.md)), and JSON logging
  ([ADR 0013](0013-structured-log-parsing-and-routing.md)). The kube-rbac-proxy metrics sidecar is
  disabled; the ServiceMonitor scrapes metrics directly because ambient mTLS plus a scoped
  CiliumNetworkPolicy already gate the endpoint. The component stamps the same restricted
  securityContext onto instances so they satisfy their consumer namespace's `restricted` Pod
  Security.

## Rationale

- **One hardened pattern beats per-app Redis sprawl.** The whole point is to provision a cache the
  same way every time. An operator + component means the securityContext, PDB, topology spread,
  metrics, backup hook, and image pin are written and reviewed once; an app gets a compliant
  datastore by adding a component line, not by vendoring and re-hardening a subchart.
- **Why Dragonfly over Redis/Valkey:**
  - **Vertical scale without clustering.** Redis is single-threaded; scaling throughput means Redis
    Cluster (sharding, slots, a cluster-aware client) or many instances. Dragonfly is multi-threaded
    in one process and saturates all cores on a node, so a single instance covers homelab load with
    no clustering machinery. This matches the cluster's bias toward the honest, least-moving-parts
    shape at this scale (the same reasoning as [ADR 0008](0008-loki-to-victoria-logs.md)).
  - **Lower memory footprint.** Dragonfly's data structures and snapshotting are more memory-efficient
    than Redis for the same dataset, which matters on a three-node homelab where RAM is the scarce
    resource and every workload carries a hard memory limit
    ([ADR 0010](0010-workload-resources-memory-limits.md)).
  - **Drop-in compatibility, no app changes.** It speaks the Redis `RESP` (and Memcached) protocol,
    so apps use their existing Redis client pointed at the Service. Adopting it is a connection-string
    change, not a code change, exactly the kind of cheap-migration lever that de-risked
    [ADR 0008](0008-loki-to-victoria-logs.md).
  - **A real operator with a clean CRD.** `dragonfly-operator` reconciles a single `Dragonfly` CRD
    into a StatefulSet and manages failover/replication, and ships an official digest-pinnable OCI
    chart. It fits the operator/instance model the cluster already uses for Postgres and identity,
    and lets the default server image be pinned centrally at the operator.
- **Fits the mesh model with no special-casing.** Operator→instance management and
  instance→instance replication (admin port `9999`) and client→cache traffic (`6379`) are all
  in-cluster and ride ztunnel mTLS under the ambient mesh
  ([ADR 0005](0005-istio-ambient-mesh-over-cilium.md)). The operator runs no admission webhook, so
  unlike `cloudnative-pg` it needs **no** PeerAuthentication port exemption; STRICT is satisfied by
  ztunnel transparently, and the datastore legitimately speaks plaintext behind it.

## Consequences

- **A new platform component to own.** The operator is one more reconciler to patch and keep pinned.
  It is single-replica (leader-elected) with a PDB and topology spread; losing it does not take down
  running caches, it only pauses reconciliation of `Dragonfly` resources.
- **Smaller ecosystem than Redis.** Redis has more years, more client edge-cases exercised, and more
  Stack-Overflow surface. Dragonfly is wire-compatible but a younger implementation; a rarely-used
  command or an exotic client assumption could differ. For cache/session/queue use this risk is low,
  and apps can fall back to a bundled Redis if they ever hit a genuine incompatibility.
- **Caches are ephemeral by default.** The component ships no snapshot PVC, so a pod restart drops the
  dataset. That is the correct default for a cache; apps needing durability must opt into
  `spec.snapshot` (ceph-block) and add `components/kopiur` for backup, and must tolerate cache-miss
  cold starts regardless.
- **Default image is pinned in one place.** Centralizing `--dragonfly-image` means a single bump
  updates every instance, which is the point, but it also means an instance cannot silently drift to a
  different server version. An app that truly needs a different version must set `spec.image`
  explicitly and owns that divergence.
- **Server image / securityContext tuning may be per-instance.** The component applies a non-root
  `runAsUser`/`fsGroup` (65532) so instances satisfy `restricted` Pod Security; the first real
  consumer validates the chosen uid against the pinned server image and the component is adjusted once
  if needed.

## Alternatives considered

- **Bundled per-app Redis (subchart/sidecar), status quo.** No new platform component, but it is
  exactly the sprawl this ADR removes: every app re-vendors, re-hardens, re-monitors, and
  independently patches its own datastore, with no shared backup or review surface.
- **Redis via an operator (e.g. spotahome/redis-operator or the Redis Enterprise operator).** Keeps
  the most mainstream engine, but to scale throughput still pulls in Redis Cluster/Sentinel topology,
  and the heavier operators carry far more surface than a homelab cache warrants. Dragonfly gets
  vertical scale and failover from one process and one CRD.
- **Valkey (community Redis fork).** A fine drop-in that resolves the Redis licensing concern, but it
  inherits Redis's single-threaded scaling model and clustering story. It would be the natural choice
  if wire-compatibility edge-cases ever bite Dragonfly; until then Dragonfly's efficiency and
  single-process scale win.
- **A hosted/managed cache.** Off the table for an air-gapped-by-preference home cluster;
  in-cluster and declarative is the whole operating model.
