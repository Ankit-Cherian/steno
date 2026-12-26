## Summary

<!-- Brief description of what this PR does -->

## Checklist

<!-- Check applicable items and explain any that do not apply. See CONTRIBUTING.md for the commands and required checks. -->

- [ ] The checks I ran are listed below; code changes pass `scripts/check.sh` as described in `CONTRIBUTING.md`
- [ ] Changes to app behavior include hosted macOS tests; changes to transcription, the runtime or cleanup include the required benchmark checks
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
