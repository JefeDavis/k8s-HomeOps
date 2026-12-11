# k8s-HomeOps PR review conventions

## Repository policy

The repository's trusted `AGENTS.md` is the authoritative source of project
conventions and is loaded separately by CI as the standards file. Follow its
namespace, image-pinning, upstream-evidence, and task-guidance rules. Do not flag
explicitly intentional patterns as concerns or "for awareness" notes.

### Compact Renovate digest-only reviews

For Renovate digest-only container image updates where the repository and tag are unchanged and the diff only changes `@sha256:` values, keep `review_markdown` compact.

Prefer:

- short recommendation
- changed files summary
- non-blocking caveats, if any

Do not include separate Standards Compliance, Linked Issue Fit, Evidence Provider Findings, Tool Harness Findings, or Unknowns sections unless they contain an actual warning or blocker.

Do not include internal planner/tool-harness diagnostics such as missing `requests[]` unless they affect the recommendation.

Missing OCI revision/source labels are a non-blocking caveat for same-tag digest refreshes when repository, tag, and created timestamp evidence are consistent.

### Tool call discipline

- Supply every required argument for each tool call, using the current PR context where applicable.
- After a tool error, correct the arguments before trying again; do not repeat an identical call.
- Reuse successful tool results and stop calling tools once they provide enough evidence for the review.

### Review procedure

Follow `.agents/skills/pr-review/SKILL.md` for the review procedure. Konflate rendered-diff tools are covered in its `references/rendering.md`.
