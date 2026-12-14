---
name: add-app
description: >
  Add a new application to this Talos/Flux GitOps homelab (k8s-HomeOps). Owns the full
  convention set: the namespace-first directory layout, the HelmRelease + OCIRepository
  (bjw-s app-template) unit, the hardening baseline (securityContext, memory-only limits,
  no auto-mounted SA token, PDB/topology, priority classes), Cilium default-deny network
  policy, Gateway API ingress (internal vs external + Coraza WAF), Istio ambient mTLS,
  Rook-Ceph storage, Kopiur/Volsync PVC backup, CloudNativePG, SOPS + external-secrets,
  observability wiring, and Kustomization/namespace wiring. Invoke whenever adding, scaffolding,
  or reviewing a new app/workload/service in this cluster, or when asked what conventions,
  hardening, or security/network policies an app must carry. When in doubt, trigger.
allowed-tools: Read, Write, Edit, Bash, Grep, Glob
---

# Adding a new app to k8s-HomeOps

This repo is one Talos cluster reconciled by Flux from `kubernetes/apps`. Everything here is
declarative: **if it is not in git, it is not in the cluster.** Adding an app means adding files in
the exact convention below, wiring them into the parent namespace, and validating with `flate`.

The design rules this skill encodes are the ADRs in `design/adr/` and the
`design/reference-architecture.md`. Read the relevant ADR when a decision is unclear; this skill is
the operational distillation.

## 0. Before you start

Decide these up front; they determine which sections apply:

| Question                                                                     | Drives                        |
| ---------------------------------------------------------------------------- | ----------------------------- |
| Which namespace does it belong to? (`download`, `media`, `home`, `dev`, …)   | directory, Pod Security level |
| Stateless, or does it need a persistent config PVC?                          | §6 storage/backup             |
| Does it need a database (Postgres)?                                          | §6 cnpg                       |
| Must it be reachable from a browser? Internal LAN only, or internet-exposed? | §5 ingress + WAF              |
| Does it talk to anything outside the cluster (the internet, the NAS, MinIO)? | §4 network policy             |
| Does it need API-key/token secrets?                                          | §7 secrets                    |
| Does it emit JSON logs, or a known non-JSON format?                          | §8 observability              |

If you are unsure what a comparable existing app does, read one: `kubernetes/apps/download/sonarr`
(stateful + ingress + db + backup), `kubernetes/apps/download/recyclarr` (stateless cronjob),
`kubernetes/apps/media/plex` (external-facing + GPU + backup).

## 1. The layout (ADR 0002)

One app = one directory = one Flux `Kustomization`. Namespace-first:

```
kubernetes/apps/<namespace>/<app>/
├── ks.yaml                     # Flux Kustomization(s) — points path: at app/ ONLY
├── app/
│   ├── kustomization.yaml      # lists the resources below
│   ├── ocirepo.yaml            # the chart (OCIRepository, pinned)
│   ├── helmrelease.yaml        # the workload + all values
│   ├── externalsecret.yaml     # (optional) runtime-materialized secrets
│   ├── secret-<app>.sops.yaml  # (optional) SOPS-encrypted static secrets
│   ├── pvc.yaml                # (optional) extra PVCs (e.g. NFS mounts)
│   └── configmap.yaml          # (optional)
├── _networkpolicies/           # CiliumNetworkPolicies — OWNED BY THE PARENT NAMESPACE
│   ├── kustomization.yaml
│   └── <app>-egress-<target>.yaml
├── database/                   # (optional) cnpg Database/DatabaseRole + its ExternalSecret
└── exceptions/                 # (optional) Kyverno PolicyExceptions
```

**The `_`-prefix gotcha (read ADR 0002):** `_networkpolicies/` lives inside the app dir for
locality but is **not** reconciled by the app's `ks.yaml` (its `path:` points only at `app/`). It is
listed in the **parent namespace** `kustomization.yaml`'s _Pre Flux-Kustomizations_ block so policy
exists before the workload it governs. Suspending the app does not touch its policies; unwiring them
means editing the parent kustomization, not the app.

## 2. Scaffold the files

Create the directory and the files below. Use the real examples as the source of truth and keep the
field order and YAML anchors exactly.

### `ks.yaml` — the Flux Kustomization

Field order is standardized: `targetNamespace, interval, path, components, prune, sourceRef,
postBuild, wait, healthCheckExprs, dependsOn`. Use the `&app` anchor so the name is reused.

```yaml
---
# yaml-language-server: $schema=https://raw.githubusercontent.com/fluxcd-community/flux2-schemas/main/kustomization-kustomize-v1.json
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: &app <app>
  namespace: <namespace>
spec:
  targetNamespace: <namespace>
  interval: 1h
  path: "./kubernetes/apps/<namespace>/<app>/app"
  components: # OMIT if no backup
    - ../../../../components/kopiur
  prune: true
  sourceRef:
    kind: GitRepository
    name: k8s-homeops
    namespace: flux-system
  postBuild:
    substitute:
      APP: *app
      KOPIUR_CLAIM: <app>-config # only if using kopiur
      KOPIUR_CAPACITY: 20Gi # only if using kopiur
  wait: true
  dependsOn: # real runtime deps ONLY, never CRDs (ADR 0004)
    - name: rook-ceph-cluster
      namespace: rook-ceph
    - name: kopiur
      namespace: kopiur-system
```

`dependsOn` encodes **real runtime needs** (storage, gateways, mesh, kopiur, a database
Kustomization), **not** CRD availability — CRDs are installed at bootstrap, so CRD-ordering edges are
deliberately pruned (ADR 0004). `${DOMAIN}`, `${TIMEZONE}`, and cluster name come from the global
`cluster-secrets` substitution (the FluxInstance injects them); `${APP}` and backup vars come from
this `postBuild.substitute`.

### `app/kustomization.yaml`

```yaml
---
# yaml-language-server: $schema=https://json.schemastore.org/kustomization
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ./ocirepo.yaml
  - ./helmrelease.yaml
  # - ./externalsecret.yaml
  # - ./secret-<app>.sops.yaml
  # - ./pvc.yaml
```

### `app/ocirepo.yaml` — pin the chart

Default to the bjw-s **app-template** chart. **Always pin to the latest app-template version** (check
an existing app for the current tag; today it is `5.3.0`).

```yaml
---
# yaml-language-server: $schema=https://raw.githubusercontent.com/fluxcd-community/flux2-schemas/refs/heads/main/ocirepository-source-v1.json
apiVersion: source.toolkit.fluxcd.io/v1
kind: OCIRepository
metadata:
  name: <app>
  namespace: <namespace>
spec:
  interval: 1h
  layerSelector:
    mediaType: application/vnd.cncf.helm.chart.content.v1.tar+gzip
    operation: copy
  ref:
    tag: 5.3.0
  url: oci://ghcr.io/bjw-s-labs/helm/app-template
```

### `app/helmrelease.yaml` — the workload + hardening baseline

This is where the hardening lives. **Every container image tag is pinned by `tag@sha256:…`
digest.** The baseline below is non-negotiable (§3). Minimal stateless shape:

```yaml
---
# yaml-language-server: $schema=https://raw.githubusercontent.com/bjw-s/helm-charts/main/charts/other/app-template/schemas/helmrelease-helm-v2.schema.json
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: &app <app>
  namespace: <namespace>
spec:
  interval: 1h
  chartRef:
    kind: OCIRepository
    name: <app>
    namespace: <namespace>
  driftDetection:
    mode: enabled # ADR: drift is corrected, not just detected (all HelmReleases)
  values:
    controllers:
      main:
        type: deployment # or statefulset / cronjob
        annotations:
          reloader.stakater.com/auto: "true" # restart on mounted secret/configmap change
        pod:
          annotations:
            logs.observability.home.arpa/format: json # see §8; omit for JSON-default apps
          labels:
            ingress.policy.home.arpa/internal-gateway: "true" # only if browser-reachable (§5)
        containers:
          *app :
            image:
              repository: <repo>
              tag: <ver>@sha256:<digest>
            env:
              TZ: ${TIMEZONE}
            probes:
              liveness: { enabled: true }
              readiness: { enabled: true }
            securityContext:
              allowPrivilegeEscalation: false
              readOnlyRootFilesystem: true
              capabilities: { drop: ["ALL"] }
            resources:
              requests: # ALWAYS set (CPU + memory) — scheduler contract (ADR 0010)
                cpu: 10m
                memory: 128Mi
              limits:
                memory: 256Mi # ALWAYS set a memory limit; NEVER set a CPU limit (ADR 0010)

    defaultPodOptions:
      automountServiceAccountToken: false # no standing API token (ADR 0012)
      enableServiceLinks: false
      securityContext:
        runAsNonRoot: true
        runAsUser: 65532
        runAsGroup: 65532
        fsGroup: 65532
        fsGroupChangePolicy: OnRootMismatch
        seccompProfile: { type: "RuntimeDefault" }

    serviceAccount:
      main:
        automountServiceAccountToken: false # the SA object too, not just the pod (ADR 0012)

    persistence:
      tmp:
        type: emptyDir # readOnlyRootFilesystem needs a writable /tmp
```

Add `service`, `serviceMonitor`, `route`, and `persistence.config` blocks per the sections below.
See `kubernetes/apps/download/sonarr/app/helmrelease.yaml` for a full stateful example (probes,
exporter sidecar, Postgres env, HTTPRoute, service+serviceMonitor).

## 3. Hardening baseline — the checklist

Every app must satisfy this (ADRs 0010, 0012, 0009, 0011). It is convention-enforced (reviewed, not
yet admission-enforced), so get it right at author time.

- [ ] **Resources (ADR 0010):** CPU **and** memory `requests` on every container; a **memory
      `limit`** on every container; **no CPU limit** (strip it if a chart ships one).
- [ ] **SA token (ADR 0012):** `automountServiceAccountToken: false` on **both** `defaultPodOptions`
      and the `serviceAccount`. If the app genuinely calls the Kubernetes API, mount a projected,
      short-lived token (`expirationSeconds: 3607`) instead — do not re-enable auto-mount.
- [ ] **securityContext:** `runAsNonRoot: true`, non-zero `runAsUser/Group` (65532 is the default),
      `seccompProfile: RuntimeDefault`, `allowPrivilegeEscalation: false`, `capabilities.drop:
      ["ALL"]`, `readOnlyRootFilesystem: true` (add an `emptyDir` `tmp` mount for writable scratch).
- [ ] **Image pinning:** `tag@sha256:<digest>` on every image; chart pinned in `ocirepo.yaml`.
- [ ] **Priority class (ADR 0011):** application workloads inherit `application-default`
      automatically (it is `globalDefault`). Do **not** set a `platform-*` class on an app.
- [ ] **HA (ADR 0009):** single-replica apps need nothing extra (they are not request-path platform
      services). If you run **multiple replicas**, add topology spread
      (`maxSkew: 1`, `topologyKey: kubernetes.io/hostname`,
      `matchLabelKeys: [pod-template-hash]`, `whenUnsatisfiable: DoNotSchedule`) and a PDB with
      `maxUnavailable: 1` (never `minAvailable: 1` on a single replica — it deadlocks drains).
- [ ] **Pod Security:** the app's securityContext must satisfy the namespace's Pod Security level
      (§9). Keep apps `restricted`-compatible even in a namespace relaxed for one privileged
      neighbor.

**If an app genuinely needs a Kyverno policy relaxed** (e.g. an eBPF/host-level workload), ship a
`PolicyException` from an `exceptions/` dir reconciled by a **separate** Kustomization in `ks.yaml`
with `targetNamespace: kyverno-exceptions` (exceptions are confined to that one namespace, DD022),
the label `kustomize.home.arpa/target-namespace: kyverno-exceptions` (without it the namespace
kustomization rewrites the target to the app's namespace, §9) and
`dependsOn: [{name: kyverno, namespace: kyverno}]`. The app's own Kustomization then depends on
the exceptions one. See `kubernetes/apps/beyla/beyla/ks.yaml` for the two-Kustomization shape. Prefer
a capability-scoped securityContext over a blanket `privileged: true` wherever the workload allows.

## 4. Network policy (ADRs: reference-arch §3, 0014)

The posture is **per-direction default-deny**. A pod can reach nothing and be reached by nothing
unless a policy allows it. Policies are **additive allow-lists**, authored as `CiliumNetworkPolicy`
in the app's `_networkpolicies/` dir.

**Already granted cluster-wide — do NOT re-author these per app** (`kubernetes/cluster/networkpolicies/`):

- **DNS** (`cluster-egress-dns`) — every pod may resolve kube-dns.
- **Ambient mesh** (`cluster-ambient-hbone`) — HBONE `15008` + node-local probe, for namespaces labeled
  `istio.io/dataplane-mode: ambient`. **In-cluster service-to-service talk rides the mesh (ztunnel)
  and needs no per-app CNI policy.**
- **Gateway ingress** (`cluster-ingress-{internal,external}-gateway`) — granted by the opt-in **label**
  (§5), not a per-app policy.

So you only write a per-app policy when the app talks to something the baselines don't cover:

- **the internet** (`toEntities: [world]`),
- **the NAS / MinIO / another CIDR** (`toCIDR`),
- **a pod that is NOT in the ambient mesh** (e.g. a VPN-sidecar'd peer like `rdt-client`), which
  needs an explicit `toEndpoints` egress because the talk is direct, not tunneled.

Naming: `<app>-<direction>-<target>`. Selector uses the `k8s:` prefix form. Example (egress to the
internet on 443 only; do not open 80 unless a flow genuinely needs plain HTTP):

```yaml
---
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: <app>-egress-internet
  namespace: <namespace>
spec:
  description: >-
    Why this flow exists (be specific — the next reader relies on it).
  endpointSelector:
    matchLabels:
      k8s:app.kubernetes.io/name: <app>
  egress:
    - toEntities: [world]
      toPorts:
        - ports:
            - { port: "443", protocol: TCP }
```

Then create `_networkpolicies/kustomization.yaml` listing each policy file, and **wire it into the
parent namespace** (§9). Label-based egress opt-ins also exist for shared targets:
`egress.policy.home.arpa/{minio,rgw,vpn}: "true"`.

> New custom label/annotation keys go under `home.arpa` (ADR 0014):
> `<direction>.policy.home.arpa/<target>` for policy, `<signal>.observability.home.arpa/<key>` for
> telemetry. Never invent a key on a registrable domain.

## 5. Ingress — making an app reachable (ADR 0006)

Mesh mTLS is automatic for east-west; this section is only for **north-south** (browser → app).

1. **Pick the gateway.** `internal` (LAN-only, no WAF) is the default. Use `external` (internet,
   behind the Coraza WAF) only when the app must be reachable from outside.
2. **Opt the backend in by label** on the pod (this is what the clusterwide policy keys on):
   - internal: `ingress.policy.home.arpa/internal-gateway: "true"`
   - external: `ingress.policy.home.arpa/external-gateway: "true"`
3. **Add a `service` and an `HTTPRoute`** attached to the matching **ListenerSet** in `gateways`:

```yaml
service:
  main:
    ports:
      http:
        port: &port <port>

route:
  main:
    enabled: true
    kind: HTTPRoute
    parentRefs:
      - kind: ListenerSet
        name: internal # or: external
        namespace: gateways
    hostnames:
      - <app>.internal.${DOMAIN} # external apps use <app>.${DOMAIN}
    rules:
      - backendRefs:
          - { kind: Service, port: http }
        matches:
          - path: { type: PathPrefix, value: / }
```

TLS is automatic (cert-manager wildcard on the ListenerSet). Routing and reachability agree by
construction: a route to an **un-labeled** backend is dropped by default-deny, so the label and the
route must both be present.

**Calling an internal hostname from inside the cluster** (e.g. a UI whose backend must be reached
at its public `*.internal.${DOMAIN}` URL): the name resolves to the internal gateway's LoadBalancer
IP, and `gateway-ingress-world` admits only off-cluster traffic, so label the calling pod
`egress.policy.home.arpa/internal-gateway: "true"` (`cluster-egress-internal-gateway` +
`gateways/internal-gateway-ingress-clients`, HTTPS on Envoy's 10443).

### The ai gateway (in-cluster LLM + MCP)

`gateways/ai-gateway` is an agentgateway (ClusterIP-only, no browser access) with two listeners:
`llm` (:8080, one OpenAI-compatible endpoint; providers attach as `AgentgatewayModel`s chosen by
model name, e.g. `ollama/*`) and `mcp` (:3000, one virtual MCP endpoint at `/mcp`). Same label
pattern as the other gateways, enforced by clusterwide policies:

- **Backends** (LLM providers, MCP servers) opt in on the pod with
  `ingress.policy.home.arpa/ai-gateway: "true"` (`cluster-ingress-ai-gateway`).
- **Callers** opt in on the pod with `egress.policy.home.arpa/ai-gateway: "true"`
  (`cluster-egress-ai-gateway`) to reach `ai-gateway.gateways:8080` / `:3000`.
- **An MCP server joins `/mcp` by Service metadata, not a route:** label the Service
  `ai.home.arpa/mcp: "true"`, annotate it `agentgateway.dev/mcp-target-name: <name>` (its tools
  appear as `<name>_*`), and set `appProtocol: agentgateway.dev/mcp` on the MCP port (served at
  `/mcp` unless `agentgateway.dev/mcp-path` says otherwise). It is then served both in the aggregate `/mcp` and
  alone at `/mcp/<name>`. Its namespace must be in the
  agentgateway controller's `discoveryNamespaceSelectors`. A mesh MCP server should also carry an
  Istio `AuthorizationPolicy` admitting only `cluster.local/ns/gateways/sa/ai-gateway`.

**External exposure carries WAF consequences** (consult memory): the external gateway's Coraza WAF
blocks `PUT/DELETE/PATCH` by default and CRS anomaly scoring can false-positive on legitimate app
args. If an externally-exposed app needs those methods or trips the WAF, a host-scoped exclusion is
required — diagnose in the envoy-gateway logs.

## 6. Storage & backup (ADRs 0007, reference-arch §6)

- **Storage classes:** `ceph-block` (RWO, default, app config), `ceph-filesystem` (RWX),
  `ceph-bucket` (S3). Bulk media comes from the NAS over NFS (a static PV + PVC, see
  `sonarr/app/pvc.yaml`).
- **Config PVC + PVC backup (Kopiur):** add the component to `ks.yaml`
  (`components: [../../../../components/kopiur]`) and set `KOPIUR_CLAIM` / `KOPIUR_CAPACITY` in
  `postBuild.substitute`. The component stamps the PVC, SnapshotPolicy/Schedule, and Restore; mount
  it via `persistence.config.existingClaim: ${KOPIUR_CLAIM}`. Add the `dependsOn` edges for
  `rook-ceph-cluster` and `kopiur`.
- **Migration nuance (consult memory `volsync-kopiur-migration-pattern`):** the Volsync→Kopiur
  migration is in flight. **New apps use `components/kopiur`.** An app being _migrated_ from Volsync
  temporarily carries `components/kopiur-migration` alongside Volsync until a restore is verified,
  then cuts to `components/kopiur`. Do not leave an app double-covered long-term.
- **Postgres (cnpg):** add a `database/` dir with a `Database` + `DatabaseRole` and an
  `ExternalSecret` (password from the `database-password-generator`), reconciled by a **second**
  Kustomization in `ks.yaml` (`<app>-database`) with cnpg `healthCheckExprs`; the app `ks.yaml`
  `dependsOn` it. The cluster-level backup `ObjectStore`/`ScheduledBackup` is the reusable
  `components/cnpg` Component. See `kubernetes/apps/download/sonarr/database/`.
- **Redis-compatible cache (Dragonfly):** add a `cache/` dir with the app's own `Dragonfly`
  (`metadata.name: <app>-cache`) carrying only what is unique to it: `replicas`, `args` (e.g.
  `--maxmemory`), `resources`, and a `snapshot` block (`cron` + a ceph-block
  `persistentVolumeClaimSpec`) **only if the data must survive a full restart** (sessions, state);
  a disposable cache omits it. Reconcile it with a **second** Kustomization (`<app>-cache`) that sets
  `components: [../../../../components/dragonfly]`, `postBuild.substitute.APP: <app>-cache` (must
  equal the Dragonfly name) and `dependsOn: dragonfly-operator`; the app `ks.yaml` `dependsOn` it.
  The component patches in the standards (labels, priority class, PDB, topology spread, security
  contexts) and wins on those fields, so never set them in the app manifest. See
  `kubernetes/apps/ai/mecatl/cache/` (snapshotted) and `kubernetes/apps/dev/forgejo/cache/`.

## 7. Secrets (reference-arch §8, DD023)

Two mechanisms, no plaintext ever:

- **external-secrets (runtime, preferred for generated/rotated material):** an `ExternalSecret` that
  templates a Secret, often from a `ClusterGenerator` (e.g. `api-key-generator`,
  `database-password-generator`). For keys other apps reference and can't be re-pushed, pin with
  `refreshPolicy: CreatedOnce` + `refreshInterval: "0"`. See `sonarr/app/externalsecret.yaml`.
- **SOPS (static material committed to git):** file named `secret-<app>.sops.yaml`, a normal Secret
  with values under `stringData`/`data`. The `.sops.yaml` creation rules encrypt
  `^(data|stringData)$` with the repo age key + GCP KMS; Flux decrypts at reconcile. Encrypt with
  `sops --encrypt --in-place` (never commit the plaintext). List it in `app/kustomization.yaml`.

## 8. Observability (ADR 0013, reference-arch §7)

- **Metrics:** if the app (or an exporter sidecar) exposes Prometheus metrics, add a `metrics` port
  on the `service` and a `serviceMonitor` block. Alloy scrapes ServiceMonitors.
- **Logs:** `alloy-logs` tails every pod. **JSON logs need nothing** (Victoria Logs auto-parses;
  this is the default). For a **non-JSON** app, annotate the pod
  `logs.observability.home.arpa/format: <parser>` where `<parser>` is one of
  `logfmt|klog|ceph|zap|nginx|cnpg|starr|plain` (`.NET`/Servarr apps use `starr`; use `plain` for
  an unparsed raw message). The annotation set is the cluster's log-format inventory.

## 9. Wire it into the namespace, then validate

### Namespace (create only if the namespace is new)

There is no `namespace.yaml`. The namespace's `kustomization.yaml` sets `namespace:` and includes
the `namespace-defaults` component, which supplies:

- the Namespace (authored as `_`; kustomize's namespace transformer renames it), with
  `kustomize.toolkit.fluxcd.io/prune: disabled`, `istio.io/dataplane-mode: ambient` and
  `restricted` Pod Security;
- a `default` ServiceAccount with `automountServiceAccountToken: false` (ADR 0012), for pods that
  name no ServiceAccount, such as operator-created Jobs;
- a transformer config that rewrites each Flux Kustomization's `spec.targetNamespace` to the
  namespace.

Keep `restricted` Pod Security unless a genuinely privileged workload in the namespace needs more
(e.g. `download` runs `privileged` for its VPN-sidecar apps; individual apps still ship
`restricted` securityContexts). Express a difference from the baseline as a patch on `_`:
a strategic-merge patch for label values, and a JSON6902 `remove` to leave the mesh (a `null` in a
strategic-merge patch leaves the string `"null"` on a label).

### Parent `kubernetes/apps/<namespace>/kustomization.yaml` (the critical wiring)

Two ordered lists. Add the app's `_networkpolicies/` to the **Pre Flux-Kustomizations** block and its
`ks.yaml` to the **Flux-Kustomizations** block. **Both are required** — forgetting the policy line
means the app deploys with no egress; forgetting the `ks.yaml` line means Flux never sees the app.

```yaml
components:
  - ../../components/namespace-defaults
namespace: <namespace>
patches: # only when the namespace differs from the baseline
  - patch: |-
      apiVersion: v1
      kind: Namespace
      metadata:
        name: _
        labels:
          pod-security.kubernetes.io/audit: privileged
          pod-security.kubernetes.io/enforce: privileged
          pod-security.kubernetes.io/warn: privileged
    target:
      kind: Namespace
  - patch: |- # outside the ambient mesh
      - op: remove
        path: /metadata/labels/istio.io~1dataplane-mode
    target:
      kind: Namespace
resources:
  # Pre Flux-Kustomizations
  - ./<app>/_networkpolicies/ # policy applied before the workload
  # Flux-Kustomizations
  - ./<app>/ks.yaml
```

A new namespace also goes in `kubernetes/apps/kustomization.yaml`.

### Validate (consult memory `validate-with-flate` — use `flate`, never flux-local)

```bash
flate build ks --namespace <namespace>   # render the Kustomizations
flate build hr --namespace <namespace>   # render HelmReleases through the real Flux/Helm path
flate test                               # full validation (what CI runs)
```

Exit 0 with no stderr is success. `kubectl kustomize kubernetes/apps/<namespace>/<app>/app` is fine
for a quick kustomize-only check. Commit via the normal git workflow once validation is green.

## Final checklist

- [ ] Directory matches §1; `ks.yaml` field order + `&app` anchor correct; `path:` points at `app/`.
- [ ] Chart pinned (latest app-template); every image pinned by digest.
- [ ] Hardening baseline (§3) complete: requests+mem-limit / no CPU limit, SA automount off ×2,
      full restricted securityContext, readOnlyRootFilesystem + tmp.
- [ ] `_networkpolicies/` written for every out-of-mesh / external flow and **listed in the parent
      Pre-Flux block**; no policy duplicates a cluster baseline.
- [ ] Ingress (if any): gateway label + `service` + `HTTPRoute` to the right ListenerSet; external
      exposure WAF-reviewed.
- [ ] Storage/backup wired (kopiur component + substitutions + dependsOn) if it has a config PVC;
      cnpg `database/` + second Kustomization if it needs Postgres.
- [ ] Secrets via external-secrets or `secret-<app>.sops.yaml` (encrypted); nothing in plaintext.
- [ ] Log format annotation set for non-JSON apps; serviceMonitor added if metrics exist.
- [ ] App `ks.yaml` **and** `_networkpolicies/` both added to the parent namespace kustomization.
- [ ] `flate test` passes.
