---
name: flate
description: |-
  Use this skill for any Flux HelmRelease (HR), chart, or Kustomization (ks.yaml) question in a GitOps repo where the answer is the YAML after rendering, not the source file. Load it before running helm template, kustomize build, or flux build, or before reading chart templates. It covers the `flate` CLI and its pitfalls (wrong tree via FLATE_PATH, empty diffs, hidden Secrets, capability defaults). Examples:
  - Show the Deployment, Service, HTTPRoute, ports, or env a chart produces, or check that they line up.
  - Work out what values, valuesFrom, or postBuild ${VARS} resolve to.
  - List every image the repo deploys, including tags and digests.
  - Check whether an edited HR or ks still renders and nothing else broke.
  - Diff a branch or PR.
  - Re-render under a different kube version or API capabilities.

  Do not use it for live-cluster debugging (kubectl, pod logs, stuck releases), writing new apps or network policies, SOPS decryption, or Renovate config.
---

# flate

`flate` renders a Flux repository the way Flux would — fetching GitRepository/OCIRepository/HelmRepository
sources, applying Kustomize, `postBuild` substitutions, HelmRelease `valuesFrom`, and dependency
ordering — entirely offline. It has four jobs: **build** (print YAML), **diff** (compare against a
baseline), **test** (pass/fail per object), **get** (list things).

Run it from the repo root and **always pass `-p`** pointing at the Flux tree (e.g. `-p kubernetes`).
Every flag has a `FLATE_*` environment variable, and repos often set `FLATE_PATH` for you (e.g. in
mise's `[env]`), sometimes as an **absolute path to one checkout**. Then a bare `flate test` in a
worktree, a second clone, or a scratch copy silently checks that other checkout instead, and
reports a pass for files you never touched. An explicit `-p` overrides it. Run
`env | grep FLATE_` once if results don't match your edits. In agent sessions also set
`FLATE_NO_PROGRESS=1` (or pass `--no-progress`) so the live progress display doesn't clutter stderr.

## The one mental model you need: ks vs hr output

These print very different things, and picking the wrong one is the most common mistake:

| Command                         | Prints                                                                                                                                      | Use it to see                                                      |
| ------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------ |
| `flate build ks <name> -n <ns>` | What the Flux **Kustomization** applies: the `HelmRelease`, `OCIRepository`, plain manifests — after Kustomize and `postBuild` substitution | Whether the HR object, its values, and sibling manifests are right |
| `flate build hr <name> -n <ns>` | What the **Helm chart** renders for that HelmRelease: Deployments, Services, PVCs, Routes…                                                  | The actual workload objects Helm will create                       |

So "render the helmrelease" almost always means `build hr`; "render the kustomization" or "what
does this ks.yaml apply" means `build ks`. If unsure, run both.

Names are the Flux object's `metadata.name`, not a directory. Pass `-n <namespace>` whenever you
name an object — names repeat across namespaces. Use `flate get hr` / `flate get ks` to find them.
One app often has several Kustomizations (e.g. `chaptarr` and `chaptarr-database`), so list before
assuming there's only one.

## Common operations

```bash
# Find things
flate get hr -p kubernetes -n media             # NAMESPACE NAME CHART VERSION SOURCE (empty? see below)
flate get ks -p kubernetes -n media             # NAMESPACE NAME PATH
flate get images -p kubernetes -n media         # every container image the render produces

# Render
flate build hr ollama -n ai -p kubernetes                       # chart output for one HR
flate build hr ollama -n ai -p kubernetes --only-kinds Deployment,Service
flate build ks ollama -n ai -p kubernetes                       # what the Flux ks applies
flate build -p kubernetes -n ai                                 # everything in a namespace
flate build hr ollama -n ai -p kubernetes -o json | jq '.[] | select(.kind=="Deployment")'

# Validate (what CI usually runs) — exits 1 on any failure
flate test -p kubernetes
flate test hr ollama -n ai -p kubernetes

# What changed vs main / another revision
flate diff -p kubernetes --base main            # human-readable, field-level
flate diff -p kubernetes --base main -o brief   # one-line summary
flate diff -p kubernetes --base main -o github  # markdown for a PR comment
flate diff images -p kubernetes --base main     # image changes only
flate build -p kubernetes --base main           # render only objects affected by the change
```

To inspect output, pipe YAML through `yq`
(`yq 'select(.kind=="Deployment") | .spec.template.spec.containers[].image'`) or use `-o json` with
`jq`. Keep output small: a whole-cluster `flate build` is thousands of lines, so scope with `-n`, a
name, or `--only-kinds` before printing it into the conversation.

## Things that will trip you up

- **A result that ignores your edit means flate read a different tree.** Check `FLATE_PATH` (see
  above) and pass `-p` explicitly before debugging anything else.
- **Use plain `flate diff`, not `flate diff hr <name>`.** The `hr`/`ks` diff subcommands can print
  nothing for a HelmRelease change even when plain `flate diff` shows both the HR values change and
  the resulting Deployment change. Scope with `-n <ns>` instead of a name. If a diff is
  unexpectedly empty, rerun with `-o brief` to confirm whether anything changed at all.
- **`flate get hr -n <ns>` can miss HelmReleases whose namespace comes from the Kustomization's
  `targetNamespace`.** In that case it prints only the header row, even though the same HelmRelease
  shows up without `-n` and `build hr`/`test -n` handle it fine. If `get hr -n` comes back empty,
  list without `-n` and filter with `grep` before concluding the release doesn't exist.
- **`get hr` prints `⚠ StaleValues` warnings** for values the chart doesn't use, e.g. a misspelled
  or misplaced key. A HelmRelease can pass `test` and still have these, so check for warnings after
  adding or editing values.
- **`--base` compares against a committed revision.** Your working tree (including uncommitted
  edits) is the "new" side. With neither `--base` nor `-P/--path-orig`, `diff` picks a revision
  itself. To compare two arbitrary directories use `-P <other-dir>`.
- **Secrets and CRDs are hidden by default** (`--skip-kinds Secret,CustomResourceDefinition`). If
  the question is about either, override with `--skip-kinds ''` or `--only-kinds Secret`.
- **SOPS-encrypted values count as missing.** A `${VAR}` sourced from an encrypted Secret stays
  unsubstituted (or blocks under `--strict-substitutions`). Use `--supply` with a dummy object to
  fill it — see `references/inputs.md`.
- **Helm renders as a fresh install** against `--kube-version` (defaults to a recent release).
  Charts that branch on `.Capabilities` may need `--kube-version` / `--api-versions` to match the
  real cluster.
- **Trust exit codes.** `build` and `test` exit 1 on a render failure; `diff` exits 0 whether or not
  anything changed.

## Checking one app with flate

Use this when the request is to check, test, or validate an app. For a plain "render X" or "show me
what X produces", just run the build and answer, without the extra test and warning passes. When
checking, cover every Flux object that belongs to the app, not just one:

1. `flate get ks -p kubernetes -n <ns> | grep <app>` finds all of its Kustomizations (app, database,
   etc.).
2. `flate test -p kubernetes -n <ns>` gives pass/fail for the namespace. Report the lines for this
   app, and say whether anything else in the namespace broke.
3. `flate get hr -p kubernetes | grep -w <app>` checks for `⚠ StaleValues` warnings that mention
   the app.
4. `flate build hr <app> -n <ns> -p kubernetes` (plus `--only-kinds` or `yq`) sanity-checks what
   actually renders: image, ports, probes, volumes, routes.
5. If the app is uncommitted or on a branch, `flate diff -p kubernetes -n <ns> --base main` shows
   exactly what it adds.

Report a short flate verdict first (passes or fails, plus any warnings), then the details.

## Reading `flate test` output

```
  ✓  Kustomization  ai/ollama
  ✗  HelmRelease    ai/ollama  helm template: values don't meet the specifications of the schema(s)...
         app-template:
         - at '/controllers': got number, want object
  ⊘  Kustomization  ai/open-webui  blocked by kanidm-system/kanidm-instance: postBuild: variable not set ...

  ✗ 5 passed · 1 failed · 1 blocked   1.3s
```

`✓` passed. `✗` failed; the message after it is the real error, usually a Helm schema/template or
Kustomize problem. `⊘` is blocked: something it depends on (a `dependsOn` target or a required
input) failed, and the text names it. Fix the first `✗`, or the root of a `⊘` chain, first; blocked
items usually clear once their dependency renders.

## Going deeper (load only when needed)

- `references/commands.md` — every subcommand, alias, flag, output format, and `FLATE_*` env var.
  Read it when you need a flag not shown above or want to script against flate's output.
- `references/diffing.md` — diff workflows: reviewing a branch or PR, `--base` vs `--path-orig`,
  output formats, silencing noisy fields, image diffs. Read it when reviewing a change or producing
  a diff for someone.
- `references/inputs.md` — missing or encrypted inputs, `--supply`, `--strict-substitutions`,
  `--allow-missing-kinds`, `--source-root`, private registries, Helm capabilities, caching, CI.
  Read it when a render fails or blocks for a reason other than a plain YAML or values bug.

If none of these answers it, `flate <command> [subcommand] --help` is authoritative for the
installed version (`flate --version`), and the upstream README is at
https://github.com/home-operations/flate (`gh repo view home-operations/flate`).
