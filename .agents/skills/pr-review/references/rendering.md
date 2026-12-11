# Rendering the change

The rendered diff shows what Flux will apply: a one-line chart bump or values change can fan out
across many resources, and chart defaults change even when this repo's values do not.

## Konflate (preferred, and the only option in CI)

Konflate (`kubernetes/apps/flux-system/konflate`) renders every tracked PR at head vs merge-base. Its
summary is usually injected into the CI review corpus already. The MCP tool prefix depends on the
client (`mcp__konflate__*` in kritika, `mcp__homeops__konflate_*` through the homeops gateway); the
tools are the same:

- `get_pr_summary(number)`: blast radius (added/changed/removed), caution lint (data loss, immutable
  fields, RBAC, `suspend`/`prune`), image changes, render failures. Call first if the corpus lacks it.
- `get_pr_diff(number)`: the full rendered diff, when the git diff hides the real change.
- `list_pull_requests`: whether Konflate tracks this PR. Not listed → no render evidence: say
  **unverified**.

Cautions become caveats or blockers by severity. A render failure of the changed object is a
blocker; one unrelated failure elsewhere is not proof the upgrade fails.

## flate (local)

Load the `flate` skill for the CLI. Repo specifics:

- `FLATE_PATH` is set by `.mise/config.toml` to `<checkout>/kubernetes`; in a worktree or second clone pass
  `-p kubernetes` explicitly so you render the tree you are reviewing.
- `flate diff -p kubernetes --base origin/main` for the PR's impact; `flate diff images` for image
  changes; `flate build hr <name> -n <ns>` for one chart's output.
- `--base` never renders the FluxInstance root layer, so changes to shared components or the
  instance patches are only exercised by a full `flate test` (what CI runs).
- kritika's checkout has no git history: only the head renders, so there is no local diff there.

## What a render proves and doesn't

- A successful render of the new chart proves the tag exists and the values fit its schema. It does
  not prove runtime behaviour, migrations or CRD compatibility.
- Renders may omit CRDs and Secret data (SOPS-encrypted secrets are not decrypted); absence there is
  not evidence of no change.
- Watch for: resource names, label values, selectors, ports, Services, RBAC, storage classes, CRDs,
  probes, immutable fields (StatefulSet `volumeClaimTemplates`, selectors) and PVC behaviour.
