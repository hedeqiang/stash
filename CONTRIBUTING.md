# Contributing

Use Swift 6 with the macOS 15 SDK or later. Keep changes focused and add regression tests for fixes.

```sh
Scripts/test.sh --no-parallel
node --test Sources/StashShare/Worker/worker.test.mjs
Scripts/build.sh
```

Run `Scripts/preview.sh` for local UI snapshots or `Scripts/demo-video.sh` to render the 30-second walkthrough from synthetic data. When adding or removing files under `Sources/`, regenerate the Xcode project using `ruby Scripts/project.rb` with the `xcodeproj` gem (1.27.0).

Use isolated stores and generated input in tests. Keep clipboard contents, personal recordings, credentials and signing keys out of commits and issues. Report security vulnerabilities privately.

[Translation plugins](Docs/PLUGINS.md) · [Share worker](Sources/StashShare/Worker/README.md) · [Release process](Docs/RELEASE.md)
