# ADR 0018: In-mesh route to the Kanidm identity provider

## Context

[ADR 0016](0016-kanidm-oidc-identity-provider.md) serves Kanidm at `auth.${DOMAIN}` on the external
gateway only. The public record for that name is proxied by Cloudflare, so every _server-side_
call to Kanidm from inside the cluster took the long way round:

```
in-cluster caller -> CoreDNS -> upstream resolver -> Cloudflare edge -> WAN -> external gateway
  (CrowdSec LAPI + Coraza WAF) -> Kanidm :8443
```

Those callers are on the login path. They include:

- the gateways' OIDC/JWT filters (token exchange, refresh, 16 remote JWKS fetches);
- the Envoy Gateway controller (OIDC discovery);
- the apps that do their own OIDC (Grafana, Forgejo, open-webui, kritika, flux-ui and others);
- Kanidm's own mail sender.

Measured in December 2026:

- Kanidm handled token requests in 16-224 ms (its own request log).
- The internal gateway saw the same calls at p50 74 ms, p95 1.8 s and p99 2.8 s (Envoy
  `auth_davishaus_dev_443` cluster).

Every SSO login and token refresh paid that latency, and depended on the WAN, Cloudflare and the
external gateway's security filters being healthy.

## Decision

Answer `auth.${DOMAIN}` inside the mesh with an Istio **ServiceEntry**
(`kanidm-system/kanidm-operator/instance/serviceentry.yaml`):

- `hosts: [auth.${DOMAIN}]` and `location: MESH_INTERNAL`.
- Port 443 maps to `targetPort` 8443.
- A `workloadSelector` on the Kanidm server pods (`kanidm-main-*`).

Ambient DNS capture is enabled (`AMBIENT_DNS_CAPTURE`). For meshed pods, ztunnel therefore resolves
the name to the entry's auto-allocated address and tunnels the connection (HBONE, mTLS) straight to
a Kanidm pod. Pods outside the mesh are unaffected.

Kanidm terminates TLS itself with the publicly trusted `auth.${DOMAIN}` certificate from
`letsencrypt-prod`. Clients therefore verify the same hostname against the same CAs, and the issuer
URL and token `iss` are unchanged. No client configuration changes.

The Cilium FQDN policies that allowed callers to reach the public endpoint are removed:

- `cluster-egress-auth` (the `egress.policy.home.arpa/auth` opt-in);
- `envoy-gateway-controller-egress-auth`;
- `kanidm-mail-sender-egress-auth`.

## Rationale

- **It removes the hairpin for every caller at once.** A single resource covers the gateways, the
  controller and every app with native OIDC. No per-app or per-policy edits are needed.
- **The traffic is already identity-carrying.** It travels as ztunnel HBONE with STRICT mTLS
  ([ADR 0005](0005-istio-ambient-mesh-over-cilium.md)) and never leaves the cluster.
- **Replica choice does not matter for back-channel calls.** ztunnel load-balances per
  connection, with no session affinity:
  - Kanidm OAuth2 authorization codes carry no server-side state. They are encrypted with the
    client's key and decrypted on exchange (`server/lib/src/idm/oauth2.rs`, v1.12.3), so any
    replica can redeem one.
  - The OAuth2 session is written at exchange time, and refreshes come minutes later, after
    replication.
  - Browser traffic still enters through the external gateway, whose BackendTrafficPolicy keeps a
    client on one replica.
- **The FQDN policies no longer do anything for meshed callers.** Under ambient, the connection
  reaches Cilium only as HBONE on port 15008, which `cluster-ambient-hbone` allows mesh-wide.
  Cilium FQDN or port-443/8443 rules cannot see it. Keeping those policies would document a control
  that does not apply. Every pod they selected still has another egress policy, including
  `cluster-ambient-hbone`, so its default-deny egress enforcement is unchanged.

## Consequences

- **Only meshed callers can reach Kanidm in-cluster.** With the FQDN policies gone, a pod outside
  the mesh has no allowed egress to the public endpoint. Today no such pod calls Kanidm (checked
  against 7 days of Hubble DNS lookups). A new non-mesh caller needs an explicit policy or mesh
  enrollment.
- **In-cluster callers bypass the WAF and CrowdSec.** Those protect the internet edge. Callers here
  are cluster workloads under default-deny policies and STRICT mTLS.
- **There is no in-cluster authorization gate on Kanidm yet.**
  - The `egress.policy.home.arpa/auth` label is retained on workloads but is currently not
    enforced. Any meshed pod can open a connection to Kanidm, which is internet-facing anyway.
  - An Istio `AuthorizationPolicy` by caller principal is the intended gate. It is blocked because
    Kaniop (v0.26.0 and `master`) cannot set a Kubernetes service account on the Kanidm server
    StatefulSet or the mail-sender Deployment. Both run as `kanidm-system/default`, so their
    principals are not distinguishable.
- **Gatus's `auth` check now exercises the in-cluster path,** not the public one.
- **Browser logins from the LAN are unchanged.** They still resolve `auth.${DOMAIN}` to Cloudflare.
- **Follow-ups.**
  - Contribute Kubernetes service-account support for the server and mail-sender workloads to
    Kaniop. Then add a principal-based `AuthorizationPolicy` on the Kanidm pods and drop the
    `egress.policy.home.arpa/auth` label.
  - Add a LAN DNS record on the UDM pointing `auth.${DOMAIN}` at the external gateway, so home
    browser logins skip Cloudflare.
  - Move the public `auth.${DOMAIN}` availability check to an external monitor.

## Alternatives considered

- **CoreDNS split-horizon** (rewrite `auth.${DOMAIN}` to an in-cluster Service). It covers non-mesh
  pods too, but changes cluster-wide DNS for a public name. It also needs a new port-443 Service and
  Cilium policy rewrites (FQDN rules stop matching once the name resolves to a ClusterIP), plus a
  STRICT-mTLS exception for non-mesh callers.
- **Per-SecurityPolicy `backendRefs`** (Envoy Gateway `oidc.provider.backendRefs` /
  `remoteJWKS.backendRefs`). It fixes only the gateways, not the apps with native OIDC or the
  controller's discovery. It also means about 36 blocks across 20 SecurityPolicies, plus a
  ReferenceGrant listing every consumer namespace.
- **Status quo.** It keeps every login dependent on the WAN round trip through Cloudflare and the
  external gateway, at the measured multi-second tail.
