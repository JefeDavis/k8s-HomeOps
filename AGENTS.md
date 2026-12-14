# Repository instructions

This file is the canonical, agent-independent source of repository policy. Essential rules live here directly; do not rely on agent-specific import syntax to load them.

## Repository map

- `kubernetes/apps/<namespace>/<app>/`: application Flux Kustomizations, HelmReleases, chart sources, and configuration.
- `kubernetes/cluster/`: cluster-scoped global objects (e.g. PriorityClasses, CiliumClusterwideNetworkPolicies).
- `kubernetes/components/`: reusable Kustomize components, including CloudNativePG, and backups.
- `talos/`: Talos templates, node overrides, version pins, and mise operational tasks.
- `bootstrap/`: cluster bootstrap helmfiles and mise tasks.
- `infrastructure/`: Terraform for the GCP KMS key used by SOPS, and UDM Pro on-boot setup notes.
- `hack/`: one-off migration and maintenance scripts.
- `.forgejo/workflows/`: Forgejo Actions: `ci.yaml` (CI: `flate test` and actionlint on pushes to `main` and PRs) and `label-sync.yaml` (syncs `.forgejo/labels.yaml`). AI PR review is not a workflow: it is the in-cluster kritika app at `kubernetes/apps/kritika-system/kritika`.
- `.renovaterc.json5` and `.renovate/`: Renovate configuration and local presets.
- `.mise/config.toml`: tool versions and environment; per-directory `mise.toml` files (`kubernetes/`, `talos/`, `bootstrap/`): operational tasks.
- `design/` architecture decision records (ADRs) and reference architecture documentation

- Kubernetes applications live under `kubernetes/apps/<namespace>/<app>/`. Follow existing neighboring applications rather than assuming a shared-base or multi-cluster overlay layout.
- `metadata.namespace` is intentionally omitted on every object under `kubernetes/apps/`, Flux Kustomizations included. The only exception is an object deliberately placed in another namespace by a Kustomization without `targetNamespace` (e.g. `multus-config`'s `iot-vlan` in `network`). Namespace kustomizations at `kubernetes/apps/<namespace>/kustomization.yaml` set `namespace:` and include `kubernetes/components/namespace-defaults`, which creates the Namespace and its token-less `default` ServiceAccount and rewrites each Flux Kustomization's `spec.targetNamespace` to that namespace. A Kustomization that deploys elsewhere (the `-exceptions` stacks) carries `kustomize.home.arpa/target-namespace`, restored in `kubernetes/apps/kustomization.yaml`. Do not add redundant namespaces or flag their absence without checking that chain.
- Prefer immutable `@sha256:` digests for container images. OCI Helm chart sources use `OCIRepository.spec.ref.tag` or a version selector; do not apply the container-image digest convention to chart references.
- For dependency reviews, verify upstream changes using available read-only release notes, changelogs, source comparisons, or image metadata. Helm chart and container-image reviews require upstream evidence, not only Renovate's description. Report unavailable evidence as unverified; never invent tool results or compatibility claims.
- When editing YAML, read `.agents/instructions/sorting.instructions.md` and preserve its Kubernetes and app-template ordering conventions. Avoid unrelated sorting churn, and do not reorder configuration embedded in string fields.
- Application workloads normally use Flux HelmReleases with `spec.chartRef` pointing to a per-app `OCIRepository` in `ocirepo.yaml`. Follow the add-app skill for scaffolding; existing raw manifests and operator-managed resources are not automatically violations.
- Keep component-specific documentation alongside its configuration. Do not copy another home-ops repository's paths, architecture, or operational commands without checking this tree.
- Third-party charts run their chart's default images. Override an image only to switch registry or for a documented pin.

## Architecture conventions

Accepted ADRs in `design/adr/` are binding. A change that follows an ADR is not a review finding; a change that departs from one needs a new or amended ADR. The ones most changes touch:

- Gateway API ingress through internal and external gateways, with the Coraza WAF on the external one (0006).
- Istio ambient mesh with STRICT mTLS; Cilium owns the datapath and network policy (0005).
- A PDB and hostname topology spread on every workload (0009).
- Requests and a memory limit on every container; no CPU limits outside documented exceptions (0010).
- Explicit PriorityClasses for platform workloads; applications get the global default `application-default` (0011).
- `automountServiceAccountToken: false` on ServiceAccounts and pods; workloads that call the API mount a projected token (0012).
- Cluster-authored labels and annotations live under `home.arpa` (0014).
- `dependsOn` only for real runtime ordering, never just for CRD presence (0004).

Every app ships per-direction default-deny CiliumNetworkPolicies in its `_networkpolicies/` directory, opted into with `home.arpa` labels. A new traffic path needs a matching policy change.

Pod security is enforced by Kyverno (restricted Pod Security Standard plus a read-only root filesystem policy). The policies currently run in Audit mode in the cluster: check changed workloads offline with the kyverno skill, and do not switch policies to Enforce or Deny unless explicitly asked.

## Forge and delivery

- The repository is hosted on Forgejo (`git.davishaus.dev`). Use `fjo` for PRs, issues and Actions there; `gh` does not work against it. Upstream projects on GitHub are read with `gh`.
- Flux reconciles `main` through a webhook on push; a merge rolls out within minutes without a manual reconcile.

## Secrets and operational safety

- Never commit plaintext credentials, resolved secrets, kubeconfigs, or Talos client configuration. Kubernetes application secrets are SOPS-encrypted (`*.sops.yaml`, a local age key and a remote GCP KMS key). external-secrets generates and templates secrets from them; it is not connected to an external vault such as 1Password. Keep secret values out of inline Helm values.
- Treat persistent-volume changes, CloudNativePG bootstrap/recovery and object-store settings, backup policies, resource renames, and Flux `prune`/`suspend` changes as potential data-loss or availability risks. Inspect affected consumers and rendered changes before recommending them.
- CloudNativePG components live under `kubernetes/components/cnpg/`. Read the existing cluster configuration before changing bootstrap behavior; do not replace recovery with `initdb` as a generic fix.
- Repository edits do not authorize live infrastructure changes. Do not apply, reconcile, upgrade, delete, reset, or seed infrastructure unless the user explicitly requests that operation.

## Validation

Use the repository's mise-managed tools and inspect `mise` for available tasks.

For Kubernetes manifest changes, inspect the rendered impact when tools and network access permit:

```sh
flate test all --path ./kubernetes
flate diff all --path ./kubernetes --base origin/main
```

These commands may fetch upstream sources. They do not replace checking CRDs, secrets, or runtime behavior omitted from rendered output. For documentation-only changes, targeted reference and whitespace checks are sufficient. Report which checks ran and any validation gaps; do not claim an unavailable render or test passed.

For Talos/Kubernetes upgrades, read the installer and kubelet image pins in `talos/cluster.yaml.j2`, plus the node overrides in `talos/nodes/` and the tasks in `talos/mise.toml`. Verify the target Kubernetes version against the specific Talos release's published support matrix and cite it in reviews; an unchecked pairing is unverified, not implicitly compatible.

## Task guidance

Read the matching skill before performing these tasks:

- Add a Kubernetes application: `.agents/skills/add-app/SKILL.md`.
- Review a pull request or Renovate update: `.agents/skills/pr-review/SKILL.md`.
- Review a pull request in CI: also read `.agents/instructions/pr-review.instructions.md` for output format.
- Inspect a container image or OCI chart: `.agents/instructions/registry.instructions.md`.
- Render or diff HelmReleases and Kustomizations: `.agents/skills/flate/SKILL.md`.
- Check pod security, Kyverno policies or PolicyExceptions: `.agents/skills/kyverno/SKILL.md`.

Detailed task guidance does not grant tool permissions or override repository policy. CI consumers must explicitly load the applicable guidance; Markdown references are not automatic includes.

## Instruction ownership

- Keep shared policy in this file, task workflows in `.agents/skills/`, and detailed conditional guidance in `.agents/instructions/`. Do not duplicate policy in task files.
- `CLAUDE.md` and `.claude/skills` are compatibility symlinks to the canonical instructions and skills. Keep agent-specific directories limited to adapters and configuration, not alternative copies of shared guidance.
- Keep personal model preferences, credentials, permissions, and MCP configuration in user-level configuration, synchronized through dotfiles or another user-configuration mechanism when needed across machines.
