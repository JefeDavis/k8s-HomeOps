# flate command reference

Verified against flate 0.8.x. If a flag here is rejected, check `flate <cmd> --help` — the installed
version is authoritative.

## Contents

- Command tree
- Selecting what to process
- Output formats
- Render-behaviour flags
- Diff-only flags
- Global flags and environment variables

## Command tree

```
flate build [all|hr|ks] [name]      Render Flux objects to YAML/JSON (default: all)
flate diff  [all|hr|ks|images] [name]  Diff rendered output against a baseline (default: all)
flate test  [all|hr|ks] [name]      Report per-object reconcile status; exit 1 on failure
flate get   [all|hr|ks|images]      List resources (default: all = every ks and hr)
flate cache gc                      Prune stale cache tags and unused Git generations
```

Aliases: `hr` = `helmrelease` = `helmreleases`; `ks` = `kustomization` = `kustomizations`.

`build`, `diff`, `test` and `get` share almost every flag below.

## Selecting what to process

| Flag                  | Env                | Meaning                                                                                                                                        |
| --------------------- | ------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------- |
| `-p, --path DIR`      | `FLATE_PATH`       | Root of the Flux manifests (default `.`)                                                                                                       |
| `-n, --namespace NS`  | `FLATE_NAMESPACE`  | Only resources in this namespace                                                                                                               |
| `[name]` positional   | —                  | One object by `metadata.name` (pair with `-n`)                                                                                                 |
| `--base REV`          | `FLATE_BASE`       | On `build`/`get`/`test`: only objects affected by changes since `REV`. On `diff`: the baseline. Pass `--base=` to clear an inherited env value |
| `-P, --path-orig DIR` | `FLATE_PATH_ORIG`  | Baseline directory (mutually exclusive with `--base`)                                                                                          |
| `--only-kinds K1,K2`  | `FLATE_ONLY_KINDS` | Keep only these output kinds                                                                                                                   |
| `--skip-kinds K1,K2`  | `FLATE_SKIP_KINDS` | Drop these output kinds (default `Secret,CustomResourceDefinition`; `''` to show all)                                                          |

## Output formats (`-o, --output`, env `FLATE_OUTPUT`)

| Command | Formats                                                               | Default |
| ------- | --------------------------------------------------------------------- | ------- |
| `build` | `yaml`, `json` (a JSON array of objects)                              | `yaml`  |
| `get`   | `table`, `yaml`, `json`, `name`                                       | `table` |
| `diff`  | `human`, `brief`, `diff`, `github`, `gitlab`, `gitea`, `html`, `json` | `human` |
| `test`  | (fixed: ✓ / ✗ / ⊘ lines plus a summary)                               | —       |

`get -o name` is handy for loops: `for hr in $(flate get hr -n media -o name); do ...; done`.

## Render-behaviour flags

| Flag                                           | Env                                   | Meaning                                                                               |
| ---------------------------------------------- | ------------------------------------- | ------------------------------------------------------------------------------------- |
| `--kube-version V`                             | `FLATE_KUBE_VERSION`                  | Kubernetes version Helm sees in `.Capabilities`                                       |
| `-a, --api-versions A,B`                       | `FLATE_API_VERSIONS`                  | Extra API versions Helm reports as available                                          |
| `--supply FILE` (repeatable, `-` = stdin once) | `FLATE_SUPPLY`                        | Reference-only YAML objects (Secrets, ConfigMaps…) to satisfy inputs; see `inputs.md` |
| `--strict-substitutions`                       | `FLATE_STRICT_SUBSTITUTIONS`          | Fail on `${VAR}` with no value and no default                                         |
| `--allow-missing-kinds K1,K2`                  | `FLATE_ALLOW_MISSING_KINDS`           | Tolerate missing input objects of these kinds                                         |
| `--source-root [ns/]name=DIR` (repeatable)     | `FLATE_SOURCE_ROOT` (`:`-separated)   | Resolve a source's paths from a local directory                                       |
| `--registry-config FILE`                       | `FLATE_REGISTRY_CONFIG`               | Docker/Helm credential store for private OCI registries                               |
| `--enable-dns`                                 | `FLATE_ENABLE_DNS`                    | Allow DNS lookups in Helm templates (`getHostByName`)                                 |
| `--disable-chart-digest-tracking`              | `FLATE_DISABLE_CHART_DIGEST_TRACKING` | Drop digest suffixes from OCI chart versions (`app-template-5.3.0_0e13…` → `5.3.0`)   |
| `--git-depth N`                                | `FLATE_GIT_DEPTH`                     | Git fetch depth (default 1; 0 = full history)                                         |
| `--cache-dir DIR`                              | `FLATE_CACHE_DIR`                     | Persist fetched sources and renders across runs                                       |
| `--concurrency N`                              | `FLATE_CONCURRENCY`                   | Parallel reconciles (default 48; 0 = unbounded)                                       |
| `--restrict-egress`                            | `FLATE_RESTRICT_EGRESS`               | Block private-address fetches and local Git transports                                |

## Diff-only flags

| Flag                               | Env                 | Meaning                                                                                                                                                                 |
| ---------------------------------- | ------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `--strip-attr KEY` (repeatable)    | `FLATE_STRIP_ATTR`  | Ignore a metadata label/annotation key or prefix. Default: `helm.sh/chart`, `checksum/`, `app.kubernetes.io/version`, `chart`. Setting it **replaces** the default list |
| `--strip-field a.b.c` (repeatable) | `FLATE_STRIP_FIELD` | Ignore a dotted field path                                                                                                                                              |

## Global flags and environment variables

| Flag                                   | Env                 | Meaning                                                                       |
| -------------------------------------- | ------------------- | ----------------------------------------------------------------------------- |
| `--log-level debug\|info\|warn\|error` | `FLATE_LOG_LEVEL`   | Default `error`; use `debug` to see source fetching and dependency resolution |
| `--no-progress`                        | `FLATE_NO_PROGRESS` | Hide the live progress display on stderr                                      |
| `-v, --version`                        | —                   | Print version                                                                 |

Every flag can be set through its `FLATE_*` variable, which is useful in CI and `mise` tasks. Explicit
flags override environment values. Watch for variables you didn't set yourself: a tool-managed
`FLATE_PATH` (mise `[env]`, direnv, a shell profile) pointing at an absolute path makes every
command without `-p` read that tree, whatever your current directory is. The same goes for an
inherited `FLATE_BASE` (the GitHub Action sets one), which limits `build`/`get`/`test` to objects
affected since that revision. Pass `--base=` to clear it.
