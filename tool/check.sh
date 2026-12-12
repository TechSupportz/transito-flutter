#!/usr/bin/env bash
# The done-gate for Dart changes: formatting, analysis, generated code freshness, tests.
# Uses the Flutter version pinned in .fvmrc via fvm.
set -euo pipefail
cd "$(dirname "$0")/.."

git ls-files -co --exclude-standard '*.dart' | grep -v '\.g\.dart$' \
	| xargs fvm dart format --output=none --set-exit-if-changed
fvm flutter analyze

# .g.dart files must match their annotated sources (never hand-edit them).
before=$(git ls-files -co --exclude-standard '*.g.dart' | xargs shasum)
fvm dart run build_runner build --delete-conflicting-outputs >/dev/null
after=$(git ls-files -co --exclude-standard '*.g.dart' | xargs shasum)
if [ "$before" != "$after" ]; then
	echo "Generated .g.dart files were stale or hand-edited; build_runner regenerated them. Review and keep the regenerated output." >&2
	exit 1
fi

fvm flutter test
