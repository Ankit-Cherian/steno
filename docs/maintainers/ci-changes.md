# CI activation corrections

This record explains the corrections made while activating the 1.0 pipeline in [PR #16](https://github.com/Ankit-Cherian/steno/pull/16) and the follow-up repairs integrated in [PR #20](https://github.com/Ankit-Cherian/steno/pull/20). Recorded on September 15, 2026 UTC. Earlier failure and local-test records below describe their named revisions; the completed hosted results are recorded first.

For current commands and gate behavior, use the [CI/CD operating guide](../ci-cd.md). For repository settings and release approvals, use [GitHub activation](github-setup.md).

## Checks added and narrowed for 1.2

Recorded December 25, 2026. The [CI guide](../ci-cd.md#what-a-pull-request-runs) has the current rules; this lists what changed and why.

- **Jobs that never got a Mac.** GitHub sometimes drops a job because no Mac was free. Such a job gets one second try, and the gates say what happened. A job that ran and failed is not tried again.
- **App tests** run in four processes. The job fails if a declared test is lost, repeated, without a clear result, or skipped without being on the list in `scripts/ci/hosted-tests.py`.
- **The package tests and the app compile at the same time.**
- **Compiled scans** check that they read every app, package and native source file. A faster way of tracing the C++ build lost a reviewed finding, so the whole build is read again.
- **A changed CI script** runs only the jobs it can affect. Pull requests scan Swift only when the scan itself changes; main, weekly and release runs always do.
- **A change to `reviewed-findings.json`,** or to a file it covers, runs the C++ scan before merging.
- **The runtime job** has a long-dictation check, for recordings over 30 seconds.
- **The packaged speech helper** must transcribe silence and public speech by itself before a release is signed. Before, the command-line fallback could answer for a broken helper.
- **Write access.** Every CI job that may write, use a protected environment or read a secret is listed in the policy check. All others must be read-only.
- **Runners.** Only GitHub's standard runners are allowed, and the jobs stop if the repository becomes private.

These changes have not run on GitHub yet; their first run is the 1.2 pull request.

## Run only the jobs a pull request needs

Changed for 1.2; see the section above. Recorded October 2, 2026. Before this change, every pull request that touched more than documentation ran every job and waited 22 to 29 minutes on hosted runners. The Swift scan took 19 to 25 minutes, the C/C++ scan about 20 and the runtime and distribution job about 17, against 6 to 9 for each package and hosted test job.

Pull requests against main now run the [jobs their changed paths need](../ci-cd.md#what-a-pull-request-runs). App and test changes run the two test jobs; code the runtime job executes adds that job; C/C++ helper sources add the C/C++ scan; CI definitions and any unrecognized path run everything. Expected waits, from the job times above: about 8 to 11 minutes for app and test changes, about 17 for runtime code, about 21 for helper sources and 22 to 29 for CI changes, plus queueing when main's own runs hold the macOS runners.

What did not change: main pushes, merge groups, manual dispatches, release calls and the weekly schedules run everything, and both gates now fail if those events report anything less. `validate / CI Gate` and `Security Gate` keep their names and fail for a required job that failed, was cancelled or was skipped, and for a job that ran when it should have been skipped. No permission, trigger, third-party action or cache was added.

Other parts of the same change:

- The Swift and C/C++ scans are two jobs with separate classifier outputs, so a pull request can require one without the other. The wiring tests reject a step condition or other value inside a gated job that reads classifier outputs, since a job whose work is skipped by a step condition still reports success.
- A new **Reviewed findings sources** job checks the reviewed C/C++ receipt's bound files on every event in seconds. A pull request that changes a bound file runs that check instead of the compiled scans; the scans confirm the record on main and in the release.
- CI runs weekly on Mondays at 09:31 UTC, an hour after the existing Security schedule.
- The Release workflow's `draft` and `publish` jobs now allow 30 minutes, and their signed-artifact downloads have a 10-minute step limit, so a stalled download fails before anything is written.
- A pull request whose base is not main, a symbolic link or submodule in the diff, or two names differing only by case or Unicode normalization run everything. Classification writes path names only to the escaped step summary.

The local checks were the workflow policy check, the workflow regression suite and actionlint.

Measured on hosted runners. The implementing pull request, [#33](https://github.com/Ankit-Cherian/steno/pull/33), changed the workflows and therefore ran everything: package and hosted tests 5.5 minutes on macOS 15 and 7 on macOS 26, runtime and distribution preview 13.5 minutes, C/C++ scan 16.5 minutes, Swift scan 22.5 minutes, the reviewed-findings sources check 5 seconds. The first run on main after the merge (`042795c`) passed: CI in 14 minutes, Security in 27.

## Match test inference threads to the hosted CPU budget

The [PR #29 measurement run](https://github.com/Ankit-Cherian/steno/actions/runs/36804958331/job/110187273962) reported three logical CPUs on `macos-15`. One public JFK recognition request through the real CPU helper was timed at each count:

| Requested threads | Recognition time |
| --- | --- |
| 2 | 6.811 seconds |
| 3 | 4.402 seconds |
| 4 | 35.663 seconds |

All three produced the same text digest, `5bd483773cd42fbc`, and identical token IDs. The maximum token probability differences from the four-thread result were 0.001201 at two threads and 0.002296 at three threads. Three threads was the fastest observed compatible count, taking 12.3% of the four-thread request time.

The runtime job now sets `STENO_TEST_WHISPER_THREADS=3` for the protocol matrix, prompt scorer, public benchmark and retained-engine tests, including the retained-engine check during preview packaging. The helper and command-line engine use the same configured count in comparisons. Existing defaults remain available when the variable is absent. The temporary timing step has been removed. Test assertions, expected values, inference deadlines and job limits are unchanged.

The first runtime job passed in 1 hour 9 minutes 44 seconds. Its combined protocol and prompt-scoring step took 54 minutes 46 seconds; the preview upload step completed 15 minutes 32 seconds after the workflow started. The complete first-run recognition values are available for comparison: prompted JFK reported 22 prompted words, 22 prompt-free words and country support of 5.2839. Prompt scoring reported JFK ordinary-word support of 3.62, spoken terms support of 8.45, repeated terms support of 7.64, language support of 8.40, Steno support of 16.48, and StenoKit/Turso support of 23.97/13.33. These values are recorded at the precision printed by the tests; subsequent hosted validation must retain the existing acceptance checks.

## Integration and release configuration verified

PR #20 merged into `main` at `d25fcdf9d625eea6ee31bd0b03c5994302e8065e`. All jobs in the [post-merge CI run](https://github.com/Ankit-Cherian/steno/actions/runs/35026199709) and [Security run](https://github.com/Ankit-Cherian/steno/actions/runs/35026199375) passed. This includes both hosted macOS test jobs, the CPU runtime and distribution preview, artifact upload/download checks, and full-source security analysis. The earlier requests below for fresh hosted validation are satisfied for this integrated source. [PR #17](https://github.com/Ankit-Cherian/steno/pull/17) and [PR #18](https://github.com/Ankit-Cherian/steno/pull/18) were closed after their updates were included in PR #20.

The three release environments are enabled, restricted to `main`, and require maintainer approval; administrator bypass is disabled. Signing and notarization credentials are confined to the protected `release` environment. The draft and publication environments contain no Apple credentials. Configuration verification does not establish signing, notarization, publication, or native app acceptance; those receipts belong in the [release checklist](../release/1.0-checklist.md).

## Bind reviews to the original security report

The diagnostic [C++ run](https://github.com/Ankit-Cherian/steno/actions/runs/35011924461/job/104533422378) retained the original SARIF. Comparing it with GitHub's API export identified the remaining mismatch: the export omits trace taxonomy annotations (`taxa`). The four findings have identical source locations, messages and trace steps after the documented end-line default. All bound source hashes match.

The receipt now records the original report's hashes for the three helper findings. The CLI hash is unchanged. The checker still binds every trace field, including taxonomy annotations; no query, severity threshold, source contract or review rationale changed. Future receipts must be derived from the retained original SARIF, because an API export does not preserve every field.

## Read implicit single-line SARIF ranges

The [final C++ scan](https://github.com/Ankit-Cherian/steno/actions/runs/35005628641/job/104504577186) completed analysis, but the local severity checker rejected a source range as incomplete. The fresh GitHub SARIF export contains the same four findings and complete trace hashes as the approved receipt. The runner's raw SARIF was not retained, so the log cannot identify which coordinate was omitted.

[SARIF 2.1.0 section 3.30.7](https://docs.oasis-open.org/sarif/sarif/v2.1.0/os/sarif-v2.1.0-os.html) defines an absent `endLine` as equal to `startLine`. Removing that redundant field from the exported findings reproduces the failure. The checker now applies that default to primary and trace locations before comparing identities. It retains explicit coordinates and all other trace fields. The four approved identity hashes, source hashes and review rationales are unchanged; altered ranges, changed traces and additional findings still fail.

Regression tests cover omitted primary and trace end lines, explicit invalid or changed end lines, and other missing primary coordinates. The original checker fails three equivalent-representation cases; the corrected SARIF suite passes all 34 tests. The original scanner document remains unchanged. This confirmed the representation correction locally; the hosted gate subsequently passed on the integrated source.

## Validate the remaining workflow updates together

The final repair PR includes the CodeQL action update from [PR #17](https://github.com/Ankit-Cherian/steno/pull/17) and Download Artifact update from [PR #18](https://github.com/Ankit-Cherian/steno/pull/18). Testing the combined revision avoids serial dependency merges that each invalidate the next branch's integration checks. The separate PRs remain traceable to their original commits and were closed with the integration link after PR #20 merged.

CodeQL uses the pinned v4.38.0 action in all initialization and analysis steps. Download Artifact uses pinned v8.0.1, with a hosted upload/download round trip that verifies both file layout and checksums. Full-source queries, the exact reviewed-finding gate, build and runtime checks, and post-merge validation remain required.

## Avoid duplicate contribution runs

CI previously ran the full macOS validation workflow twice when a branch with an open PR was pushed: once for the branch push and once for the PR update. The two runs used different concurrency groups and competed for hosted runners.

Automatic push validation now runs only on main. Pull requests retain every validation job, as do the merge queue, manual CI dispatch and release workflow. Contributors can request a hosted run before opening a PR through manual dispatch. No test, security scan, timeout or required merge check was removed.

## Review the four local-file path reports

The [full PR #20 C++ scan](https://github.com/Ankit-Cherian/steno/actions/runs/34999812499/job/104485163486) no longer reports automatic backend loading. Four severity-7.5 path reports remain: the CLI response file and the helper's WAV, VAD-model and transcription-model reads. Review found intentional local inputs and no identified less-trusted route into the app-owned helper. The [individual review](reviewed-codeql-findings.md) records the source evidence and the limits of that conclusion.

The C++ severity gate now checks an explicit review receipt for those four findings. It binds their complete traces and source hashes, prints their original severities and rationales, and rejects changed or missing evidence. New findings still block. This does not alter the scanner, dismiss GitHub alerts, or remove any query. Swift and Actions use the ordinary severity gate. All 176 local workflow and release contract tests pass. Against the actual four-result scan, the exact receipt passes; a missing receipt, changed contract, changed trace, duplicate finding or additional backend-loading result fails. Hosted validation subsequently passed on the integrated source.

## Finish observation before orderly helper shutdown

The [PR #20 runtime job](https://github.com/Ankit-Cherian/steno/actions/runs/34993531190/job/104463996293) passed 25 of 26 protocol cases. Its v1 case failed because the network observer could not inspect the owned helper. The receipt checked 27 of 28 processes and correctly reported incomplete observation. A later diagnostic passed, but did not clear that failure.

A local reproduction uses a real child process and process inspection to demonstrate a reachable shutdown race. Python can report no exit status while another thread has reaped the child but has not yet published its return code. The old harness waited for the helper to exit while observation was still running. The hosted receipt does not retain the failed query response or lifecycle stage, so it cannot establish that exact interleaving as the hosted cause.

The two orderly shutdown paths now stop and join observation before sending a valid shutdown request. Observation still covers normal responses and malformed shutdown requests. Its coverage ends before the valid terminal request; it does not establish absence of network activity during the shutdown acknowledgement or native teardown. Existing inspection failures remain failures, and the two complete startup scans, protocol correlation checks, exit checks and deadlines are unchanged. Timed EOF and crash paths retain their existing behavior.

The new regressions fail against the original ordering and pass with the correction. All 157 CI contract tests pass locally. The corrected harness also passes all 26 protocol cases on CPU and all 26 on Metal. Each receipt verifies 25 eligible backend-attested processes and 28 observed processes, with at least two complete scans per process and no network descriptors during the stated observation interval. Hosted results subsequently passed on the integrated source; this test-harness change does not alter app or native runtime behavior.

## Allow packaging to finish after native validation

The [PR #19 push runtime job](https://github.com/Ankit-Cherian/steno/actions/runs/34984483369/job/104432993535) exhausted its 60-minute allowance while creating the DMG. Native validation passed in 54 minutes 59 seconds; the public benchmark, Release app build, bundled transcription smoke test and distribution hygiene scan also passed before cancellation. GitHub reported that the job exceeded its one-hour execution limit.

The runtime and distribution job now allows 75 minutes, leaving room for packaging after the measured CPU validation time. Individual test and diagnostic deadlines, assertions, security checks and required merge checks are unchanged. The later hosted run completed successfully; the canceled job itself is not release evidence.

## Full security analysis after integration

[PR #16](https://github.com/Ankit-Cherian/steno/pull/16) merged at `9356e7a` after all 16 PR checks passed. The [subsequent main scan](https://github.com/Ankit-Cherian/steno/actions/runs/34981945058) reported five native findings. Both runs built the full source, but the PR query command also loaded CodeQL's diff-range extension. That restricted the reported findings even though the local severity checker examined every result it received.

The correction requires `CODEQL_ACTION_DIFF_INFORMED_QUERIES=false` on CodeQL initialization and analysis. Workflow-policy tests reject missing configuration, expressions, and unsafe job or step overrides. This changes query coverage; the severity threshold remains 7.0, and each reported finding still needs repair or an explicit review.

The native library-loading finding exposed automatic backend discovery in the bundled CLI. Steno links its CPU and Metal backends, but upstream initialization still searched for plugins before parsing CLI arguments. The runtime patch now initializes the linked registry directly when dynamic backend modules are disabled, and the builder explicitly sets and verifies that configuration. The explicit library-loading API remains available; this is not a general prohibition on dynamic loading. See the [patch inventory](../../scripts/ci/patches/README.md) for that boundary.

The regression loads a harmless constructor-marker plugin through each automatic entry point on the original build and rejects all four loads on the repaired build. An explicit-load control still executes the fixture. The repaired build also registers CPU and Metal and transcribes the public JFK sample on both backends, including model and audio paths with spaces. Package tests pass all 726 cases, the unsigned app builds, all 70 hosted macOS tests pass, and the three-fixture benchmark passes its report and zero-regression gates. Both CPU and Metal protocol suites pass all 26 cases, with all 25 eligible processes attested on each backend. Hosted security subsequently passed on the integrated source; these local checks do not complete signed-release acceptance.

## Include backend discovery in the runtime test fixtures

The [first PR #20 contract job](https://github.com/Ankit-Cherian/steno/actions/runs/34988763003/job/104447616481) failed six tests. Each test copied the runtime gate into a temporary repository, but its fixture omitted the newly added backend-discovery script. The gate therefore stopped before reaching the allocation, cancellation or protocol behavior the test intended to exercise. The earlier local 153-test result preceded that integration and did not validate the committed script.

The fixtures now include a configurable backend check. A new regression verifies its arguments and confirms that a backend-check failure preserves its exit status and prevents every later stage from running. Removing the real invocation from a disposable test copy makes that regression fail. All 154 CI contract tests pass locally. The production runtime gate is unchanged; hosted checks subsequently passed on the integrated source.
## Checkout maintenance

[PR #19](https://github.com/Ankit-Cherian/steno/pull/19) updates Checkout to the pinned v7.0.1 release throughout validation, security and release workflows. Version comments match the pin. Credentials remain nonpersistent, release checkouts remain bound to the exact source, and the native library retains its separately pinned revision.

Checkout now runs on Node 24. Its new restrictions on fork code under privileged workflow triggers need no exception here: these workflows do not use `pull_request_target` or `workflow_run`. No unsafe-checkout opt-in is enabled. Required hosted CI and Security checks must pass on the updated source before merge.

## Explicit ARM build targets

[`22c4ae9` — Specify ARM targets for native security builds](https://github.com/Ankit-Cherian/steno/commit/22c4ae98b2cc05fa1a13ddd82e9253b279d14720) makes the architecture explicit in both native build paths:

- The CodeQL Swift build uses `generic/platform=macOS`, `ARCHS=arm64`, and `ONLY_ACTIVE_ARCH=NO`.
- The standalone helper compilation passes `-arch "$EXPECTED_ARCHITECTURE"` to `clang++`, matching the existing CMake architecture setting.

These settings prevent the analysis build from depending on the runner's selected active destination or the compiler's implicit target. Architecture and deployment-target checks still inspect the produced binaries. Local unsigned ARM app and helper builds passed; later hosted C++ analysis completed successfully before reaching its security-findings gate.

When changing runners or Xcode versions, check the requested target and the resulting Mach-O architecture. Keep the standalone helper compiler aligned with CMake.

## Preserve failures and collect bounded runtime evidence

[`1cb181c` — Preserve runtime test failures and collect timeout diagnostics](https://github.com/Ankit-Cherian/steno/commit/1cb181c442aa8a0bb47ad01b362508885016e9cd) fixes test teardown that could obscure an inference timeout with a network-inspection error. Cleanup now stops the observer before intentionally killing the owned helper, always attempts to reap it, and reports secondary cleanup failures without replacing the primary exception.

After a failed protocol suite, the runtime lane runs one additional v1 request against the same public JFK fixture. The diagnostic retains the real helper, network observer, and backend attestation. It records timing, logical CPU count, requested threads, and CPU/process statistics without transcript text or command arguments. Its work budget is 180 seconds; bounded cleanup can follow. The shell exits with the original suite failure even if the diagnostic succeeds.

Regression tests cover cleanup order, primary-error preservation, an actual owned child's reaping, deadline interruption, backend mismatch, and original exit-status preservation. Diagnostic success is evidence for investigation; it never satisfies the failed protocol gate.

## CPU-specific inference budget

[`e324587` — Allow slower CPU inference in runtime contract tests](https://github.com/Ankit-Cherian/steno/commit/e3245877e52070200afbea7d6eb8ff96dca74398) follows a [hosted diagnostic](https://github.com/Ankit-Cherian/steno/actions/runs/34917534501/job/104218403326) that completed inference in **33.901 seconds**, exceeding the previous 30-second limit. The runner reported three logical CPUs and the request used four threads. Backend attestation reported CPU; 230 network scans observed no network file descriptors.

Only explicit CPU mode, `GGML_METAL_DEVICES=0`, now allows 180 seconds for inference responses. Default and Metal runs retain 30 seconds. Model readiness, ordinary frame reads, backend attestation, network-monitor startup, and lifecycle operations keep their separate deadlines. The protocol receipt records the selected inference budget.

The local follow-up passed all 26 protocol cases with 25 attested CPU processes. Added tests verify budget selection and unchanged non-inference deadlines. This adjustment changes the test harness, not app inference behavior, advertised latency, or Metal qualification. Recheck measured runner behavior before changing another deadline or thread count.

## Actionable security findings

[`f54c2e2` — Report source locations for blocking security findings](https://github.com/Ankit-Cherian/steno/commit/f54c2e2b26bfd6729b8c030ba0cf26dac05e14b8) adds source locations and scanner messages to the existing severity-gate output. It supports direct and indexed SARIF artifact locations and escapes control characters so each finding stays on one log line.

This was needed because the [completed C++ scan](https://github.com/Ankit-Cherian/steno/actions/runs/34917538707/job/104218321712) produced blocking local results while GitHub's exported analysis reported zero results. The gate previously printed only rule IDs and severities. An empty uploaded result set did not explain or dismiss the generated findings.

The high/critical threshold and treatment of existing or suppressed findings are unchanged. Two regressions cover location reporting and indexed artifacts. Diagnose findings from generated SARIF and source evidence; do not bypass the gate because the upload view differs or because a result may involve vendored code.

## Cancellation test scheduling

Three [coordinator tests](../../StenoKit/Tests/StenoKitTests/SessionCoordinatorLiveContextTests.swift) deliberately hold a synchronous Accessibility call while a second task stops or cancels the session. Under constrained cooperative scheduling, the held call could occupy the executor needed by the test driver. The suite then stopped making progress instead of evaluating its assertions.

The fixtures now use an independent dispatch-backed task executor on macOS 15 and later. The deferred-setup test starts capture independently, obtains its session identity from the capture callback, and uses a bounded condition wait to observe the blocked call before canceling. Its readiness wait remains one second. The final-revalidation test arms its block when final transcription starts, after setup has finished, so it cannot accidentally cancel an earlier setup phase.

The existing focus-drift, exactly-once stop, cancellation, no-context-read, no-insertion, no-history and no-usage assertions remain. Production coordinator and helper code did not change. The deployment target remains macOS 13; older systems retain the previous executor path.

Before the correction, the isolated capture test and full suite stalled with `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`. Afterward, all three tests passed ten consecutive strict runs, and the full strict suite passed all 720 tests. The normal coverage-enabled suite and unsigned app build also passed. The [macOS 15 PR job](https://github.com/Ankit-Cherian/steno/actions/runs/34920713779/job/104228098979) and [macOS 26 PR job](https://github.com/Ankit-Cherian/steno/actions/runs/34920713779/job/104228098602) subsequently passed on commit `501e648`.

## Corrections to the pinned native library

[`e6a6208` — Correct allocation handling and arithmetic in the pinned runtime](https://github.com/Ankit-Cherian/steno/commit/e6a6208) contains the patch, reproducible build integration and allocation regressions.

The [location-reporting scan](https://github.com/Ankit-Cherian/steno/actions/runs/34919411377/job/104223939450) identified 57 multiplication results and four allocation-error results in compiled whisper.cpp sources. The [reviewed patch inventory](../../scripts/ci/patches/README.md) maps all 61. Integer products now use their intended destination width before multiplication. Four nonthrowing allocations make existing null-return and cleanup branches reachable. Two floating-point products now use double precision, including a mel-spectrogram remainder calculation; these changes need inference regression checks.

The builder verifies the original pinned checkout, stages tracked sources separately, and applies the checked-in patch there. The source directory is identified by upstream revision and patch SHA-256. Each reuse reconstructs expected hashes and rejects modified source, manifests, unexpected files or links. An existing CMake cache tied to a different source directory fails without deletion. Generated JavaScript package metadata goes into the build directory so configuration does not change staged source. Build metadata still identifies the original upstream revision; the source manifest records the patch separately.

Four allocation-failure regressions compile the actual CPU and Whisper implementations into separate test executables. On the original pin, all four injected failures failed their null-return and cleanup assertions; all three successful controls passed. With the patch, all seven checks passed. The native lane runs these tests before its protocol checks, and an allocation-test failure stops the lane. Fault injection is absent from the shipped helper.

The patched native build and subsequent source-hash verification passed locally. The three-fixture transcription benchmark passed its report and zero cleanup-regression gates. A direct comparison against the original runtime produced identical transcripts and WER/CER for all three fixtures. This small fixture set does not certify general recognition accuracy or prove bit-identical mel features. Local protocol validation passed all 26 cases on CPU and all 26 on Metal, with 25 attested processes per backend. Prompt verification, VAD integrity, seven prompt-scoring fixtures and five repeated silence requests also passed. These results do not resolve the separate hosted VAD timeout or replace fresh hosted C++ analysis.

## Bounded network observation and failed-constructor cleanup

[`5eacc86` — Keep runtime observation bounded during test teardown](https://github.com/Ankit-Cherian/steno/commit/5eacc86) contains this correction.

Local process inspection took approximately two seconds per `lsof` query. Two launch scans require four queries, so the previous three-second startup wait failed before the helper received a model-load request. The original unpatched helper reproduced the same failure. Numeric-UID and descriptor-only options did not improve timing; the latter also removed inspection rows and was not adopted.

Each query now has a five-second deadline, with 25 seconds for startup and six seconds for observer shutdown. Two complete all-files/network-query pairs remain mandatory. A query timeout, inspection error or network descriptor still fails the gate. The observer checks for shutdown between queries and joins its thread when construction fails. Raw-process test cases place monitor construction inside their cleanup scope and always reap their owned process. Protocol, model-readiness, inference and cancellation budgets are unchanged by this correction.

Focused regressions exercise delayed scans, real subprocess timeout and reaping, constructor-thread cleanup, network-descriptor rejection and process cleanup in the three pre-readiness interruption branches. Forced-crash tests request observer shutdown without waiting, kill and reap the helper, then join the observer. Previously, waiting before the kill allowed a response to arrive while the helper was still alive; the test misclassified that buffered response as output after a crash. Real-child regressions reproduce that failure, ensure observer errors cannot prevent the kill, and retain rejection of buffered output. All 117 CI contract tests passed after these corrections. The protocol receipt records the observer budgets. App behavior and the requirement for no network descriptors are unchanged.

## Hosted VAD timeout investigation

[`f878f48` — Collect VAD and stream timing after runtime failures](https://github.com/Ankit-Cherian/steno/commit/f878f48) adds the diagnostic paths.

The [runtime job on `501e648`](https://github.com/Ankit-Cherian/steno/actions/runs/34920713779/job/104228098787) passed 22 of 26 cases. Four full-JFK requests with VAD timed out at 180 seconds: finish priority, crash after final, stream vocabulary acceptance and prompted one-shot verification. The fourth uses four ASR threads; the three stream cases use eight. All 25 eligible processes attested CPU, and 9,144 network scans found no network descriptors.

The ASR-only diagnostic completed in 34.702 seconds on a runner reporting three logical CPUs. It does not exercise VAD. At that revision, both helper VAD constructors retained the library's default of four threads. The initial logs did not establish whether requesting more workers than the runner's CPU count caused the timeouts.

After a failed protocol suite, the lane now compares the upstream VAD-only executable with four threads and with the available CPU count capped at four. It then sends a complete v2 stream request with VAD to the real helper. Each VAD trial is bounded to 60 seconds; the stream retains the 180-second diagnostic budget. Timing, CPU and backend evidence distinguish these paths without printing transcripts. Every path preserves the original protocol failure. That diagnostic commit changed neither production VAD configuration nor protocol deadlines.

## Bound VAD workers to the reported hardware count

The [comparison on `043314a`](https://github.com/Ankit-Cherian/steno/actions/runs/34923180560/job/104235534694) isolated the speech detector on the same three-CPU runner and 11-second public JFK fixture. Four VAD threads took **58.838 seconds**; three took **0.029 seconds**. Both produced the same four speech segments with identical boundaries. The separate ASR-only request completed in 31.656 seconds. This establishes a severe VAD slowdown from requesting more workers than the runner reports CPUs; it does not measure end-to-end app latency.

The [separate PR run](https://github.com/Ankit-Cherian/steno/actions/runs/34923182954/job/104235541406) reproduced the difference: its four-thread VAD trial exceeded 60 seconds, while three threads completed speech detection in 0.040 seconds. Its original full-stream diagnostic still timed out at 180 seconds.

Both helper VAD constructors now use one parameter factory. It caps the library's four-worker default at `std::thread::hardware_concurrency()`, with one worker when that hint is unavailable. Hosts reporting four or more CPUs retain four VAD workers. Backend selection, ASR thread requests, VAD thresholds, context ownership and protocol deadlines are unchanged.

The integrity test covers unavailable, one-, two-, three-, four- and eight-CPU hints, plus the maximum unsigned value, and checks that the GPU fields retain their defaults. Running those assertions against the original unbounded policy fails. The hardware hint does not guarantee the process's effective CPU allocation; the hosted protocol suite still has to validate the integrated correction.

Local validation of the correction passed all 26 CPU protocol cases, all 26 Metal cases, the VAD integrity and prompt-verification checks, 720 package tests, 70 hosted macOS tests, the app build, 127 CI contract tests and the three-fixture benchmark gates. Each protocol run attested all 25 eligible helper processes. The first Metal attempt failed during GPU initialization inside the local sandbox; the same binary passed a direct Metal probe and the full suite outside that restriction. Hosted runner validation subsequently passed on the integrated source.

## Completed-final crash observation

On `e48c48d`, the [push runtime job](https://github.com/Ankit-Cherian/steno/actions/runs/34925595114/job/104242856558) passed 25 of 26 protocol cases. The completed-final crash case failed its network inspection. It had already spent approximately 126 seconds in the case; the artifact recorded 7,133 scans and no observed network descriptors, but only 27 of 28 owned processes qualified. Incomplete observation correctly kept the gate failed.

An in-progress inspection could overlap the intentional kill because the shared crash helper requests observer shutdown, kills the process, then joins the observer. The completed-final case now accepts the final result, checks for extra frames, and stops and joins the observer while the helper remains alive. It then performs the same forced crash and EOF assertions. Tests that interrupt active decoding retain immediate kill before observer join.

Two deterministic regressions failed against the old ordering and passed with the correction. They exercise the actual crash and cleanup methods, verify observation finishes before process destruction, and preserve an injected observation failure while still reaping the owned process. All 31 focused cleanup tests passed, including the existing immediate-kill and extra-output checks. The hosted artifact did not record the exact failed inspection phase. The later passing hosted run does not resolve that diagnostic uncertainty.

## Cancellation while encoding

The [PR runtime run on `e48c48d`](https://github.com/Ankit-Cherian/steno/actions/runs/34925599511/job/104242870245) failed the cancellation/restart case after 6.118 seconds with an unlabelled response timeout. The same case passed in 1.363 seconds in the push run. The test now identifies the response stage in failures; its assertions and five-second acknowledgement and shutdown limits are unchanged.

A local public-fixture probe separated the four waits. Cancellation, replacement start and replacement cancellation replied immediately. Delaying cancellation by 10–100 milliseconds after finish made shutdown wait another 0.413–0.510 seconds on an 18-CPU Mac. A stack trace during that wait showed the main thread joining the worker while the worker was still computing encoder graphs. All local trials met the existing five-second limit. This establishes the local cancellation gap without proving the exact unlabelled stage that failed on the hosted runner.

The pinned library accepts a request abort callback but does not pass it into its scheduler-based encoder and decoder graph computation. It checks cancellation only after completing that work. The correction passes the callback into participating backends for each graph and uses scoped cleanup to synchronize and clear it after success, cancellation or an exception. CPU already exposes the setter through its backend registry; the Metal registry now exports its existing setter. The changes are applied in the staged native patch, with the original vendor checkout preserved. CPU can stop between compute nodes. Metal retains its existing command-buffer granularity, so the change does not promise immediate interruption of an in-flight GPU graph.

Nine CPU regressions exercise the actual scheduler and backend: cancellation before and during a graph, callback removal checked through direct backend reuse, healthy numerical output, and cleanup when graph computation throws. The original implementation fails three of the checks. An intermediate correction without scoped exception cleanup fails the exception regression. The final correction passes all nine. Ten Metal controls also pass with explicit GPU assignment and a checked numerical result. They cover the registered setter, cancellation at the helper boundary, exception recovery and healthy reuse; they do not establish interruption inside a Metal graph or directly observe callback clearing. The native lane runs the selected backend's checks before protocol validation, and a regression failure stops that lane. The allocation checks still pass all seven cases, and reconstructing the previous patch confirms that its 61 security corrections remain unchanged; only the scheduler cancellation paths and Metal registry differ.

The final build repeated the same delayed-cancel probe three times: shutdown returned in 0.091–0.119 milliseconds, compared with 0.510 seconds in the original 10-millisecond-delay trial. This is a controlled local cancellation measurement, not advertised end-to-end dictation latency.

## Synchronize the delayed-append test

The [macOS 26 push job on `637325c`](https://github.com/Ankit-Cherian/steno/actions/runs/34963736637/job/104363180475) failed the delayed-append test while the independent PR job passed. The test starts completion, sleeps for 30 milliseconds, checks two actor properties, then releases an append. Scheduling delays can push those steps beyond the coordinator's 150-millisecond grace period. Completion then takes the intended fallback for a permanently blocked append, invalidating this test's expectation that every provisional frame drains first. An isolated reproduction with a 250-millisecond driver delay reproduced the failure without changing production behavior.

Debug builds now expose an internal, optional observer when completion reaches a busy append, before the grace-period clock starts. The test waits for that event, checks that finish has not run, releases the append, and then allows completion to proceed. Completion revalidates session ownership after the observer returns. The observer is absent from Release builds and does not suspend Debug builds when unset. The 150-millisecond deadline and the separate permanently blocked-append test remain unchanged.

The revised test retains its final sample counts, contiguous ranges, single-append concurrency, and no-fallback assertions. A mutation that bypasses the wait fails the new entry check and the ordering assertions. Ten repetitions of the corrected test and its permanently blocked sibling passed all 20 checks. A separate trial delayed the driver by 250 milliseconds after wait entry and passed. The full coverage-enabled package suite passed 720 tests; the app build and all 70 hosted tests passed. A Release package build also passed, and symbol inspection confirmed that it contains no observer symbols. Removing the added Debug blocks exactly reproduces the previous production source. Hosted validation subsequently passed on the integrated source.

## Keep editor setup owned during cancellation

A normal-scheduler stress run on `8c99926` reproduced an editor-context read after session cancellation. Ten full runs with a constrained cooperative pool had passed; the third normal run failed the existing no-read assertion. The Accessibility handle already checked cancellation after metadata revalidation and before reading text. The detached setup task had not received cancellation: start kept it in a local array across an actor suspension before registering it with the session.

Editor setup is now registered before that suspension. Capture close retains setup-task ownership while awaiting the recorder, so cancellation can reach those tasks until ownership transfers to the captured session. A failed close cancels its setup tasks; successful ordinary capture close preserves them. Global cleanup cancels every session's setup tasks before awaiting individual resource cleanup.

The regression tests hold metadata revalidation before any bounded text read, cancel at controlled lifecycle boundaries, and await the setup task before asserting that no text was read. They also cover ordinary completion so cancellation repair cannot silently remove valid editor context. These tests use simulated editors and do not inspect personal documents.

With the regression controls retained, the original ownership paths fail 16 assertions. The corrected focused suite passes five test declarations covering ten cases. The full coverage-enabled package suite passes 722 tests, the unsigned app build and all 70 hosted macOS tests pass, and the three-fixture benchmark passes both report and zero-regression gates. Thirty further full runs under the normal executor pass all 21,660 test executions. These local results do not identify the cause of the separate hosted package stall or establish behavior against a real editor.

## Observe intentional crashes without delaying the kill

The [push runtime job on `8c99926`](https://github.com/Ankit-Cherian/steno/actions/runs/34965776335/job/104369895615) passed 25 of 26 cases. The remaining case, a crash during finish, reported that the network observer could not inspect its owned helper. The separate PR run passed all 26 cases. The failed receipt does not contain the raw inspection response, so it cannot identify that response precisely.

A deterministic regression reproduces a race consistent with the failure: an inspection already in progress loses its target when the test intentionally kills the helper, before process reaping has made the exit visible to the observer. The harness marks that intentional termination boundary and accepts an empty `lsof` exit-one result only after confirming that the same owned process was reaped with `SIGKILL`. An incomplete final query does not count as a completed observation. The two complete startup scans remain required.

The kill still happens before the observer joins, preserving the test's interruption timing and rejection of buffered output. Earlier observation failures, query timeouts, diagnostic output, unexpected query exit codes, network descriptors and an unconfirmed kill remain failures. The exception applies only to the explicitly marked termination boundary; it does not establish observation after that boundary or replace a fresh hosted run.

The observer correction passes all 141 CI contract tests, including the reproduced race, failed-kill and observation-error controls, minimum scan requirements, and buffered-output rejection. The revised harness also passes all 26 native protocol cases on CPU and all 26 on Metal. Both receipts verify 25 backend-attested processes and report zero network descriptors across all 28 owned processes.

Prompt-scoring logs also identify fixture synthesis, compilation and inference separately, and the existing fixture output is line-buffered so progress reaches the CI log promptly. This makes a delay visible without changing fixture text, scoring parameters or assertions. The local CPU scorer passes with all stage labels and seven fixture results present. The earlier PR run also completed its native checks and public benchmark; its long quiet interval was not a confirmed hang.

## Match product checkout names consistently

The [PR runtime job on `8c99926`](https://github.com/Ankit-Cherian/steno/actions/runs/34965780817/job/104369888614) passed native checks, the public benchmark, the app build and bundled-runtime smoke tests, then failed the distribution hygiene scan. Its diagnostic named four bundle files but did not identify the matched pattern.

The scan compared the checkout basename with `Steno` case-sensitively. GitHub's lowercase `steno` checkout therefore added the bare product name to the forbidden strings, matching legitimate bundle identifiers and helper names. Public metadata fixtures reproduce all four reported file failures under the original scan. This establishes a false-positive mechanism; the original message was not proof that an absolute private path had leaked.

The comparison now treats capitalization consistently. Full home, checkout, runtime, model and build paths remain forbidden, as do distinctive private checkout names. Regression tests verify both the legitimate product metadata and rejection of those private paths. The original scan fails three assertions; the corrected release-guard suite passes all 27 tests, and the full CI contract suite passes 146. Workflow policy and shell syntax checks also pass. A complete scan of the final packaged app remains required.

## Keep helper pipe reads off the cooperative executor

The [push macOS 26 package job on `8c99926`](https://github.com/Ankit-Cherian/steno/actions/runs/34965776335/job/104369895545) stopped making progress with 223 test declarations unfinished and reached its 45-minute job limit. The log does not contain thread stacks, so it cannot identify the blocked operation directly.

A local reproduction exposed a scheduling defect in the production helper connection. A streaming reader ran a synchronous pipe read inside `Task.detached`, occupying a Swift cooperative-executor worker while the helper was idle. With a constrained pool and a caller at the same priority, the test stalled beyond an external 20-second limit. Its thread sample showed that worker blocked in the pipe read. The legacy protocol used the same blocking approach for individual exchanges.

Both blocking paths now run on per-helper serial dispatch queues. Async callers suspend while waiting for results, leaving cooperative workers available for timers, cancellation and other sessions. Existing protocol framing, deadlines, process termination and response validation retain their behavior. The streaming reader still exits on response failure or EOF.

The regression exercises both protocol versions at the reader's priority. An independent watchdog releases only the fixture's owned child if progress stalls, and firing that watchdog fails the test. This prevents the failure case from hanging the test runner indefinitely or passing after forced recovery. The local reproduction confirms the scheduling defect; without hosted stacks, attributing the original job timeout to it remains an inference.

Under strict cooperative-pool scheduling, the original implementation fails both protocol cases and the corrected implementation passes both without watchdog intervention. The normal package suite passes 723 tests, the app build and all 70 hosted tests pass, and the three-fixture benchmark passes its report and zero-regression gates.

An additional full-suite strict-pool trial reaches its 90-second diagnostic limit. Its stack identifies an intentionally blocked Accessibility test fixture waiting on a condition variable while the test driver awaits session start; the runtime pipe reader is on its separate dispatch queue. That failed diagnostic is retained. It does not establish compatibility of the whole suite with one-worker scheduling, and it is separate from the normal package and hosted commands required by CI.

## Preserve output read just before process exit

The [push macOS 15 package job on `21c10b9`](https://github.com/Ankit-Cherian/steno/actions/runs/34973063324/job/104393830471) completed all 723 tests with one failure: a child exited with the expected status of 42, but its `boom failure` error message was missing from the returned stderr. The same suite passed in the separate PR job, so a passing retry alone would not explain the failure.

The readability callback could remove bytes from the pipe and pause before appending them to its accumulator. Meanwhile, the termination handler could disable future callbacks, drain the now-empty pipe and return an empty result. The accumulator's lock protected individual appends and snapshots, but not the transfer between them.

Each stream now holds its lock across the read and append. Final drainage and the result snapshot use that same lock, so they wait for any reader that has already taken bytes from the pipe. The termination handler disables readability callbacks before acquiring the lock and resumes the caller after releasing it. Standard output and standard error retain separate locks.

A regression uses a real pipe and holds the callback after it has read the bytes. The original ordering returns zero of the expected 13 bytes; the repaired ordering preserves the complete message. All 11 focused tests pass, including the unchanged failing CLI assertion, simultaneous output beyond pipe capacity, cancellation, and caller-owned redirected handles. The full package suite passes 726 tests, the app build and all 70 hosted tests pass, and the three-fixture benchmark passes its report and zero-regression gates. Ten further normal-scheduler package runs pass all 7,260 test executions. Hosted checks subsequently passed with this repair in the integrated source.

## Earlier verification records

The cancellation and completed-final observation follow-up passed **130 CI contract tests**, **720 package tests**, **70 hosted macOS tests**, the unsigned app build, and all **26 protocol cases on CPU and Metal**. Each protocol suite verified 25 backend-attested processes and observed no network descriptors across all 28 owned processes. The final staged library also passed nine CPU cancellation regressions, ten Metal controls, seven allocation checks, prompt scoring and decision checks, VAD integrity, and five retained-helper silence repetitions. The three-fixture benchmark passed its report and zero cleanup-regression gates. These results cover local fixtures; they required the subsequent hosted CI and Security runs recorded above before merge.

For the VAD-worker correction, local verification passed **127 CI contract tests**, **720 package tests**, **70 hosted macOS tests**, unsigned app/helper builds, both 26-case CPU/Metal protocol runs, and the benchmark gates described above. The VAD-only comparison and full v2 VAD diagnostic also completed locally. The local stream diagnostic could not read CPU utilization; its backend and network evidence were available. These local results do not establish behavior on the hosted runner.

Local verification after the ARM and teardown corrections passed **85 CI contract tests**, **720 package tests**, unsigned ARM app/helper builds, workflow policy checks, and actionlint. The CPU-budget and SARIF-output follow-up passed **89 CI contract tests**. These counts describe those revisions and must not be reused as validation of later edits.

On `043314a`, the [full Security workflow](https://github.com/Ankit-Cherian/steno/actions/runs/34923182707) passed, including the C++ high/critical severity gate after repair of the 61 prior blocking results. Package and hosted-app jobs passed on both macOS 15 and 26. The runtime suite still had three VAD-related timeouts; the diagnostic comparison above identified a VAD worker-count correction. On `e48c48d`, the [Security workflow](https://github.com/Ankit-Cherian/steno/actions/runs/34925598286) and both macOS test matrices passed. Both runtime runs passed the previously failing long transcription cases and 25 of 26 cases overall. The push run failed completed-final network observation; the [PR run](https://github.com/Ankit-Cherian/steno/actions/runs/34925599511/job/104242870245) timed out in cancellation/restart. These results validated the VAD timing improvement but left CI blocked at that revision. The follow-up corrections and completed hosted runs are recorded above. Signing, notarization, release publication, and manual app acceptance require separate evidence in the [1.0 release checklist](../release/1.0-checklist.md).

## Artifact download maintenance

[PR #18](https://github.com/Ankit-Cherian/steno/pull/18) updates Download Artifact to the pinned v8.0.1 release. Named artifacts still extract directly into the requested directory. The action now uses Node 24 and fails on artifact digest mismatches by default; the release workflow retains that default. Upload Artifact was still on its v4 pin then.

The workflow-contract job uploads a small text fixture and checksum with that upload pin, downloads it with the release download pin, then checks the checksum and direct extraction layout. This exercises the action pairing without signing an app, accessing Apple credentials, creating a GitHub release, or publishing files as a stable download. The hosted round trip passed before integration and in the post-merge CI run above. This check does not establish notarization or release acceptance.
