# Checking a change against this repo's conventions

Load this when a PR adds or changes app manifests (not for plain version or digest bumps). The rules
themselves live in `AGENTS.md`, the ADRs in `design/adr/` and the add-app skill's hardening
checklist; this file only maps what changed to where its rule lives. Following a convention is
never a finding; departing from one is, unless the PR adds or amends the ADR.

| What the PR changes                                              | Check against                                                                                         |
| ---------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| Pod spec, `securityContext`, capabilities, volumes, `hostPath`   | Kyverno check (below); kyverno skill                                                                  |
| A `PolicyException`                                              | kyverno skill `references/exceptions.md` (justification annotation, narrowest match)                  |
| ServiceAccount, `automountServiceAccountToken`, projected tokens | ADR 0012; kyverno skill `references/serviceaccount-tokens.md`                                         |
| `resources`                                                      | ADR 0010: requests + memory limit everywhere, no CPU limit outside documented exceptions              |
| Replicas, PDB, `topologySpreadConstraints`                       | ADR 0009                                                                                              |
| `priorityClassName`                                              | ADR 0011 (apps get `application-default` by default; platform classes only for platform roles)        |
| HTTPRoute, ListenerSet, hostnames, `parentRefs`                  | ADR 0006: internal vs external gateway; external exposure goes through the CrowdSec AppSec WAF (0019) |
| New traffic: a new peer, port, egress target or route            | the app's `_networkpolicies/` (default-deny per direction) and its `*.policy.home.arpa` labels        |
| A new label or annotation key                                    | ADR 0014: cluster-authored keys under `home.arpa`                                                     |
| Log format annotations                                           | ADR 0013: `logs.observability.home.arpa/format`; JSON needs no annotation                             |
| Namespace joining or leaving the mesh, PeerAuthentication        | ADR 0005; STRICT mTLS breaks non-mesh clients (e.g. macvlan IoT traffic)                              |
| `dependsOn` in `ks.yaml`                                         | ADR 0004: runtime ordering only, never just for CRD presence                                          |
| `ks.yaml` `sourceRef`                                            | ADR 0015: app Kustomizations use their `ExternalArtifact` (`flux-system/flux` itself excepted)        |
| PVCs, backup wiring                                              | ADR 0007 (Volsync → Kopiur migration); `AGENTS.md` data-loss rules                                    |
| Databases                                                        | `kubernetes/components/cnpg/`; `AGENTS.md` CNPG rules                                                 |
| Redis-compatible caches                                          | ADR 0017: Dragonfly via the operator and its component                                                |
| OIDC clients                                                     | ADR 0016: Kanidm via Kaniop CRs                                                                       |
| Secrets                                                          | SOPS-encrypted `*.sops.yaml`; ExternalSecrets only generate or template from them                     |
| Images                                                           | `@sha256:` digests on images the repo sets; third-party charts keep their default images              |
| YAML key order                                                   | `.agents/instructions/sorting.instructions.md` (flag only churn the PR introduced)                    |

## Kyverno check

Run it when the PR changes anything that ends up in a pod spec (workload values, chart version of a
workload chart, `postRenderers`) or a `PolicyException`. Policies run in Audit mode in the cluster, so
a violation deploys anyway: the review is where it gets caught.

1. Find every Flux Kustomization of each affected app: `flate get ks -p kubernetes -n <namespace>`.
2. Run `.agents/skills/kyverno/scripts/check-app.sh -n <namespace> <ks> [<ks>...]` at the PR head.
   Clean is `fail: 0, error: 0`; `skip` means an existing exception covered it.
3. To tell new from pre-existing failures, run the same check on `main` (or compare with the
   live PolicyReports, kyverno skill `references/policy-reports.md`). Only failures the PR
   introduces are findings; pre-existing ones are at most a note.
4. A new failure is a finding on the changed line: name the policy and the container, and say
   whether it should be fixed (the default) or excepted, following the kyverno skill's
   "Fix or except?" guidance. A new exception without a `policies.kyverno.io/justification`
   annotation makes the script exit 3; that is a finding too.

The script needs `flate`, `kyverno` and `yq`. Where they are missing (for example in a sandboxed CI
runner), say the Kyverno check is **unverified** and list the pod-spec changes a human should check;
do not skip it silently. Offline rendering also misses pods operators create at runtime: note
operator-managed workloads as a post-merge PolicyReport check.
