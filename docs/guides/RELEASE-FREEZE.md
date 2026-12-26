# Cut a release from a reviewed commit

Keep `main` open throughout preparation, verification and publication. A release
selects a version and a commit on a release branch. Work that misses that
commit can merge immediately and ship in a later version.

## Ordinary pull requests

Authors can mark work ready for review at any point in the release cycle.
Review the current head independently, including large refactors. Apply the
usual defect, change-request and required-check rules. Do not request a return
to Draft, a comment-only verdict or a delay in approval or merge to keep a PR
out of a release. If an approved PR merges before the cut, choose a reviewed
base that has the desired scope. If a milestone depends on a PR, delay the
cut until that work lands.

Only the operator can explicitly authorize `MASC_RELEASE_FREEZE` for an
incident. Record its cause, scope and lift condition. It controls automated
merge submissions by `approval-auto-merge` and `approval-merge-sweep`.
It does not control Draft or Ready, source review, RC verification or
publication. Release preparation does not use the switch or an exemption.

## Prepare the candidate on the release branch

1. Choose a reviewed commit on `main`. Record the previous published version,
   the selected commit and the scope in the release ledger. Review changes
   against the previous tag's tree. Squash backports can leave that tag
   outside the ancestry of `main`, so use the published version and a direct
   diff, such as `git diff vPREV HEAD`, instead of inferring the previous
   version from the nearest ancestor tag.
2. Create `release/vX.Y.Z` at that commit. Set the version on that branch
   with `scripts/bump-version.sh X.Y.Z`. Review the version in `dune-project`,
   `masc.opam`, the release notes and the folded fragments. Use the candidate
   commit's UTC date in the release heading. Open one PR from the release
   branch to `main` for review of the complete diff. It can stay in Draft.
   If you already reviewed the changes in PRs merged into the release branch,
   those PRs can supply the same evidence. Keep `main` open for ordinary work.
3. Record the exact candidate SHA and ref. Dispatch `release-candidate.yml`
   on the branch. A numbered ref such as `release/vX.Y.Z-rc2` also identifies
   a candidate of that version. Leave the selected ref at that SHA through
   publication. A change to `main` has no effect on this ref or its verification.
4. Compare the candidate's changes and notes with the ledger. Record its
   independent review, the RC run ID, attempt, outcome and artifact identities.
   Keep one release owner. Other contributors can prepare and review repairs
   without assembling a competing candidate.

## Replace a candidate deliberately

Collect the failures of the candidate run. Identify the failing scenario,
installation or publication step and the exact SHA. Admit only reviewed
release blockers. Cherry-pick a needed repair from `main` or fix it on the
release branch. Keep unrelated commits on `main`. Never change an assertion,
skip a suite or raise a timeout just to turn a failure green.

Resolve a conflict on the PR head, then review and check the resulting commit
before merging. Do not add a conflict resolution directly to the release
branch at merge time. If the PR changes its target branch, review the complete
diff against that target. Publication needs an independent approval submitted
after the last change of target, even if the head SHA stayed the same.
This includes GitHub retargeting a stack layer after its base branch was
deleted. A failed retarget or new commits on the same branch leave the
target unchanged.

Record the old and new SHAs, the reason for the replacement, the changes
and the old run outcome. Repeat full verification and independent review on
the new candidate. Retry the same commit for an evidenced infrastructure
failure. Keep the ledger as the single record of the candidate and its runs.

## Verify behavior as well as compilation

[Release verification scope](RELEASE-VERIFICATION.md) separates mandatory core
flows, changed-surface checks and supporting-tool/extended validation. This is
the target classification, not permission to skip the current candidate's gates.

Compilation checks interface/type correctness. Behavior checks exercise the
shipped feature surfaces, including multi-turn continuity, memory injection,
runtime adapters and user-visible interactions. Keeper-selection and workspace
connection changes require their own concrete affected-surface checks. Keep meaningful
feature tests and installation smoke; source wording, arbitrary snapshots and
checker self-tests are not product behavior proof. Review test cleanup as a
separate change rather than deleting useful coverage during an RC failure.

The current `release-candidate.yml` workflow runs full compile/type checks,
installation checks on the supported platforms, and the explicit essential behavior
selection declared in `config/release-behavior.json` (`release-behavior.yml`).
Full root `@runtest` (`test.yml`) remains a separate manual regression lane.
The candidate ledger records its latest run id, or `미실행` if it did not run
on that candidate. Scoped checks help diagnose repairs but do not replace a complete
successful same-SHA RC. Failed-job reruns for unchanged source may reuse
successful same-run assets under the existing workflow.

## Publish the verified candidate

Require independent review of the final candidate and successful exact-SHA
verification of every declared candidate stage: full type/compile checks,
installation checks on the supported platforms, and the versioned essential behavior profile in
`config/release-behavior.json` (whose exact profile list and SHA-256 hash are
recorded in the candidate receipt). A source approval, partial pass, cancelled
run or old candidate is not complete verification. Production-ready
additionally requires quantitative Keeper fleet, continuity, performance SLO,
and Agent Core boundary verification gates. Release tags and published assets identify that verified commit;
publish its existing RC assets with `rc_run_id`, without a fresh rebuild.

Moving `main` does not require recutting the release. A replacement candidate
requires full RC verification at its own SHA before publication.
Published versions/tags/assets are not replaced to repair a release: issue a
patch version. A failed unpublished candidate keeps the same version available.
Public artifact publication and production deployment have separate evidence.

## Match the tag and backport the release

After operator approval, tag the verified SHA. For a branch RC,
`scripts/ci/prepare-release-publication.py` matches the version, the current
release branch tip, the RC head and the tag target. The receipt must identify
the same ref and attempt. Each commit outside `main` needs a covering PR for
that version with an independent approval at its head and no outstanding
change request. One reviewed PR can cover multiple commits.

The publisher reads the checks required on `main` and verifies the existing
PR jobs at that reviewed head. A skipped type or proof check needs a complete
file list showing no relevant inputs changed. An optional job can be pending.
Staging and the last check before publication both read this evidence, the
tag, the branch and the latest RC. A direct tag RC still requires its commit
in `main` because it has no verified release branch.

After publication, open a backport PR from the latest `main`. Bring back
the version bump, release notes, removal of the folded fragments and any
release-only fixes. Check which repairs already landed on `main` before
applying them. Preserve new fragments and other work added after the cut.
Review the resulting diff and run `scripts/check-version-truth.sh`. Record
the backport PR and its integration separately from the published tag.
Link any Draft used for candidate review to the backport and close it once
the backport lands so the same changes cannot land twice.

See [release evidence](../RELEASE-EVIDENCE.md) for the commands and the
[GitHub comparison guide](https://docs.github.com/en/pull-requests/collaborating-with-pull-requests/proposing-changes-to-your-work-with-pull-requests/about-comparing-branches-in-pull-requests)
for comparing the two published trees.
