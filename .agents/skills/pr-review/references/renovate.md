# Renovate's rules in this repository

`.renovaterc.json5` extends the `home-operations/renovate-presets` (pinned tag), then the local
files in `.renovate/` in this order, so later `packageRules` win:

| File                   | Tells you                                                                 |
| ---------------------- | ------------------------------------------------------------------------- |
| `customManagers.json5` | Which annotated (`# renovate:`) or regex-matched values Renovate tracks   |
| `autoMerge.json5`      | Whether this PR merges itself                                             |
| `groups.json5`         | Which packages move together in one PR (`groupName`)                      |
| `packageRules.json5`   | Per-package exceptions (e.g. CNPG image catalog rows never cross a major) |
| `labels.json5`         | `type/major`, `type/minor`, `type/patch`, `type/digest` labels            |

## Automerge

Read `autoMerge.json5` for the current list. At the time of writing it automerges: digest updates of
`ghcr.io/home-operations/**` and `cgr.dev/**` images; kube-prometheus-stack minor/patch (weekly);
GitHub Actions minor/patch/digest; Grafana dashboards; Renovate preset minor/patch. For these the
review is the **last look before merge**: a blocker must say so plainly.

## Groups

A grouped PR (agentgateway, alloy, cnpg-extensions, flux-operator, kubernetes, kyverno, mecatl,
mise tools, postgresql, rook-ceph, spire, talos, …) changes several packages. Review each one; a
group that moves an operator and its CRDs or chart together must stay consistent at the new versions.

## Drift worth a note

The `type/*` label, the preset's `!` on a major in the title, and the actual version jump should
agree. A "patch" that crosses a `0.x` minor, or a digest PR that also moved the tag, is worth
flagging.

## Compact digest reviews

A digest-only update (same repository and tag, only `@sha256:` changed) gets a short review:
recommendation, what was rebuilt and from what, any real caveat. Skip empty sections. Missing OCI
revision/source labels are a non-blocking caveat when repository, tag and `created` are consistent.
