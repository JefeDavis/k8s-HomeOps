# Finding the upstream and what breaks

Helm chart and image reviews need real upstream evidence (`AGENTS.md`), not only Renovate's body.
Registry reads use `crane` as `.agents/instructions/registry.instructions.md` describes. Raw files at
a tag: `gh api -H "Accept: application/vnd.github.raw+json" repos/<owner>/<repo>/contents/<path>?ref=<tag>`.

## Locating the source

**OCI chart.** The HelmRelease's `spec.chartRef` names an `OCIRepository` in the app's
`ocirepo.yaml`: `spec.url` is the registry path, `spec.ref.tag` the version. `crane config
<url>:<tag>` prints `Chart.yaml` (`version`, `appVersion`, `sources`) without a fetch.

- `oci://<registry>/<owner>/...` → that owner's chart repo; `sources`/`home` confirm it.
- `oci://ghcr.io/bjw-s-labs/helm/app-template` (most apps) → `bjw-s-labs/helm-charts`, tags
  `app-template-<version>`. One bump affects every app-template HelmRelease: check the chart's
  breaking changes against the shared value shapes (`controllers`, `persistence`, `route`, `service`).
- `oci://ghcr.io/home-operations/charts-mirror/<chart>` → a mirror; `apps/<chart>/metadata.yaml` in
  `home-operations/charts-mirror` names the real Helm repo, whose project holds the changelog.
- `oci://ghcr.io/home-operations/charts/<chart>` → `home-operations/charts`.
- A repo that publishes many charts prefixes tags with the chart name (`<chart>-1.2.3`). If a release
  is "missing", list releases and search for the chart name.
- Chart version ≠ app version. Read the chart changelog, and the application's too when `appVersion`
  moved.

**Container image.** `<registry>/<owner>/<repo>` usually maps to `<owner>/<repo>` on GitHub;
otherwise the `org.opencontainers.image.source` label names it. Read the pinned digest's config: its
version and revision labels show what it was built from. On `ghcr.io/home-operations/*` the
revision is a `home-operations/containers` commit, not the app's.

**Other datasources.** GitHub Actions: the action's releases, then the inputs/outputs used in
`.forgejo/workflows/`. mise tools: `.mise/config.toml`, `*/mise.toml` tasks that call them. Terraform:
`infrastructure/`. Renovate presets: the preset diff against `.renovate/` rules. Don't assume a
generic deployment layout exists here.

**"See #123".** Read the issue or PR (`gh issue view` / `gh pr view -R <repo>`); take an issue to the
merged PR that closed it (`gh pr list -R <repo> --search "#123" --state merged`). The PR diff says
what changed and in what scope; the note and issue may not.

## Digest-only updates

No version moved. Say whether the tag was rebuilt (security rebuild, base image refresh, `latest`-
style pin) and from what: compare old and new digests' `created` and `revision`. For
home-operations images the `home-operations/containers` diff between revisions says why.

## What breaks

Flag in every release between old and new (breaking changes land mid-range):

- `BREAKING CHANGE`, `⚠`, `!:` markers; upgrade notes and migration guides
- removed or renamed Helm values, CRD fields, env vars, flags, metrics
- raised minimum Kubernetes, Flux, Talos, kernel or Postgres versions
- one-way schema or data migrations
- changed defaults: auth, storage class, ports, probes, securityContext, replicas
- deprecations that became errors; new required keys without defaults
- **label values** that changed while the key stayed, and resource names that gained or dropped a
  prefix: they break selectors while a search for the key still matches. "Chart name prefix removed"
  is ambiguous between the two; settle it from the PR or template, not the sentence.

Minor and patch updates break things too.

## Images that move without appearing in the diff

A chart or operator can change its default images, or stop setting one and leave it to another
operator's defaults. Name each such image with old → new version, read from the chart's
`values.yaml` (or operator source) at both tags, unless the HelmRelease values pin it. Third-party
charts here intentionally run their default images (see `AGENTS.md`/chart image strategy), so
Renovate never raises these: the review is the only place they show.
