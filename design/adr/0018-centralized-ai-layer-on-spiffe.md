# ADR 0018: Centralized AI layer on SPIFFE/SPIRE workload identity

## Context

We are about to run AI workloads in the cluster for the first time. Two are already on the roadmap:

- **mecatl** (Stacklok) is a cloud-native AI _agent harness_: a durable, replica-safe agent loop
  that dispatches tools over MCP. It is notable for being **its own SPIFFE issuer**: every agent
  instance gets `spiffe://<trust-domain>/agent/<id>`, and the full delegation chain of who-called-whom
  is carried in signed JWTs. It needs a Redis-compatible store for session/event state.
- **kritika** (home-operations) is a repo-aware AI _pull-request reviewer_ for Git forges, which we
  can point at our Forgejo. It needs PostgreSQL (with the VectorChord extension) and calls an LLM per
  review.

Both, like any future AI workload, need to reach LLM providers. The naive shape is for each app to
hold its own provider API keys and call `api.anthropic.com` / `api.openai.com` directly. That repeats
the per-app-datastore mistake [ADR 0017](0017-dragonfly-in-cluster-cache.md) called out, one tier up:
N copies of long-lived provider keys, no shared view of which workload spent what, no single place to
apply routing, rate limits, model allow-lists, or a local-model fallback, and no identity on the
caller beyond a bearer key. We want **one** governed path to a model, the same way we want one way to
get a cache or a Postgres.

Governance is only meaningful if the gateway knows _who_ is calling. Our mesh already gives workloads
a cryptographic identity: Istio ambient issues SPIFFE identities under `cluster.local` and enforces
STRICT mTLS at the node ztunnel ([ADR 0005](0005-istio-ambient-mesh-over-cilium.md)). But that identity
lives in the datapath: ztunnel terminates it transparently and **does not expose a SPIFFE Workload API
socket to the pod**, so an application cannot read its own SVID, fetch a JWT-SVID, or federate a trust
bundle. mecatl and an AI gateway need exactly those application-layer primitives. We also have human
identity via Kanidm OIDC ([ADR 0016](0016-kanidm-oidc-identity-provider.md)), which answers "which
_person_", not "which _workload/agent_".

So the open questions were: (1) where does application-layer, agent-grade workload identity come from;
(2) what is the central AI gateway; and (3) which model backends it fronts.

## Decision

Build a **centralized AI layer** in which every model call flows through one governed gateway, and
anchor it on a **dedicated SPIRE deployment** that provides application-consumable SPIFFE identity,
running _alongside_ the untouched Istio mesh.

Concrete shape:

- **Dedicated SPIRE as the app-identity plane (`spire-server` + `spire-system`).** Deploy SPIRE
  (server + controller-manager + OIDC discovery provider + agent DaemonSet + `spiffe-csi-driver`) in
  its own trust domain
  `spiffe://wklds.d7s.me`, a dedicated owned domain hardcoded as a literal (not a Flux variable
  or SOPS value). Using a domain we own makes the trust domain **globally unique**, which matters the
  moment we federate outward, and keeps it distinct from Istio's `cluster.local`. mecatl runs a
  **sibling** domain `spiffe://agents.d7s.me` (the two are flat, independent, federated peers, not a
  hierarchy). A trust-domain name need not resolve in DNS (it is only a label in the SVID); it is kept
  literal rather than `${...}`-substituted both because it is public (not a secret) and because the
  OIDC provider `urlParse()`s the issuer at Helm-template time, which flate (CI) renders without Flux
  substitution, so literals are what validate. The CSI driver mounts the Workload API
  socket into consumer pods so apps can read X.509-SVIDs (for mTLS) and JWT-SVIDs (for OIDC-style
  bearer auth), and the OIDC discovery provider publishes a JWKS endpoint for validating those
  JWT-SVIDs. Node attestation is Kubernetes
  PSAT; workloads are attested by namespace + ServiceAccount. SPIRE server state lives on a Rook-Ceph
  PVC backed up by Kopiur ([ADR 0007](0007-volsync-to-kopiur-migration.md)). The `spire-crds` chart is
  installed at bootstrap (`bootstrap/helmfile/crds.yaml`), mirroring the kaniop precedent, to avoid a
  reconcile-order circular dependency.

  **Deployment shape.** It is a _single_ umbrella HelmRelease (the SPIFFE `helm-charts-hardened`
  `spire` chart) living in `spire-system`; `recommendations.namespaceLayout` splits it across two
  namespaces, server + controller-manager + OIDC into `spire-server` (restricted PSS), agent + CSI
  driver into `spire-system` (privileged PSS, with Kyverno exceptions for the host-level DaemonSets).
  It **must** be one release: the components are cyclically coupled, the agent mounts the server's
  runtime-written `spire-bundle` ConfigMap, the OIDC provider needs the node-local agent socket from
  the CSI driver, and the controller-manager's registrations are scoped to the release, so splitting
  into per-namespace releases deadlocks (proven by trying it). The server runs single-replica on a
  SQLite datastore (Ceph PVC + Kopiur backup; an external Postgres is a later HA option); the
  controller-manager injects its webhook `caBundle` at runtime, so that path is excluded from Flux
  drift correction. OIDC is enabled but reachable in-cluster only for now (issuer defaults to
  `oidc-discovery.wklds.d7s.me`); public/gateway exposure of `d7s.me` is a follow-up. The folder
  layout mirrors the split: `spire-system/spire` holds the release, CRDs, and the agent/CSI Kyverno
  exceptions; `spire-server` holds its namespace and the server-plane network policies.

  This is **additive to, not a replacement for, Istio.** The two identity planes are deliberately
  separate: Istio ambient keeps owning _transport_ identity and east-west mTLS on `cluster.local`
  (unchanged), while SPIRE owns _application/agent_ identity that workloads consume programmatically.
  We explicitly do **not** rewire Istio to use SPIRE as its CA. Operationally that means the
  `spire-system`/`spire-server` namespaces stay **out of the ambient mesh** (the agent is hostNetwork
  and ztunnel would only half-capture it), the two CAs stay independent (never mount the
  `csi.spiffe.io` socket into ztunnel/istiod), and a workload may legitimately hold **both**
  identities, `cluster.local` for mesh L4 and `wklds.d7s.me` for app-layer. A meshed workload that
  also terminates its own SPIRE mTLS (e.g. agentgateway) must opt out of ambient or scope it with an
  AuthorizationPolicy to avoid double-mTLS.

- **agentgateway as the central AI gateway (`ai-system`).** Deploy agentgateway (Solo.io / Linux
  Foundation) as the single front door for model, MCP, and agent-to-agent (A2A) traffic. It is
  SPIFFE-native: it sources its own SVID and the trust bundle from the SPIRE Workload API, serves an
  mTLS listener, authenticates to upstreams with its own SVID, and authorizes callers with CEL rules
  keyed on `source.spiffeId`. It implements the Gateway API via its own GatewayClass and coexists with
  EnvoyGateway ([ADR 0006](0006-gateway-api-ingress-with-coraza-waf.md)) without conflict. It carries
  no database. It is exposed on the **internal** gateway only, never external.

- **Model backends: Anthropic, OpenAI, and a local Ollama.** The gateway fronts Anthropic and OpenAI
  (provider keys from a SOPS secret) plus a self-hosted **Ollama** in `ai-system` for local/private or
  cheap calls. We do **not** use OpenRouter: it is SaaS-only and every prompt would transit its
  infrastructure, which conflicts with this cluster's in-cluster-by-preference posture.

- **LiteLLM is deferred.** Per-team virtual keys, budgets, cost accounting, and 100+ provider breadth
  (LiteLLM, which needs Postgres + Redis) are real wants, but they are a _second_ layer behind
  agentgateway, not a day-one requirement. We add LiteLLM as an upstream once the identity + gateway
  foundation is proven. Until then agentgateway routes to providers directly.

- **Consumers sit on top and route through the gateway.**
  - **mecatl (`mecatl-system`)** runs as its own issuer in a **separate, federated** trust domain
    `spiffe://agents.d7s.me`; its bundle is federated with SPIRE's so agentgateway trusts agent
    SVIDs and vice versa (a trust domain is a single CA authority, so mecatl cannot be a second issuer
    inside `wklds.d7s.me`). Its Redis is a `components/dragonfly` instance
    ([ADR 0017](0017-dragonfly-in-cluster-cache.md)); its model calls target agentgateway in external-
    gateway mode. An optional Studio UI fronts via the internal gateway + Kanidm OIDC.
  - **kritika (`kirtika-system`)** gets a CNPG Postgres with the VectorChord extension, reviews PRs on
    Forgejo via a bot credential, ingests webhooks through the external gateway + Coraza WAF, and sets
    its model base URL to agentgateway rather than calling providers directly.

- **Everything inherits the cluster baseline.** New namespaces are wired into
  `kubernetes/apps/kustomization.yaml` and follow the namespace-first layout; workloads carry
  memory-only limits ([ADR 0010](0010-workload-resources-memory-limits.md)), a PDB + topology spread
  ([ADR 0009](0009-ha-pdb-and-topology-spread.md)), priority classes
  ([ADR 0011](0011-priority-classes.md)), JSON logging ([ADR 0013](0013-structured-log-parsing-and-routing.md)),
  non-auto-mounted ServiceAccount tokens ([ADR 0012](0012-serviceaccount-token-automount-disabled.md),
  with the SPIRE agent DaemonSet as a deliberate host-socket exception), SOPS/external-secrets for
  secrets, and Cilium default-deny egress. The SPIRE agent namespace will need relaxed Pod Security
  and a Kyverno exception, mirroring `istio-system`.

### Rollout is phased and each phase is independently shippable

1. **SPIRE foundation.** _(Delivered and verified.)_ Prove identity: a throwaway pod mounting the
   `csi.spiffe.io` socket fetched its X.509-SVID `spiffe://wklds.d7s.me/ns/default/sa/default` with
   the trust bundle (agents attested via PSAT, controller-manager issuing registrations). The OIDC
   discovery provider is enabled (issuer defaults to `oidc-discovery.wklds.d7s.me`, serving the
   discovery doc + JWKS so OIDC/JWT-aware systems, Vault, LiteLLM, agentgateway, cloud IAM, can
   validate SPIRE JWT-SVIDs), but reachable **in-cluster only** for now;
   public/gateway exposure of `d7s.me` (DNS + cert + gateway listener + HTTPRoute) is a deliberate
   follow-up. SPIFFE _trust-domain_ federation is a separate endpoint (`spire-server.federation`
   bundle endpoint), enabled with its first consumer (mecatl's `agents.d7s.me`, phase 3). The server
   runs single-replica on a SQLite datastore (Ceph PVC + Kopiur backup); an external Postgres (CNPG)
   for HA is a later switch if a brief issuance pause on server restart becomes unacceptable.
2. **agentgateway + Ollama.** One governed, SPIFFE-authenticated completion call reaches Anthropic,
   OpenAI, and Ollama; a CEL rule denies an unauthorized SPIFFE ID.
3. **mecatl**, federated into the trust domain, routing models through agentgateway.
4. **kritika**, reviewing a real Forgejo PR with its LLM traffic observed at the gateway.
5. _(Later, optional)_ **LiteLLM** behind agentgateway for budgets, virtual keys, and provider breadth.

## Rationale

- **One governed path to a model beats per-app provider keys.** The same argument as
  [ADR 0017](0017-dragonfly-in-cluster-cache.md) and [ADR 0008](0008-loki-to-victoria-logs.md): a
  single reviewed choke point means routing, rate limits, model allow-lists, a local-model fallback,
  and spend visibility are configured and hardened once, and a new AI workload gets a compliant model
  path by pointing at one endpoint rather than vendoring keys and egress of its own.
- **Governance needs caller identity, and the mesh's identity is not app-readable.** STRICT ambient
  mTLS proves the _transport_ is authenticated, but ztunnel terminates it and the pod never sees a
  Workload API socket. Agent-grade governance (authorize _this agent_, carry a delegation chain,
  validate a JWT from a federated issuer) requires the application to hold its own SVID. Dedicated
  SPIRE is the standard, least-surprising way to expose that, and it keeps Cilium as datapath and
  Istio as mesh exactly as those ADRs drew the lines.
- **Two identity planes, cleanly separated, over one invasive one.** We rejected rewiring Istio to use
  SPIRE as its CA. Keeping mesh identity (`cluster.local`, transport) and app identity (`wklds.d7s.me`,
  application) as independent planes means the working, STRICT-mTLS mesh is untouched and low-risk,
  while the new, app-facing identity surface can evolve on its own. mecatl's own-issuer model is a
  natural fit for federation between the two SPIRE-shaped domains.
- **agentgateway fits what we already run.** It speaks the Gateway API we standardized on
  ([ADR 0006](0006-gateway-api-ingress-with-coraza-waf.md)), has first-class SPIFFE support so it
  consumes SPIRE directly, adds no database, and covers LLM + MCP + A2A in one proxy, which is exactly
  the span mecatl's tool-dispatch and agent-to-agent traffic will need. Choosing it now and deferring
  LiteLLM keeps the first build small while leaving the richer governance layer a drop-in upstream.
- **Local Ollama, no OpenRouter.** A self-hosted backend keeps private prompts in-cluster and gives a
  zero-marginal-cost path for cheap calls, consistent with the air-gapped-by-preference operating
  model. OpenRouter's SaaS-only data path is the opposite of that and is excluded for primary use.
- **Phasing de-risks a large build.** Identity is proven before a gateway trusts it, and the gateway
  is proven before agents and the PR reviewer ride it, so each step has an independent success test.

## Consequences

- **A new platform plane to own.** SPIRE (server, agent DaemonSet, CSI driver, OIDC provider) is more
  moving parts than any single app, with its own CA, attestation policy, and federation to keep
  correct. Its outage pauses SVID issuance/rotation for AI workloads; it does not touch mesh mTLS.
- **Two trust domains and a federation relationship.** `spiffe://wklds.d7s.me` (SPIRE) and
  `spiffe://agents.d7s.me` (mecatl) must be federated and kept in sync. Misconfigured federation
  surfaces as agentgateway rejecting agent SVIDs. This is new operational surface we did not have.
- **agentgateway and ambient may need reconciliation.** agentgateway terminating its own SPIRE mTLS
  inside an ambient-meshed namespace could interact with ztunnel redirection; the pod may need to opt
  out of ambient or carry an AuthorizationPolicy/PolicyException. The bare-principal and port-scoped
  precedents already exist, but this is a known thing to validate in phase 2.
- **A real external attack surface for kritika.** Its Forgejo webhook endpoint is exposed through the
  external gateway + Coraza WAF; webhooks are POST (fine under the CRS method posture) but the
  dashboard may need host-scoped WAF exclusions. This is the first AI workload reachable from outside.
- **Provider keys and spend still exist, just centralized.** Anthropic/OpenAI keys live in one SOPS
  secret the gateway holds; compromise of the gateway is now the thing to guard, in exchange for the
  keys not being scattered across every AI app.
- **VectorChord may need a custom CNPG image.** kritika's Postgres extension might not be in the
  current CNPG image catalog, requiring a catalog entry, owned when phase 4 starts.
- **Deferring LiteLLM means no per-team budgets yet.** Until phase 5, cost caps and virtual keys are
  absent; agentgateway gives routing, identity, and allow-lists but not fine-grained spend accounting.

## Alternatives considered

- **No gateway: each AI app calls providers directly.** Least to build, but it is exactly the
  per-app-secret, no-shared-governance sprawl this ADR exists to avoid, and it gives no caller identity
  on model calls.
- **Reuse Istio's `cluster.local` SPIFFE instead of SPIRE.** Lower footprint and no second identity
  plane, but ambient exposes no Workload API socket to pods, yields no JWT-SVIDs, and gives no clean
  federation path to mecatl's own issuer. It cannot support application/agent-layer governance, only
  transport mTLS we already have.
- **SPIRE federated _into_ Istio as its CA (one trust domain end to end).** The most unified model, but
  invasive to a working STRICT-mTLS mesh and the highest-risk change for the least homelab benefit; the
  two-plane split gets the needed app identity without touching the datapath.
- **LiteLLM as the primary (or only) gateway.** Richer built-in budgets/keys and 100+ providers, but
  its SPIFFE story is JWT-SVID-as-OIDC only (no native X.509 mTLS), it needs Postgres + Redis from day
  one, and it has no A2A/MCP agent-gateway layer for mecatl. Better as a later upstream behind
  agentgateway than as the SPIFFE-facing front door.
- **OpenRouter as the model backend.** Broadest model reach with no local inference to run, but
  SaaS-only with every prompt leaving the cluster, which is incompatible with the in-cluster posture;
  excluded for primary use and not adopted even as a fallback for now.
- **Skilder / a third role layer up front.** A per-job capability layer above the gateway is a
  plausible future tier, but it is sparsely proven and premature before the identity + gateway + first
  consumers exist.
