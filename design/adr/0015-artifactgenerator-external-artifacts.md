# ADR 0015: Per-app ExternalArtifacts from an ArtifactGenerator

## Context

Every Flux `Kustomization` in the cluster (53 `ks.yaml` files, ~86 Kustomization objects) read
from **one** shared source: `GitRepository/k8s-homeops` in `flux-system`, created by the
`FluxInstance` sync spec ([ADR 0003](0003-bootstrap-with-helmfile-and-mise.md)). A single
GitRepository has a single revision, so **any** push to `main` bumps that revision and marks
**every** Kustomization for reconciliation, regardless of which app actually changed. There is no
per-app source isolation and no per-app revision: a one-line change to one app re-runs the whole
fleet, and the source digest tells you nothing about which app moved.

Flux 2.7+ (RFC-0012) introduced the `ExternalArtifact` source API and the **source-watcher**
controller, and the Flux Operator ships an `ArtifactGenerator`
(`source.extensions.fluxcd.io/v1beta1`) that **decomposes** a single `GitRepository` into one
`ExternalArtifact` per sub-path. This lets each app reconcile from an artifact scoped to its own
directory, with its own revision, while the Git source remains the single upstream input.

## Decision

Insert an `ArtifactGenerator` between the existing `GitRepository` and the leaf Kustomizations.
The Git source stays as the generator's **input**; each leaf `ks.yaml` flips its `sourceRef` from
`GitRepository/k8s-homeops` to its own in-cluster `ExternalArtifact`. `path:`, `components:`,
`postBuild:`, `dependsOn:`, and `healthCheckExprs:` are left byte-for-byte unchanged, so the
migration is behaviour-neutral for workloads (verified with `flate`: zero modified or removed
rendered resources).

Concretely:

- **Enable source-watcher.** Add `source-watcher` to the `FluxInstance` components and bump the
  flux-operator / flux-instance charts to `0.64.0` (the floor that ships the component and the
  `source.extensions.fluxcd.io` CRDs).
- **One generator, dynamic discovery.** A single `ArtifactGenerator` named `apps` in `flux-system`
  with `pathPattern: "@repo/kubernetes/apps/{namespace}/{app}"` emits one `ExternalArtifact` per
  app directory, named `{app}`, in `flux-system`. Each artifact copies its own app directory
  **and** `kubernetes/components/` so the relative `../../../../components/*` paths in `components:`
  resolve inside the artifact. New apps get an artifact automatically.
- **Flip the leaves.** Every `ks.yaml` under `kubernetes/apps/**` except the flux stack points at
  `kind: ExternalArtifact, name: <app>, namespace: flux-system`. Because the artifacts live in
  `flux-system`, only the `kind` and `name` change.
- **The generator-bearing stacks stay on Git.** `flux-operator` and `flux-instance` keep
  `GitRepository/k8s-homeops`: source-watcher and the generator manifest live inside the
  flux-instance stack, so reconciling them from an artifact they are themselves responsible for
  producing would be a bootstrap cycle. `flux-webhook` has no such cycle (it `dependsOn`
  flux-instance and gateways, so by the time it reconciles the generator is up and the `flux`
  artifact exists), so it reads from `ExternalArtifact/flux` like any other leaf, with
  `retryInterval` covering the first-apply race.
- **Capture names must be valid.** `pathPattern` matches every directory at the `{namespace}/{app}`
  depth and has **no discovery-level exclude**; a captured directory name that violates Kubernetes
  label-value rules (e.g. a leading underscore) fails the whole generator terminally. The two
  offending trees were restructured out of that depth:
  - `kubernetes/apps/_global/` (clusterwide PriorityClasses and `CiliumClusterwideNetworkPolicy`)
    moved to a **sibling** `kubernetes/cluster/` with `priorityclasses/` and `networkpolicies/`
    subdirectories. The sync `path` is repointed to `kubernetes`, with a `kubernetes/kustomization.yaml`
    admitting only `./cluster` and `./apps` (excluding `kubernetes/components/`, which are Kustomize
    Components and not directly applyable) and a `kubernetes/apps/kustomization.yaml` enumerating the
    namespaces. The cluster objects apply in the same root pass as the namespaces and their pre-Flux
    `_networkpolicies` — ordering intact.
  - `kubernetes/apps/media/_shared/` (the shared `library-nfs` PV/PVC) became a normal stack
    `kubernetes/apps/media/media/` mirroring `download/download`, with its own `ks.yaml`
    (`media-storage`); the media apps that mount `library-nfs` (agregarr, audiobookshelf, plex) now
    `dependsOn` it.
- **Cover the creation race.** A central `spec.retryInterval: 1m` is patched onto every child
  Kustomization via the existing `FluxInstance` kustomize patch, and the bootstrap `flux-instance`
  release gains a `postsync` hook that waits for the `artifactgenerators` CRD, applies the
  generator, and waits for it to go `Ready` before the root first reconciles.
- **Network and hardening parity.** source-watcher gets an artifact-server ingress policy (and the
  controllers an egress policy) mirroring source-controller's `:9090` pair, and is added to the
  controller patch set so it inherits the owner label, projected ServiceAccount token
  ([ADR 0012](0012-serviceaccount-token-automount-disabled.md)), and memory-only limits
  ([ADR 0010](0010-workload-resources-memory-limits.md)).

## Rationale

- **Per-app blast radius.** With one artifact per app, a commit touching one directory bumps only
  that artifact's revision, so only that app reconciles. The source digest now identifies what
  changed. This is the whole point of the change.
- **Dynamic over enumerated.** A single `pathPattern` means a new app needs no generator edit; the
  artifact appears when the directory does. The cost (captures must be valid names) is paid once by
  the two restructures above rather than on every future app.
- **Sibling `global`, not a Flux stack.** The clusterwide netpols must be applied **before** app
  netpols and workloads. Today the root applies all pre-Flux resources (namespaces, global netpols,
  per-app `_networkpolicies`) in one pass ahead of the leaf Kustomizations; keeping `global` in the
  root sync preserves that ordering. Promoting it to its own leaf Kustomization would let it race
  the app policies, which is why it stays a root-applied directory. Pointing the root at
  `kubernetes/` (via an explicit kustomization) keeps `global` in the root pass while moving it off
  the generator's `{namespace}/{app}` grid.
- **Git is still the source of truth.** The GitRepository remains the generator's only input and
  the artifacts are in-cluster `ExternalArtifact`s; there is no external OCI registry and no new
  credential surface. The webhook receiver still pokes the GitRepository, which cascades to the
  generator.
- **Retry + bootstrap hook** absorb the one new failure mode: a leaf Kustomization reconciling
  before its artifact exists. In steady state artifacts always precede the leaves; the guards only
  matter during a cold bootstrap.

## Consequences

- **A new control-plane dependency.** source-watcher is now on the critical path: if it is down or
  the generator stalls, no leaf app gets a fresh artifact. The flux stack deliberately stays on
  `GitRepository` so Flux itself can always reconcile and repair source-watcher independently.
- **Namespace auto-discovery is gone.** With the root sync pointed at `kubernetes/` and an explicit
  `kubernetes/apps/kustomization.yaml`, a **new namespace** must be added to that list (a new app
  within an existing namespace is still automatic via `pathPattern`). This is a small, explicit cost
  consistent with already hand-authoring each namespace's `kustomization.yaml` and `namespace.yaml`,
  and it keeps the whole tree offline-validatable by `flate` (unlike a root-patch injection, which
  `flate` cannot model).
- **Idle artifacts.** The generator emits a `flux` artifact (consumed by `flux-webhook`; the
  `flux-operator`/`flux-instance` stacks in the same directory stay on Git) and a `shelfarr`
  artifact (a stack present but not wired into its namespace `kustomization.yaml`, so nothing
  consumes it). The latter is valid and harmless, just unused.
- **Version floor.** The cluster now requires flux-operator/flux-instance `>= 0.64.0` and a Flux
  distribution new enough to serve `source.extensions.fluxcd.io`. Offline validation requires a
  `flate` that understands `ArtifactGenerator` (0.8.0 works).
- **`_global` relocated.** The `_`-prefixed clusterwide tree documented in the reference
  architecture moved to the sibling `kubernetes/cluster/` directory; the `_`-prefixed
  **in-app** `_networkpolicies` convention is unchanged (those sit below the `{app}` level and are
  invisible to discovery).
- **Bootstrap/runtime coupling.** The generator is applied both by the bootstrap `postsync` hook
  and, in steady state, by the flux-instance Flux Kustomization from Git. The two applies are
  idempotent (server-side apply), consistent with the bootstrap-reads-the-same-manifests principle
  ([ADR 0003](0003-bootstrap-with-helmfile-and-mise.md)).

## Alternatives considered

- **Keep the single GitRepository (status quo):** simplest, but every commit reconciles the whole
  fleet and no revision identifies what changed. The reconciliation coupling is the problem this
  ADR exists to remove.
- **Enumerate artifacts explicitly** (one `artifacts[]` entry per stack) instead of `pathPattern`:
  deterministic and immune to the underscore-capture failure, but ~53 hand-maintained entries that
  must be edited on every new app. The dynamic pattern plus two one-time restructures is less
  ongoing work.
- **OCI-push output mode** (generator pushes artifacts to a registry, apps consume `OCIRepository`):
  adds an external registry, credentials, and a network dependency for no benefit over in-cluster
  `ExternalArtifact`s in a single-cluster homelab.
- **Leave `_global` under `kubernetes/apps/`** and accept the generator failure, or rename it to a
  valid name in place: the former is a non-starter (terminal reconcile failure), the latter emits
  junk artifacts named `networkpolicies`/`priorityclasses`.
- **Clusterwide tree as a Kustomize Component injected into the root** via a FluxInstance
  `/spec/components` patch, keeping the sync at `kubernetes/apps` and preserving namespace
  auto-discovery: elegant, but `flate` cannot model the FluxInstance-synthesized root, so the global
  objects become unvalidatable offline. The explicit `kubernetes/kustomization.yaml` trades
  auto-discovery for a fully `flate`-renderable tree.
- **Promote `_global` to its own Flux Kustomization:** would decouple clusterwide netpol ordering
  from the root pass and let it race app policies; rejected to preserve "netpols before workloads."
