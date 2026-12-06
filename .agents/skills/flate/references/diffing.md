# Diffing with flate

`flate diff` renders two versions of the tree and compares the **rendered objects**, not the source
files. One values edit therefore shows up twice: once on the HelmRelease's `spec.values` and once on
each workload object it changes. That is the point: it shows what the cluster will actually see.

## Picking the baseline

| You want to compare                              | Command                                                                                                                                                |
| ------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Working tree (incl. uncommitted edits) vs `main` | `flate diff -p kubernetes --base main`                                                                                                                 |
| Working tree vs last commit                      | `flate diff -p kubernetes --base HEAD`                                                                                                                 |
| A branch you're not on                           | Check it out in a worktree (`git worktree add /tmp/wt <branch>`), run `flate diff -p kubernetes --base main` there, then `git worktree remove /tmp/wt` |
| Two directories                                  | `flate diff -p new/kubernetes -P old/kubernetes`                                                                                                       |

`--base` and `-P` are mutually exclusive. With neither flag, flate picks a Git revision on its own.
Say which one you used when you report results.

Prefer a scratch worktree over stashing or editing the user's checkout when you need to try a change
just to see its diff. It leaves their working tree untouched.

## Scoping

Scope with `-n <namespace>`. **Don't rely on `flate diff hr <name>` or `flate diff ks <name>`.**
They can return empty output for a HelmRelease change that plain `flate diff` reports. If you need
one app, run `flate diff -n <ns>` and read or filter the entries for that app.

## Output formats

- `human` (default): field path, the object it belongs to, and old/new values. Best for reading
  in the terminal or relaying to the user.
  ```
  spec.template.spec.containers.ollama.image  (apps/v1/Deployment/ai/ollama)
    ± value change
      - docker.io/ollama/ollama:0.40.21@sha256:…
      + docker.io/ollama/ollama:0.41.0
  ```
- `brief`: one line, e.g. `two changes detected between from, 525 documents and to, 525 documents`.
  Use it as a cheap "did anything change?" check before asking for detail.
- `diff`: unified diff of the rendered YAML.
- `github` / `gitlab` / `gitea`: markdown for a PR or MR comment (Forgejo uses the `gitea` flavour).
- `html`: a standalone page.
- `json`: machine-readable, for scripting.

`diff` exits 0 whether or not there are changes. Use the output, not the exit code, to tell.

## Images only

`flate diff images -p kubernetes --base main` lists container images that are new in the rendered
output. Use it to check a Renovate image bump or to confirm a digest pin. `flate get images` lists
every image currently rendered.

## Cutting noise

By default flate ignores `helm.sh/chart`, `checksum/…`, `app.kubernetes.io/version` and `chart`
metadata, because chart bumps churn them on every object. To silence more:

```bash
flate diff --base main --strip-field spec.template.metadata.annotations.kubectl\.kubernetes\.io/restartedAt
flate diff --base main --strip-attr helm.sh/chart --strip-attr checksum/ --strip-attr my.org/build-id
```

Passing any `--strip-attr` replaces the default list, so repeat the defaults you still want.

## Reviewing a change for someone

1. `flate test -p kubernetes` first. A diff of a tree that doesn't render is misleading.
2. `flate diff -p kubernetes --base main -o brief` to size the change.
3. `flate diff -p kubernetes --base main` (scoped with `-n` if it's large), then summarize by object:
   what changed, whether it restarts pods (pod template changes do), and anything surprising, such as
   changes in namespaces the PR didn't touch or removed objects.
4. To post it, use `-o github` (or `-o gitea` on Forgejo) and paste or pipe it.
