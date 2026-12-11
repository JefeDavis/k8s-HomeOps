---
name: pr-review
description: |-
  Review a pull request or Renovate update in this Flux/Talos home-ops repository, or work out what a change under kubernetes/, talos/, .renovate/ or .forgejo/ affects before merging. Covers identifying the update, finding the upstream project, reading release notes for breaking changes, rendering the change with Konflate or flate, searching this repo for consumers of anything renamed or removed, checking changed manifests against the ADRs and Kyverno pod-security policies, and writing findings whose evidence a reader can check.

  Use it for: "review PR #123", "is this Renovate bump safe to merge", "what does this chart upgrade change", "does anything here depend on X", Talos/Kubernetes version bumps, and kritika review runs on renovate/* branches. Not for scaffolding apps (add-app), pod-security exceptions (kyverno), or Forgejo CLI mechanics (fjo).
---

# Reviewing pull requests in k8s-HomeOps

The question for every review: **what changes once this is deployed, and does anything in this
repository rely on the old behaviour?** Flux reconciles `main` via webhook, so a merge rolls out
within minutes and an automerged Renovate PR gets no other human look.

`AGENTS.md` is authoritative for conventions (omitted namespaces, image digests vs chart tags,
upstream-evidence rule, data-loss risks). A documented convention is never a finding. If the review
runs in CI, also follow `.agents/instructions/pr-review.instructions.md` for output format.

This skill describes how to review; it grants no tools. Use only what the environment provides, and
never report a command, render or upstream comparison that did not actually run.

## Workflow

1. **Identify the change.** From title, body, labels and diff: each package and datasource (OCI chart,
   container image, GitHub Action, mise tool, Talos/kubelet, Renovate preset, Terraform), old → new
   version or digest, update type (`type/major|minor|patch|digest` label), and every changed file.
   Renovate groups move several packages at once; each one is reviewed. The PR lives on Forgejo
   (`git.davishaus.dev`): read it with `fjo`, not `gh`. Upstream projects are mostly on GitHub: `gh`
   works there.

2. **Classify and size it.** A same-tag digest refresh with consistent image metadata is a compact
   review: say what was rebuilt and stop. Majors, `0.x` minors, multi-version jumps, operators, CRDs,
   storage, networking (Cilium, Istio, agentgateway), Rook-Ceph, CloudNativePG, Flux and Talos get the
   full treatment. → `references/renovate.md` for this repo's automerge, group and label rules.

3. **Read upstream.** Start from Renovate's Release Notes block; go upstream when it is missing,
   truncated or ambiguous, and always for majors and jumps (read every intermediate release).
   → `references/upstream.md` for locating chart/image sources, what counts as breaking, images a
   chart moves without appearing in the diff, and digest-only rebuilds. For registry reads with
   `crane`, see `.agents/instructions/registry.instructions.md`.

4. **Render.** For anything under `kubernetes/`, the rendered diff, not the git diff, shows the impact.
   → `references/rendering.md` (Konflate tools first, `flate` locally, and what a render proves).

5. **Search for exposure.** For anything removed, renamed or re-defaulted, search what _consumes_ it,
   not whether the repo sets it. → `references/exposure.md`.

6. **Check conventions and pod security.** When the PR adds or changes app manifests, map each
   change to the ADR or skill that governs it, and run the offline Kyverno check on any app whose
   pod spec or PolicyException changed. Policies run in Audit mode in the cluster, so this review is
   where a violation gets caught. → `references/conventions.md`.

7. **Talos / Kubernetes bumps** have their own checks. → `references/talos.md`.

8. **Write it up.** → `references/evidence.md` for finding format, what a check proves, and the
   kritika confidence scorer.

## Hard rules

- A breaking change that touches nothing here is a one-line note with the search that came up empty,
  not a blocker.
- Confirm a replacement name or value from the upstream diff or the chart template at the new tag
  before prescribing it. Unconfirmed → a post-merge check, not an edit.
- Missing evidence is **unverified**, never "unchanged" or "safe". A PR Konflate did not render has
  no render evidence.
- Escalate: unsupported Talos/Kubernetes pairing, CRD/schema incompatibility, PVC or CNPG
  bootstrap/recovery/object-store changes, new security relaxations, unexpected `suspend`/`prune`,
  and selector or resource renames with live consumers.
- A pod-security failure the PR introduces is a finding even though the cluster only audits it.
  A Kyverno check that could not run is reported as unverified, not skipped.
