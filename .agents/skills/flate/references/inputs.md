# Inputs, failures, and environment

Read this when a render fails or blocks for something other than a plain YAML or values mistake.

## Contents

- Triage: which kind of failure is this?
- Encrypted or missing inputs (`--supply`)
- Substitutions (`postBuild`)
- Missing referenced objects (`--allow-missing-kinds`)
- Sources published from a subdirectory (`--source-root`)
- Private registries and sources
- Helm capabilities (`--kube-version`, `--api-versions`)
- Caching and speed
- CI and pre-commit

## Triage

| Symptom in `flate test` / `build`                                                                     | Likely cause                                                                                         | Go to                        |
| ----------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------- | ---------------------------- |
| `helm template: values don't meet the specifications of the schema(s)`                                | Bad values. A real bug                                                                               | Fix the HelmRelease values   |
| `helm template: ... error calling ...` / template nil pointer                                         | Values missing a key the chart needs, or a `.Capabilities` check                                     | Values, or Helm capabilities |
| `⊘ ... blocked by <ns>/<name>`                                                                        | A dependency failed                                                                                  | Fix `<ns>/<name>` first      |
| `postBuild: variable not set (strict mode): "X"`                                                      | `${X}` has no value offline, usually from a SOPS Secret                                              | Substitutions                |
| `... is unreadable offline; supply a readable document` / `produced in the cluster with unknown data` | A Secret/ConfigMap referenced by `valuesFrom` or `substituteFrom` is encrypted or created at runtime | Encrypted or missing inputs  |
| Literal `${X}` left in rendered output                                                                | Same as above, without strict mode                                                                   | Substitutions                |
| Auth / 401 / 403 fetching a chart or repo                                                             | Private source                                                                                       | Private registries           |
| `kustomize build` path not found                                                                      | Wrong `path:` or source root                                                                         | Source roots                 |

Add `--log-level debug` to see which source and object flate was resolving when it failed.

## Encrypted or missing inputs: `--supply`

flate never decrypts SOPS. Encrypted keys are treated as missing, and objects created only in the
cluster (e.g. by external-secrets) don't exist offline. `--supply FILE` provides
**reference-only** Kubernetes objects. flate uses them to satisfy `valuesFrom`, `substituteFrom`, and
similar lookups. It does not emit them as output. Supplied values may appear in the rendered YAML, so
use obviously fake values.

```yaml
# offline-inputs.yaml
apiVersion: v1
kind: Secret
metadata:
  name: cluster-secrets
  namespace: flux-system
stringData:
  DOMAIN: example.com
  SECRET_TOKEN: dummy
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: app-values
  namespace: media
data:
  values.yaml: |
    replicas: 1
```

```bash
flate test -p kubernetes --supply ./offline-inputs.yaml
cat offline-inputs.yaml | flate build -p kubernetes --supply -   # stdin, at most once
```

Match `name`/`namespace` to whatever the Kustomization or HelmRelease references. Keep the file out of
any directory Flux syncs. Never put real secrets in it.

## Substitutions

Flux `postBuild.substitute` / `substituteFrom` replaces `${VAR}` and `${VAR:=default}`. Offline:

- Values from plain ConfigMaps or Secrets in the repo work normally.
- Values from SOPS Secrets are missing. Without strict mode the `${VAR}` stays literally in the output.
  This often still renders but can break Helm or schema validation downstream.
- `--strict-substitutions` turns any undefined variable without a default into a failure. This
  catches typos, but in a repo with SOPS-backed variables everything downstream blocks. Pair it with
  `--supply` that defines those variables.

## Missing referenced objects: `--allow-missing-kinds`

If a render references an object kind flate can't find and the reference is optional or cluster-only,
`--allow-missing-kinds Secret,ConfigMap` lets it proceed instead of failing. Prefer `--supply` when
the content matters for the render.

## Sources published from a subdirectory: `--source-root`

When a GitRepository/OCIRepository artifact is built from a subdirectory of a checkout (or from a
different local repo), tell flate where its paths are rooted:

```bash
flate build -p kubernetes --source-root flux-system/k8s-homeops=. --source-root apps=../apps-repo
```

The env form `FLATE_SOURCE_ROOT` separates entries with `:`, and explicit flags replace it.
ArtifactGenerator/ExternalArtifact sources are modelled natively, so they need no flag.

## Private registries and sources

- OCI charts and images: `--registry-config ~/.docker/config.json` (or the Helm registry config).
- Git/Helm repos needing auth: flate uses credential Secrets present in the repo or supplied with
  `--supply`, plus the machine's own credentials.
- `--restrict-egress` blocks private-address fetches. Leave it off when sources live on the LAN.

## Helm capabilities

Helm renders each release as a fresh install. Charts that check `.Capabilities.KubeVersion` or
`.Capabilities.APIVersions.Has "..."` (e.g. to choose `policy/v1` or enable a ServiceMonitor) render
according to what flate reports. Match the real cluster:

```bash
flate build hr kube-prometheus-stack -n observability -p kubernetes \
  --kube-version 1.37.2 --api-versions monitoring.coreos.com/v1,gateway.networking.k8s.io/v1
```

`lookup` calls return empty offline, and DNS functions are off unless you pass `--enable-dns`.

## Caching and speed

- `--cache-dir ~/.cache/flate` (or `FLATE_CACHE_DIR`) reuses fetched sources and renders across runs.
  This makes repeated `test`/`diff` much faster.
- `flate cache gc` prunes stale entries.
- Scope with `-n`, a name, or `--base <rev>` (affected objects only) instead of rendering everything.
- `--concurrency` caps parallel reconciles if the machine or a registry is struggling.

## CI and pre-commit

GitHub Actions:

```yaml
- uses: home-operations/flate/action@v0.8.0 # sets FLATE_BASE to the default branch, FLATE_CACHE_DIR
  with:
    cache: true
- run: flate test --path ./kubernetes
```

The action sets `FLATE_BASE`, so `build`/`get`/`test` only process affected objects. Pass `--base=` to
force a full run. Outside GitHub (e.g. Forgejo), install the binary another way (mise:
`mise exec "aqua:home-operations/flate@<version>" -- flate test`) and set `FLATE_PATH`.

pre-commit:

```yaml
repos:
  - repo: https://github.com/home-operations/flate
    rev: v0.8.0
    hooks:
      - id: flate
```
