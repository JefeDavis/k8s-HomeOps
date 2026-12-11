# Writing findings a reader can check

## Findings

- Anchor to the **changed line** in the diff; name the dependent file and line in the explanation,
  the concrete failure mode, and the rendered or upstream evidence.
- Put the evidence in the claim: "`auth.enabled: true` already set in
  `kubernetes/apps/x/y/app/helmrelease.yaml`" carries its proof; "auth checked" does not.
- Only infer what the evidence carries. A default that moves to a value this repo already sets
  explicitly changes nothing here; a prerequisite that comes with it (kernel, Kubernetes) is checked
  on its own.
- Check a version requirement against what this repo pins, read from where it pins it.
- What the repo cannot show is not a check: say what could not be verified and what to look at
  after merge (`Unknown / needs verification`).
- Never fabricate Konflate results, upstream comparisons, tool calls or post-merge checks.

## Verdict shape

Recommendation (merge / merge with follow-up / hold), what changes on deploy, blockers, caveats,
unverified items, post-merge checks. Drop empty sections. Digest-only refreshes stay compact
(`references/renovate.md`).

## In kritika

kritika (`kubernetes/apps/kritika-system/kritika`) reviews Forgejo PRs in a sandboxed runner. Its
confidence scorer sees only the description, the diff and the review text, with no tools: it never
sees the commands run or their output.

- Give every entry under the release notes' breaking changes and upgrade notes, and every step an
  upgrade guide names, a checked line of its own, including ones that touch nothing here: name the
  entry, then why it does not apply or what it changes. An uncovered entry lowers the score.
- List the sources read (release URLs, compare links, template paths at a tag).
- The checkout has no git history: only the head renders locally; use Konflate for the diff.
- Follow `.agents/instructions/pr-review.instructions.md` for output format and tool-call discipline.
