# Transito Flutter

Flutter app (Provider + `ChangeNotifier`, Firebase). Run every Flutter/Dart command through `fvm` (version pinned in `.fvmrc`). A Dart change is done when `tool/check.sh` passes (format, analyze, generated-code freshness, tests including `test/conventions_test.dart`).

Use the domain terms in `CONTEXT.md`. Before changing Favourite aliases, favourite card expansion, timing row counts, Firestore user access, or bus distance, read the matching record in `docs/adr/`.

## Judgment the checks can't make

- Add tests for substantial data processing, algorithms, or regressions; verify routine UI with widget previews and hot reload.
- Layout changes: check phone and tablet. Navigation changes: check Material and iOS Liquid Glass (`CommonProvider.supportsLiquidGlass`).
- LTA, NUS, and Transito server calls report to `AlertsProvider` (`reportSuccess` / `reportFailure`); dependency failures surface in the Nearby alert inbox, not per-call snackbars (why: `../transito-server/docs/adr/0001-detect-outages-per-device.md`).

## Boundaries

- Releases run only when asked in the current task, stating the command first: `bundle exec fastlane release` (needs notes from the `release-notes` skill) or `shorebird patch` (run `tool/check.sh` first).
- Keep `lib/models/secret.dart` and `fastlane/.env` values out of output, logs, and commits.
- **Commits**: show the staged diff and a message from the `emoji-git-commit` skill, then wait for approval. The `commit-msg` hook only checks the format.

## Dev stack

Server (`8080`) and Firebase emulators run in tmux session `transito` (start with `fish ~/Developer/Transito/dev-env.fish`). `fvm flutter run` is yours; reuse an existing session on the target device. To seed emulators from a production user, see `tool/README.md`.
