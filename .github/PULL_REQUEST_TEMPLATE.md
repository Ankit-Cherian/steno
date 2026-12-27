## Summary

<!-- Brief description of what this PR does -->

## Checklist

<!-- Check applicable items and explain any that do not apply. See CONTRIBUTING.md for the commands and required checks. -->

- [ ] `scripts/check.sh` passes, and its last lines are below
- [ ] Changed behavior has a test. Changes to transcription or cleanup say whether the recorded speech check ran
- [ ] A bug fix names the check that would now refuse the same mistake: a type, a code rule or a test
- [ ] A raised count in `code-rules.toml` has its reason below
- [ ] New tests wait for the thing they check, and no time limit was raised to make a test pass
- [ ] Checks done by hand in the app, and distribution checks, are listed apart from automated tests and test pictures
- [ ] Any forced unwrap, forced cast or `try!` is in a narrow place, with a reason in the code
- [ ] UI uses the shared theme colors, is checked in all five, and follows the design records (`docs/design/1.1-design-record.md` for the windows; `docs/design/1.2-overlay-and-colors.md` for the overlay, captions and colors)
- [ ] Interactive elements have VoiceOver labels
- [ ] Animations check `accessibilityReduceMotion`
- [ ] No hardcoded credentials, keys, or private endpoints
- [ ] Code, documentation, images, and attached logs contain no private user data or personal file paths
- [ ] Security-sensitive behavior changes include tests and documentation updates

## Validation

<!-- Name the commit you tested, the checks you ran and their results, and what still needs checking by hand. For documentation, say how you checked the claims, links and diff. Leave out private logs and local paths. -->
