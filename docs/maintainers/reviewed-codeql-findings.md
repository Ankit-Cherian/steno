# Reviewed security findings

A finding of severity 7 or higher stops a merge and a release. These ten were read, judged not to be a problem in Steno, and written down in [`scripts/ci/reviewed-findings.json`](../../scripts/ci/reviewed-findings.json).

## Four local files

The scan reports that the speech engine opens a file whose path came from outside. That is what these programs are for. No route was found from a less trusted program into the helper that Steno starts.

| File | Why it is accepted |
| --- | --- |
| Response file of the command-line engine | It is read only when the single argument starts with `@`. Steno always passes several arguments. |
| Recording | Steno creates the path and sends it through a pipe that only its own helper holds. A recording that could not be turned into text may move to a new private folder and be sent again when the person chooses Try Again. The Speech model check sends a silent clip that Steno writes itself. |
| Speech detection model | The person chooses it in Settings. Custom paths are supported. |
| Transcription model | The same. It never comes from recognized text or from a request over a network. |

Someone who starts the helper directly can name any file that they could already read. The pipe is not a way to identify other programs. This review doesn't show that a damaged model or recording is safe to read, and it doesn't test every combination of macOS permissions; see [Apple's note on file access](https://developer.apple.com/forums/thread/678819). A helper with more rights than the app, a helper that others can send requests to, or a new source of paths needs a new review.

## Six results in code that never runs

The scan without a build reads two functions of the engine that nothing calls, `ggml_conv_transpose_2d_p0` and `ggml_win_part`, and reports six multiplications in them. The scan with a build does not report them.

## How a review is matched

An entry names the rule, the line of code that the finding points at, the marked text, and every place its data comes from. If the same line appears more than once in the file, the entry says which one. A line number is not part of it, so code above may move. Neither are the steps in between: the reasons are about who chooses the path and what gets opened.

Each scan must report its reviewed findings exactly once. A finding that is new, changed, repeated or gone stops the check. A dismissal on GitHub changes nothing here. The scan prints every accepted finding with its reason.

`depends_on` lists the files that one reason rests on, such as the code that starts the helper. `every_reason_depends_on` lists those behind all of them, such as the patch and the build scripts; a name that ends in `/` stands for a folder. When a change touches one, or the record itself, `scripts/land.py post` shows the reasons and asks for an answer, which goes into the merge commit. This is a question for a person. No scan can answer it.

## When a scan stops on one

1. Read the finding in the job's log. It shows the place and its identity.
2. Decide whether it is a real problem. If it is, fix the code.
3. If it is not, write the entry and its reason by hand in the same pull request. Nothing updates the record by itself.

To repeat the check on a finished scan:

```bash
python3 scripts/ci/check-sarif.py --directory RESULTS --category /language:c-cpp-source \
  --reviewed-findings scripts/ci/reviewed-findings.json --source-root SCANNED_FILES
```
