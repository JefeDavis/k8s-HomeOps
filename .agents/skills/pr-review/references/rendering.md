# Rendering the change

The rendered output shows what Flux will apply: a one-line chart bump or values change can fan out
across many resources, and chart defaults change even when this repo's values do not.

Render with flate: load the `flate` skill for the commands (build vs diff vs test, scoping, its
pitfalls). Only what is specific to this repo and to reviews is below.

## Repo specifics

- `FLATE_PATH` is set by `.mise/config.toml` to `<checkout>/kubernetes`; in a worktree or second clone pass
  `-p kubernetes` explicitly so you render the tree you are reviewing.
- Compare against `origin/main` when git history is available.
- `--base` never renders the FluxInstance root layer, so changes to shared components or the
  instance patches are only exercised by a full `flate test` (what CI runs).
- A render failure of the changed object is a blocker; one unrelated failure elsewhere is not proof
  the upgrade fails.

## In kritika

- The checkout has no git history, so there is no `--base` diff: render the head and compare it with
  the git diff and the chart at the old version.
- Commands run without a shell: no pipes, redirects or `&&`. Narrow output with flate's own flags
  instead of piping it through `yq`.
- A render that could not run is reported as **unverified**, not as passing.

## What a render proves and doesn't

- A successful render of the new chart proves the tag exists and the values fit its schema. It does
  not prove runtime behaviour, migrations or CRD compatibility.
- Renders may omit CRDs and Secret data (SOPS-encrypted secrets are not decrypted); absence there is
  not evidence of no change.
- Watch for: resource names, label values, selectors, ports, Services, RBAC, storage classes, CRDs,
  probes, immutable fields (StatefulSet `volumeClaimTemplates`, selectors) and PVC behaviour.
