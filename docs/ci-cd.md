# Checks and releases

Steno's tests run in two places. The maintainer's Mac runs them before a merge, so nobody waits for one of GitHub's. GitHub's Macs run them again on main, and a release needs their result.

| When | Where | What |
| --- | --- | --- |
| Pull request | GitHub, Linux | Workflow rules and the tests of the CI scripts, a security scan of the workflows, a security scan of the C and C++ code that Steno ships, and a check of new dependencies |
| Pull request | The maintainer's Mac | What the change needs: see [What a change needs](#what-a-change-needs). The result is posted as `mac-tests` |
| Main | GitHub, Linux and five Macs | Everything above, plus the package and app tests on macOS 15 and 26, the speech engine tests and a preview disk image, and the Swift and C++ scans with a full build |
| Every Monday | GitHub | The same as main |
| Release | GitHub | No tests run again. Every job first requires GitHub's own complete runs on main for that exact commit |

`CI Gate`, `Security Gate` and `mac-tests` must pass before a merge. A repository setting enforces that; see [GitHub setup](maintainers/github-setup.md). The first two need every job that belongs to the event: a job that failed, was cancelled or was skipped by mistake blocks them.

## For contributors

1. Run `scripts/check.sh` and open a pull request. The [contribution guide](../CONTRIBUTING.md) has the details.
2. GitHub may wait for a maintainer to allow the checks to run. That allows the run, not the merge.
3. If a check fails, open it under **Checks** and start with the first step that failed. Fix it and push again. A new push cancels the older run of the same pull request.
4. A maintainer reads the change, runs the Mac tests on GitHub and posts `mac-tests`. You can't post it yourself, and a pull request waits for it.

Preview disk images come from main and from runs that a maintainer starts by hand. They are not signed by a developer or checked by Apple, and they are not releases.

## Check a change

```bash
scripts/check.sh
```

It decides from the changes since main what to run. `--scope documents`, `app` or `engine` chooses instead, and `--clean` starts from an empty build. The app is built under a test identifier, so an installed Steno, its settings and its History are left alone.

### What a change needs

| Scope | Changes | Checks |
| --- | --- | --- |
| `documents` | Documents and pictures, issue templates, and scripts that the quick checks test in full | Links, workflow rules, tests of the CI scripts |
| `app` | The app, its tests, and package code outside the speech engine | Those, plus a build with [GitHub's older Xcode](#the-older-xcode), the package tests, the speech helper's decision rules, and the app tests |
| `engine` | The speech engine, cleanup, ranking, benchmarks, entitlements, project settings, build scripts and workflows | Those, plus the speech engine tests with and without the graphics processor, the public benchmark, and the recorded speech check |

[`scripts/ci/change-scope.py`](../scripts/ci/change-scope.py) holds the rules. The largest scope wins, and a path without a rule means `engine`.

The engine tests need the pinned engine and about 489 MB of models:

```bash
bash scripts/ci/prepare-runtime.sh --root "$PWD/build/runtime-sources"
export STENO_WHISPER_ROOT="$PWD/build/runtime-sources"
```

The recorded speech check needs recordings that are not in the repository. Without them `check.sh` says so, and the result does not count for a merge.

#### The older Xcode

GitHub and the releases build with Xcode 26.3. A newer one accepts some code that it refuses, and main would then fail after the merge. `older-xcode.py` compiles the package, the app and their tests with the tools from Apple's "Command Line Tools for Xcode 26.3", which can be installed beside a newer Xcode. Those for Xcode 26.2 also count: they have the same SDK, and Swift 6.2.3 instead of 6.2.4. If a macOS update replaces them, `check.sh` says so and the result does not count for a merge until you install them again from [Apple's downloads](https://developer.apple.com/download/all/).

### Test, post and merge

For the maintainer's own changes, from a clean commit that contains the newest main:

```bash
scripts/land.py test        # in a clean copy of the commit, from empty builds
git push                    # then open the pull request
scripts/land.py post 123    # posts mac-tests for that exact commit
scripts/land.py merge 123   # once GitHub's two gates have passed
```

A new commit, or a newer main, needs a new test. If the change touches a file that a [reviewed security finding](maintainers/reviewed-codeql-findings.md) depends on, `post` shows the reasons and stops. Read them against the change, then post again with `--findings-still-hold` and why they hold. That sentence goes into the merge commit.

Merge with `land.py`, not with GitHub's button. GitHub enforces only that the three checks passed and that the branch contains the newest main. `land.py merge` also requires the saved test result, the answer about security findings, and a main without an unexplained failure. `mac-tests` is the maintainer's own statement, and GitHub can't check it. That is why a release never relies on it.

GitHub also asks for one approving review, and nobody can approve their own pull request. The repository's owner is the only exception to that rule, and `land.py` uses it only for the owner's own changes. Someone else's change still needs the review. The three checks have no exception.

Never run someone else's change on your own Mac. Read all of it, then let GitHub run it:

```bash
scripts/land.py hosted 123              # asks you to confirm that you read it
scripts/land.py post 123 --from-github  # once both runs have passed
```

`hosted` puts the commit on a branch called `hosted/…` and starts both workflows there. Delete the branch afterwards.

It refuses a change to the speech engine, because GitHub does not have the recordings. It also refuses a change to a workflow or a script, because such a change would choose its own checks. That includes Dependabot's updates of GitHub's build tools. Make those changes again on your own branch and test them there.

### After a merge

```bash
scripts/land.py status      # what GitHub's Macs say about main
scripts/land.py restart     # ask again for Macs that never came or were lost
```

- **GitHub had no Mac.** The job never started. It is not a failure and not a pass. Nothing waits for it except a release. Ask again when it suits you: `restart` repeats only the jobs without a result, or starts a new run when the last one is a day old. It starts nothing while a run is active, after one passed, or after a real failure.
- **A job was cut off.** GitHub lost the Mac, or a person stopped the run. That counts the same as no Mac. A job that ran into its time limit, or in which a step had already failed, counts as failed. So does a download that failed.
- **A job failed.** `land.py` then refuses to test, post or merge anything until somebody finds the cause, fixes it and adds it to [`.github/ci-failures.json`](../.github/ci-failures.json) in the same change. A second attempt that passes does not close it. Don't raise a time limit to make a test pass.

GitHub also emails about a failed run on main if [notifications](maintainers/github-setup.md#3-actions-and-security-settings) are on.

## What the checks prove

- **Rules for the code.** `check-code-rules.py` looks for patterns that broke Steno before. See [Rules from past bugs](#rules-from-past-bugs).
- **The build.** A compiler warning is an error in the package, the app and their tests. The one exception is a call that macOS has deprecated, because that depends on the Xcode version.
- **Package and app tests.** `package-tests.py` and `hosted-tests.py` compare what ran with the tests that the sources declare. A test that was lost, repeated, skipped without a listed reason or left without a result fails the check. A test may show a fault that Steno still has only if `hosted-tests.py` lists it, and it fails once the fault is fixed. The app tests run in four processes at once, because they mostly wait for real animations. On main they run twice, because a test that checks too early may fail only sometimes. Both runs must pass. GitHub's Macs can leave the short Reduce Motion fade out of every picture, so there the test only reports a fade that it never saw. The test before a merge must see it. A run in which nothing finishes for ten minutes is stopped, and the test that was still running is named.
- **Speech engine tests.** The patched engine is built and tested with the real helper: damaged and unusual requests, cancellation, a long dictation, silence, prompt checks and streaming. GitHub's Macs have no usable graphics processor, so only the local check covers the one that people's Macs use. The [change record](maintainers/ci-changes.md) explains the time limits, the three threads and the network check.
- **Recorded speech.** Cleanup must not make any recorded sample worse than the recognizer left it. The [release evaluation](release/release-eval.md) describes what this can't show.
- **Security scans.** They cover the workflows, the Swift code, and the C and C++ code. A finding of severity 7 or higher fails the check, even if it is old or was dismissed on GitHub. [Reviewed findings](maintainers/reviewed-codeql-findings.md) are the only exceptions.
- **Two C++ scans.** Pull requests use one that needs no Mac and no build. It reads the files listed in `cpp-scan-files.txt` from the patched engine and the helper. The scan on main follows a real build. It fails if it read a shipped file that the list leaves out.
- **The Swift scan** needs a Mac and more than 20 minutes, so it runs only on main. A Swift finding can therefore appear just after a merge. It stops the next merge and any release.

- **The older Xcode.** `older-xcode.py` finds code that the compiler of GitHub and the releases refuses. It compiles the Debug code and runs nothing. Code that is only in a Release build, and a difference that shows only when Steno runs, still appear first on main.

Microphones, inserting text in other apps, permissions, media apps and the oldest supported macOS need a person. They are on the [release checklist](release/1.2-checklist.md).

## Rules from past bugs

[`code-rules.toml`](../scripts/ci/code-rules.toml) holds patterns that once caused a real problem, each with the reason and what to write instead. The quick checks run them on every Swift file in a few seconds.

- **A rule refuses your line.** The message says why and names the replacement. Use that.
- **The old code still has some.** Each file has an exact count of what is allowed. New code can't add one. When you remove one, the check asks for a lower count, and `scripts/ci/check-code-rules.py --lower` writes it.
- **The rule is wrong for your line.** Raise the count for that file and say why in the pull request. If that keeps happening, narrow the rule, make it a note or delete it.
- **A note.** Some patterns caused bugs but are often right, such as `try?` or a task that nobody waits for. The check shows them for lines that main does not have, and refuses nothing. Read them before you ask for a merge.
- **You fixed a bug.** Look for the simplest check that would have refused it: first a type that makes the mistake impossible, then a rule here, then a test. A blocking rule must be right nearly every time; missing some cases is fine. A rule brings an example that it must refuse and one that it must accept, and the checker tries both every time.

[`past-bugs.json`](../scripts/ci/past-bugs.json) lists Steno's past bugs, each with what went wrong and the check that covers it: a test, a rule or a script. `check-past-bugs.py` fails when one of those checks is renamed or removed, so a guard can't go missing by accident. Name the replacement there. Being on the list means that a check exists, not that it would catch every form of the bug.

The list is there because a test's name rarely says which bug it stops. Without it, somebody tidying up could delete the only thing that keeps an old bug from coming back. It is in the repository because the check reads it on every change, here and on GitHub. Each entry is one sentence about what went wrong. Leave out names, reports, recordings and anything a person dictated.

`test_build_rules.py` does the same for scripts and workflows: every build names its configuration and kind of Mac, every script can be started, and every test that a script asks for by name exists.

## Security design

- Pull requests run on GitHub's own machines with a read-only token and no secrets. No personal Mac is connected to GitHub as a runner. There is no `pull_request_target` or `workflow_run`.
- [`check-policy.py`](../scripts/ci/check-policy.py) lists every job that may write, use a secret or use a protected environment, with exactly what it may use. Every other job must be read-only. Actions are pinned to a full commit.
- Only machines that are free for a public repository are allowed, and each Mac job first asks GitHub whether the repository is public. That is a safeguard, not a guarantee. A job that already waits when the repository becomes private can still cost money, and so can the Linux jobs. Before you make it private, cancel what is running and disable the workflows.
- Tools, the engine source and the models are pinned, and their checksums are checked before use.
- Dependabot suggests updates and never merges them. The engine, the models and `tools.sh` are updated by hand.

No check proves that there are no vulnerabilities.

## Release operation

Start from the checklist of the last release, now [1.2](release/1.2-checklist.md). A published release and its tag can't be changed, so everything is checked on the draft.

1. **Merge the release change.** From here until the release is out, merge nothing else: a release must be the newest commit on main. Check the facts that people type by hand:

   ```bash
   python3 scripts/ci/release-guard.py plan X.Y.Z
   ```

2. **Wait for GitHub's Macs.** `python3 scripts/ci/main_runs.py release --sha COMMIT` says what is missing. It needs both workflows complete and passed on that commit within the last seven days, and no unexplained failure.
3. **Rehearse.** Run **Actions → Release rehearsal** in `full` mode. It signs, notarizes and checks a build with the real credentials, and can't publish anything.
4. **Finish the checklist for that commit**, then create the tag `vX.Y.Z` on it.
5. **Run Actions → Release** with the version and the full commit. Approve `release` to sign and notarize, and `release-draft` to create the draft.
6. **Try the draft's disk image** and write its release notes. Then approve `release-publish`. This job publishes only the disk image from that draft, and only with real notes.

If you stop after the draft, the run prints its ID and checksum. The checksum covers the disk image and the two files beside it. Start **Release** again later with that text in the draft field. It checks everything again and publishes the same files, without a new build.

Every job repeats the checks of the tag, main and GitHub's runs after you approve it, because an approval can wait for days. If a job on the release commit failed and you know why, enter its number under the accepted failures. Only failures of that same commit can be accepted, and both workflows must have passed again in full after it. The run keeps the number.

### If a release stops

- **Main moved, or a run is missing or too old.** Nothing was signed or changed. Fix that and start again.
- **Notarization stopped or timed out.** Look at the `notary-recovery` file of the run and ask Apple about that submission with `notarytool info`. If it holds no ID, the outcome is unknown. Don't assume that Apple received nothing.
- **Creating or publishing the draft stopped.** Look at the release by its ID before you run anything again. The step may have worked.
- **A bad release is public.** Don't replace its files or move its tag. Release a new version.

### Verify a download

```bash
gh attestation verify Steno-X.Y.Z.dmg --repo Ankit-Cherian/steno \
  --signer-workflow Ankit-Cherian/steno/.github/workflows/release.yml
```

Steno 1.0.0 was signed by a [separate recovery workflow](release/signing-recovery.md), which has since been removed. Its files still verify against the commit in the [1.0 checklist](release/1.0-checklist.md):

```bash
for artifact in Steno-1.0.0.dmg release-manifest.json; do
  gh attestation verify "$artifact" --repo Ankit-Cherian/steno \
    --signer-workflow Ankit-Cherian/steno/.github/workflows/recover-release.yml \
    --signer-digest bf95cec49731c347de14bea4a5eb987569cd5b5a \
    --source-ref refs/heads/main --source-digest bf95cec49731c347de14bea4a5eb987569cd5b5a
done
```

The commit in that command is the workflow's. The manifest names the app's own commit, `d25fcdf9d625eea6ee31bd0b03c5994302e8065e`.

## Upkeep

- Dependabot opens its pull requests once a month. Make each update again on your own branch, test it with `scripts/land.py test`, then close Dependabot's.
- When GitHub removes the pinned Xcode, the jobs fail and say so. Choose the new version on purpose, in every workflow and in `older-xcode.py`, which a test compares.
- If one of the four app-test processes takes much longer than the others, update `hosted-test-timings.json`. It only balances them. A new test needs no entry.
- The [change record](maintainers/ci-changes.md) says why the checks are the way they are.
