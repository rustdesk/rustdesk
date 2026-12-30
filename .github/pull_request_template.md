<!--
Read these before opening a PR. They apply whether the code is AI-generated or written by hand:
- Feature PRs need maintainer approval first: https://github.com/rustdesk/rustdesk/discussions/17223
- End-to-end testing on real devices or GitHub-hosted runners is mandatory: https://github.com/rustdesk/rustdesk/discussions/17225

PRs that skip these requirements, leave the sections below empty, or have an
unjustifiably large regression surface may be closed without review.
Translation-only, docs-only, and CI-only PRs may skip the test, AI cross-review, and regression sections.
-->

## Type

- [ ] Bug fix
- [ ] Feature / enhancement
- [ ] Translation / documentation / CI

## Linked issue or approval

<!--
Bug fix: link the issue (Fixes #...).
Feature: link the discussion where a maintainer approved it. Feature PRs without
prior approval may be closed without review. Approval of the idea does not
guarantee that the implementation will be accepted.
-->

Fixes #

Feature approval ([required for features](https://github.com/rustdesk/rustdesk/discussions/17223)):

## What and why

<!-- The problem, the root cause (for bug fixes), and how this change addresses it. Keep it short. -->

## End-to-end test on real devices or GitHub-hosted runners

<!--
Compiling, unit tests, CI, code reading, and AI analysis are not substitutes for this.
If you could not reproduce the issue or lack the environment, say so below.
Do not claim a fix based on reasoning alone.
Real devices and GitHub-hosted runners both count. If you lack a device for a platform
this PR touches, we suggest a runner (windows-2022, windows-11-arm, macos-latest,
ubuntu-24.04, or an Android emulator on ubuntu-24.04). More in AGENTS.md:
https://github.com/rustdesk/rustdesk/blob/master/AGENTS.md#end-to-end-tests-on-a-platform-you-do-not-have
- Enable Actions in your fork, start your workflow with a push to a throwaway branch
  there, and delete the branch afterwards.
- Test this PR's CI artifact, or a build made in the workflow.
- A direct connection between two peers on the same runner needs no server: before
  the first start of the controlled peer, write `password` in its RustDesk.toml and
  `direct-server = 'Y'`, `custom-rendezvous-server = '127.0.0.1'` in its RustDesk2.toml,
  start it, then connect to 127.0.0.1:21118 with `--connect ... --password <pw>`. An
  Android emulator connects to a peer on its runner at 10.0.2.2:21118.
- If this PR changes what one peer sends to another (protocol fields, clipboard data,
  option values), also connect an official older release to this build, in each direction
  the change affects, and say which release you used.
- Script any step that waits for a person, such as UAC, and say so here.
- Runner logs, artifacts and screenshots are public: use throwaway accounts and
  passwords, show or print no IDs or tokens, and encrypt anything sensitive you take out.
- For each runner test, give the commit, the runner image and a link to the run, and
  attach screenshots of the result. You can put them in a secret gist: `gh gist create`
  a text file without `--public` (it takes no binary files), clone the gist, push the
  PNGs with git, and embed them by their
  gist.githubusercontent.com/<user>/<id>/raw/<sha>/<file> URL.
-->

**Environment** (each device or runner: OS and version, controlling or controlled side; direct or relay; public or self-hosted server):

-

**Reproduced on master** (bug fixes: how you triggered the original issue):

**Steps and actual results with this PR:**

1.

**Not tested / could not reproduce:**

## Screenshots / video

<!--
Required if this PR adds, changes, or affects any UI, including side effects on
existing UI. Upload a video or screenshots from the devices or runners above that prove
the change; for changes to existing UI, show before and after.
Write "No UI impact" if there is none.
-->

## AI cross-review

<!--
Have this diff reviewed by at least two of the latest flagship models from different
vendors (for example the newest GPT, Claude and Gemini releases), other than the one
that wrote it, at a high reasoning effort. The review bots on this repository
(Greptile, CodeRabbit, Copilot code review) run on every PR anyway and do not count.
Give each reviewer the same neutral prompt: the issue, the diff and the relevant
unchanged code, without your own conclusions.
Reviewers can be wrong or hallucinate, so do not apply findings blindly: judge
each one yourself. Fix the real issues; a finding you leave unfixed is fine if
you can explain why.
Under "Models used", name each model's exact version and reasoning effort. Below it,
paste each model's full review output in its own <details> block (a share link alone
is not enough) and, for each finding, what you decided and why.
-->

**Models used** (exact version and reasoning effort):

-
-

**Review output, and your decision on each finding:**

## Regression surface

<!--
List the existing files and runtime paths whose behavior changes, why each change
is unavoidable, and which existing functionality around them you re-tested.
Cover backward compatibility (older clients/servers) and other platforms. An older peer
that would lose data, fail without an error, or crash needs a version gate, not a line
under "Known limits".
New code that only runs when the new feature is used does not need to be listed.
-->

## Known limits

<!-- Optional: corner cases deliberately left unhandled. -->

## Checklist

- [ ] Features: a maintainer approved this in a discussion before I started, as required by [#17223](https://github.com/rustdesk/rustdesk/discussions/17223). Unapproved feature PRs may be closed without review.
- [ ] I tested this end to end on every platform it touches, on real devices or GitHub-hosted runners, as required by [#17225](https://github.com/rustdesk/rustdesk/discussions/17225), and the results above come from those runs.
- [ ] Bug fixes: I reproduced the original issue on master and confirmed this PR fixes it.
- [ ] UI added, changed, or affected: I uploaded a video or screenshots above that prove the change.
- [ ] I re-tested the existing functionality listed under "Regression surface".
- [ ] If this changes what one peer sends to another: I tested it against an official older release, and gated it on the peer version wherever an older peer would lose data or fail silently.
- [ ] The diff contains only what this change needs: no unrelated refactoring, formatting, renames, or drive-by fixes.
- [ ] I had this diff cross-reviewed by at least two of the latest models from different vendors, none of them the model that wrote it or a review bot, and pasted each model's full review output above. I judged each finding myself instead of applying it blindly: I fixed the real issues and can explain why I left the others.
