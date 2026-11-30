# ADR 0016: Kanidm as the cluster OIDC identity provider

## Context

Application access in the cluster is currently gated by **where** a route is published, not **who**
the caller is. [ADR 0006](0006-gateway-api-ingress-with-coraza-waf.md) splits ingress into an `internal` gateway
(LAN-only, no authentication) and an `external` gateway (internet, behind the Coraza WAF). Apps with
no authentication of their own are kept on the internal gateway, so "on the LAN" is effectively the
authorization boundary. That has three problems:

- **No real authentication for internal apps.** Anything on the LAN (a guest device, a compromised
  IoT node, a browser left open) reaches every internal app. The internal gateway proves network
  location, not identity.
- **Inconsistent, un-shareable login.** Each app that _does_ authenticate carries its own user
  store and login screen. Adding a family member means provisioning them in every app separately,
  and they learn a different login for each. There is no single front door.
- **External exposure is all-or-nothing.** Putting an app on the external gateway today exposes it
  to the internet with only the WAF in front; there is no identity check at the edge, so sensitive
  apps simply stay internal rather than be reachable with proper authentication.

We want a single identity provider (IdP) that issues **OIDC** so apps delegate login to one place:
one account per person, one login experience, easy to share with family, and an identity check that
can sit in front of apps at the edge instead of leaning on the internal gateway alone.

## Decision

Run **Kanidm** as the cluster IdP, deployed and managed by the **Kaniop** operator
(`github.com/pando85/kaniop`), following the operator/instance split established by
`grafana-operator` and `flux-operator`:

- **`app/`** installs the Kaniop operator from its OCI Helm chart
  (`oci://ghcr.io/pando85/helm-charts/kaniop`), pinned by chart tag and image digest. The chart
  already ships a restricted-compatible securityContext; metrics and a ServiceMonitor are enabled
  and JSON logging is turned on to fit the observability stack ([ADR 0013](0013-structured-log-parsing-and-routing.md)).
  The operator reconciles the `kaniop.rs/v1beta1` CRDs (`Kanidm`, plus `KanidmOAuth2Client`,
  `KanidmGroup`, `KanidmPersonAccount`, `KanidmServiceAccount`, `KanidmRadiusServer`).
- **`instance/`** declares the `Kanidm` custom resource, served at `auth.${DOMAIN}` on the
  **external** gateway. Its server TLS certificate is issued by cert-manager from the
  `letsencrypt-prod` ClusterIssuer, so the certificate is publicly trusted and the gateway validates
  the re-encrypted backend hop with `wellKnownCaCertificates: System`. Kanidm speaks HTTPS only, so
  the operator-managed `HTTPRoute` is paired with a `BackendTLSPolicy` (both emitted natively by the
  CRD's `gateway` field).
- **Relying parties use OIDC.** Each app that integrates gets a `KanidmOAuth2Client` resource;
  app-level login is delegated to Kanidm rather than re-implemented per app. Edge enforcement (an
  OIDC/forward-auth check on the gateway) can then protect apps that have no native auth, which is
  what lets us move them off "internal-gateway-as-authorization".

Kaniop is chosen over the literally-named but unmaintained `sbordeyne/kanidm-operator`: it is the
actively released, community-standard operator, ships signed OCI images, uses native
ValidatingAdmissionPolicies (no extra webhook deployment needed), and defaults to a hardened pod
spec that matches this cluster's baseline.

## Rationale

- **One IdP, OIDC everywhere.** Kanidm is a purpose-built identity provider with first-class OIDC and
  modern defaults (passkeys/WebAuthn, no password reuse across apps). A single account per person
  gives the consistent, shareable login the family needs, and OIDC is the lingua franca every app in
  the stack already understands.
- **Identity at the edge, not just network location.** With Kanidm issuing OIDC, the external gateway
  can enforce an identity check in front of apps, so sensitive services become reachable with real
  authentication instead of being confined to the LAN. "On the LAN" stops being the authorization
  model.
- **Operator-managed, declarative, GitOps-native.** Kaniop turns the IdP, its OAuth2 clients, groups,
  and accounts into custom resources, so relying-party onboarding is a committed manifest, not
  click-ops in an admin UI. This matches how the rest of the cluster is run and keeps the whole
  configuration reviewable.
- **Fits existing conventions with minimal new surface.** The operator/instance split mirrors
  `grafana-operator`; TLS reuses the existing cert-manager + `letsencrypt-prod` DNS-01 path; the
  external gateway and WAF already exist ([ADR 0006](0006-gateway-api-ingress-with-coraza-waf.md)). The one genuinely
  new piece is a reserved hostname and a single network-policy exception for the gateway-to-Kanidm
  hop: the Kanidm CRD exposes no pod-label hook (the operator sets pod labels statically, and the
  StatefulSet is not in Git to patch), so the external-gateway ingress is authored as a per-app
  CiliumNetworkPolicy selecting the operator's existing pod labels directly, rather than opting in
  via the `ingress.policy.home.arpa/external-gateway` label ([ADR 0014](0014-label-namespace-home-arpa.md)) that the
  clusterwide policy keys on.

## Consequences

- **A new critical-path dependency.** Once apps delegate login to Kanidm, an outage of the IdP blocks
  login to those apps. Kanidm supports multi-node replication (`replicaGroups`); the initial instance
  is single-replica for simplicity and can be scaled out later. Its data lives on a `ceph-block` PVC
  owned by the operator-managed StatefulSet.
- **The IdP is internet-facing by design.** `auth.${DOMAIN}` sits on the external gateway behind the
  WAF. This is deliberate (OIDC redirects and family access require it) but widens the attack surface
  to one hardened, single-purpose service instead of each app individually.
- **The server image runs as root by default.** `kanidm/server` ships with `USER root`; the instance
  therefore sets an explicit non-root `runAsUser`/`fsGroup` (65532) so the pod satisfies the
  namespace's `restricted` Pod Security level ([ADR 0012](0012-serviceaccount-token-automount-disabled.md)'s
  sibling hardening baseline). Instance pods also disable service-account token automount; only the
  operator mounts a token, because only it calls the Kubernetes API.
- **Priority classes are split by what each is (ADR 0011).** The operator is a reconciler, so it runs
  at `platform-high` (alongside cert-manager and external-secrets), injected via a HelmRelease
  `postRenderer` because the chart exposes no `priorityClassName` value. The instance is a different
  story: the `Kanidm` CRD has no `priorityClassName` field and the server StatefulSet is created by
  the operator at runtime, so it cannot be patched from git. It therefore runs at `application-default`
  (the globalDefault) pending upstream support for `priorityClassName` on the CRD, at which point it
  moves to `platform-high` to match the "identity is an app dependency" placement.
- **`domain` is immutable.** Kanidm bakes the domain into WebAuthn origins and security-principal
  names, so `auth.${DOMAIN}` cannot be changed after first apply without rebuilding the instance. It
  is chosen deliberately up front.
- **Backups: the primary PVC via Kopiur.** `components/kopiur` pre-creates the primary replica's
  PVC (`kanidm-data-kanidm-main-0`) with a `dataSourceRef` to a Kopiur `Restore`, named to match the
  StatefulSet's `volumeClaimTemplate` so the operator adopts it instead of creating its own; Kopiur
  snapshots it on a schedule and repopulates it on recreate. Only the primary is backed up, the
  second replica's PVC is created fresh by the StatefulSet and refilled by Kanidm replication.
  Kaniop's native `KanidmBackupSchedule` is avoided because it requires an S3 `repositoryRef` and so
  forces the experimental, not-production-supported online-transport path.
- **Per-app onboarding work.** Each relying party needs a `KanidmOAuth2Client` and app-side OIDC
  configuration. This is incremental: apps migrate to SSO one at a time, and until an app is
  migrated it keeps its current ingress posture.

## Alternatives considered

- **Keycloak.** The most feature-complete IdP, but a heavyweight JVM application with a
  correspondingly large resource footprint and operational surface (realms, themes, a sprawling admin
  model) that is disproportionate for a home cluster. Kanidm delivers the OIDC we need with a far
  smaller, security-opinionated footprint and modern passkey-first defaults.
- **Pocket ID.** Attractively lightweight and passkey-first, but narrower: it is primarily an
  OIDC-for-passkeys provider without Kanidm's broader identity model (groups, service accounts, LDAP,
  RADIUS) and without a Kubernetes operator for declarative, GitOps-managed clients and accounts.
  Kanidm leaves more room to grow (LDAP-backed apps, service accounts) while still being light.
- **Authelia / Authentik (forward-auth-first).** Strong at gateway forward-auth, but Authentik is
  itself heavy and Authelia leans on an external user store rather than being a full IdP. Kanidm is
  the identity source of truth and issues OIDC directly; a forward-auth layer can still be added in
  front of it later for apps with no native OIDC.
- **`sbordeyne/kanidm-operator`.** The project literally named "kanidm-operator", but effectively
  unmaintained, with no clean OCI chart and an older `kanidm.github.io/v1alpha1` API. Rejected in
  favor of the actively maintained Kaniop.
- **Status quo (internal gateway as authorization).** Requires no new moving parts, but leaves every
  internal app unauthenticated to anything on the LAN and provides no path to safely expose apps
  externally. Removing that limitation is the entire reason for this ADR.
