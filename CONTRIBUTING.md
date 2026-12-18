# Contributing

Open an issue with reproducible steps, then submit a focused pull request. Include test results and synthetic screenshots for UI work. Never include clipboard history, real API keys, certificates or private recordings.

Target macOS 15+, Swift 6 toolchain in Swift 5 language mode. Keep AppKit and SwiftUI changes on the main actor. Use native frameworks first. Document license and provenance before adding any third-party code. Add behavior tests with isolated temporary stores and synthetic input. Run the build and test suite before submitting.

Report privacy or security issues privately via GitHub security reporting when available. Do not post sensitive reproductions publicly.

## Local checks

- Use `Scripts/test.sh` for Swift Testing and `node --test Sources/StashShare/Worker/worker.test.mjs` for the optional R2 handler.
- Run `Scripts/build.sh` to produce a locally signed app. Launch `dist/Stash.app/Contents/MacOS/Stash --demo` to try a temporary library with generated content. Use `Scripts/preview.sh` to render the offscreen UI fixtures into `tmp/previews/`.
- Keep SwiftPM and the native Xcode scheme in sync. When adding, renaming or removing app source files under `Sources/`, regenerate the checked-in project with `ruby Scripts/project.rb` using the maintenance gem `xcodeproj` 1.27.0. Review the project diff and build the shared Stash scheme. Run tests through SwiftPM.
- Check [the test matrix](Docs/QA.md) for opt-in performance checks and hardware coverage. Record missing permissions and devices with test results.

## Triage

| Priority | Examples | Release handling |
| --- | --- | --- |
| P0 | Unexpected upload, exposure of private data, history loss, failure to launch | Stop distribution and verify a fix with a regression test. |
| P1 | Reproducible crash, wrong paste destination, failed recording or export without recovery | Fix and confirm on the affected system before a stable release. |
| P2 | Important workflow has a workaround, localization or accessibility defect | Document impact and assign a follow-up milestone. |
| P3 | Cosmetic issue or enhancement | Evaluate with related feedback. |

Include the build and system version, user impact, minimal reproduction and verified recovery steps in triage notes. Keep sensitive data out of public reports.
