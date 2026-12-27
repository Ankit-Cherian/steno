# Why the checks are the way they are

The [CI guide](../ci-cd.md) says how the checks work now. This page keeps the reasons and the evidence behind them, so nobody undoes one by accident. The full investigation of each older problem is in this file's history before December 2026.

## Tested on a Mac before a merge, by GitHub's Macs after it

Changed in December 2026.

Until then, most pull requests waited for two to five of GitHub's Macs. When none was free, a job waited 15 minutes or more and was then dropped, and the change could not be merged. A release ran everything a third time.

- The maintainer's Mac runs the tests before a merge and posts the result. GitHub's Macs run them on main.
- Pull requests still run on GitHub, on Linux only. That includes a C++ scan that needs no build.
- A release requires GitHub's own complete runs of the exact commit instead of repeating them.
- A job that never got a Mac is reported as that. It is no longer tried again by itself, and it no longer looks like a failed test.
- A real failure on main stops the next merge until its cause is written down. A second attempt that passes does not clear it.
- The app tests run twice on main. That is how a test that checks too early shows itself.
- The separate publishing and recovery workflows, the rules that chose jobs for each file, the automatic second tries and the after-failure diagnostics were removed. Nothing needed them anymore.

The cost:

- A problem that only GitHub's older Macs, the Swift scan or the Mac's C++ scan can find now appears just after a merge instead of before it. No release can contain it.
- GitHub itself no longer asks for a new look at the accepted security findings when a file behind them changes. `land.py post` asks instead, and again when it merges. The required `mac-tests` status is what enforces it.
- No check uploads and downloads a file between two jobs anymore, so only a release does. After an update of those two actions, run the release rehearsal on GitHub once before the next release.

## Rules, counts and one time limit

Added in December 2026, after a reading of every bug recorded since the first release.

- **Counts instead of a clean start.** Many patterns are still in the code and mostly harmless there. Rewriting them all would have risked more than it fixed. An exact count for each file lets the old ones stay and refuses new ones.
- **A small reader of our own.** The rules need to tell code from text and comments, and nothing more. It has no dependency to update, and its tests cover raw text, text over several lines and nested values.
- **Exact counts, not limits.** With a limit, a removed line would leave room for a new one. `check-code-rules.py --lower` brings the numbers down.
- **One time limit for the package and app tests.** A test once waited 45 minutes for its own stand-in, and the log did not say which. A limit on each test has to be remembered each time. Watching the whole run covers all of them, and a slow Mac can't trip it while tests still finish. The speech engine tests have their own limits, below.
- **Warnings are errors.** Several bugs were ignored results that the compiler had pointed out.

## Speech engine tests

**Three threads.** GitHub's Macs have three processors. Recognizing the public sample took 6.8 seconds with two threads, 4.4 with three and 35.7 with four, with the same text each time ([measurement](https://github.com/Ankit-Cherian/steno/actions/runs/36804958331/job/110187273962)). `STENO_TEST_WHISPER_THREADS=3` sets this for tests only.

**Speech detection uses no more threads than there are processors.** On the same Macs, four threads took 58.8 seconds and three took 0.03, with the same segments ([measurement](https://github.com/Ankit-Cherian/steno/actions/runs/34923180560/job/104235534694)). The app's helper has the same limit.

**180 seconds for an answer without a graphics processor, 30 with one.** A correct answer once took 33.9 seconds on a GitHub Mac ([run](https://github.com/Ankit-Cherian/steno/actions/runs/34917534501/job/104218403326)). Starting, cancelling and stopping keep their own shorter limits. These are limits for tests. They say nothing about how fast dictation is.

**The network check.** The tests watch the helper for any network connection. Two complete looks at its open files are required for each launch. Each query may take 5 seconds, starting up 25 and stopping 6, because one look took about 2 seconds on a Mac. A look that fails or stops early fails the test. There is one exception. When a test kills the helper on purpose, a look that was in progress at that moment finds nothing, and that is accepted only after the test confirms that it killed that same process.

**Order when stopping.** The network check ends before the helper is asked to stop. Otherwise it can look at a process that is just disappearing, which looked like a failure ([run](https://github.com/Ankit-Cherian/steno/actions/runs/34993531190/job/104463996293)).

**The packaged helper must answer by itself.** The command-line engine can stand in for a broken helper, so the test of the packaged app counts only answers from the helper.

## The patched engine

The engine is built from a pinned revision with [reviewed corrections](../../scripts/ci/patches/README.md). A build uses a separate copy and checks every file's hash each time. It never changes the original checkout.

## Security scans

**The whole build is watched.** Watching only the compiler was faster and still read every file, but the C++ scan lost a reviewed finding and the Swift database was about 7% smaller. A list of files that were read can't show that kind of loss.

**A scan proves which files it read.** A build that skips a file still gives a clean, smaller result. `check-codeql-sources.py` opens the finished database and compares it with the files that had to be there.

**Results are read from the scan, not from GitHub.** GitHub once showed no alerts for a scan that had found 61 problems ([scan](https://github.com/Ankit-Cherian/steno/actions/runs/34917538707/job/104218321712)). `check-sarif.py` reads the scan's own output, including old and dismissed findings.

**Every scan looks at the whole code.** Looking only at changed lines is turned off, and the policy check keeps it off.

**The scan without a build finds almost the same problems.** On the unpatched engine it reports all 61 problems that the patch corrects. Two accepted findings, in the command-line tool and in the app's helper, appear only in the scan on a Mac, so a new problem of that kind shows after a merge. It runs on an Arm machine, because Steno ships only the engine's Arm code.

## App tests in four processes

Most of their time is spent waiting for real animations, one test after another. Four processes wait at the same time. Splitting them over more Macs would add another chance of getting none.
