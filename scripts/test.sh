#!/bin/sh
# Runs the Swift Testing suite with code coverage and prints a per-file report for Sources/.
# Works with Command Line Tools only: Swift Testing ships there but isn't on the default search paths.
set -eu
cd "$(dirname "$0")/.."

DEV="$(xcode-select -p)"
FRAMEWORKS="$DEV/Library/Developer/Frameworks"
LIBS="$DEV/Library/Developer/usr/lib"
FLAGS=""
if [ -d "$FRAMEWORKS/Testing.framework" ]; then
    FLAGS="-Xswiftc -F -Xswiftc $FRAMEWORKS -Xlinker -F -Xlinker $FRAMEWORKS -Xlinker -rpath -Xlinker $FRAMEWORKS -Xlinker -rpath -Xlinker $LIBS"
fi

# shellcheck disable=SC2086
swift test --enable-code-coverage $FLAGS "$@"

BIN="$(swift build --show-bin-path)"
PROFDATA="$BIN/codecov/default.profdata"
TEST_BINARY="$BIN/RetroampPackageTests.xctest/Contents/MacOS/RetroampPackageTests"

# Every file in Sources/ is reported; nothing is excluded.
xcrun llvm-cov report "$TEST_BINARY" -instr-profile "$PROFDATA" \
    -ignore-filename-regex='(\.build|Tests)/' Sources
