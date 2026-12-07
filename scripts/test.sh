#!/bin/sh
# Compiles the app, then runs every test. Nothing is written to the built
# app, so it keeps its Accessibility grant.
set -eu
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
# The engine's sockets live here. A Unix socket's path is short, so not under $TMPDIR.
sockets="$(mktemp -d /tmp/listo-test.XXXXXX)"
trap 'rm -rf "$work" "$sockets"' EXIT
sources="$(find app -name '*.swift' | sort)"
compile() {
    swiftc -target "$(uname -m)-apple-macos13.0" -module-cache-path "${TMPDIR:-/tmp}/listo-module-cache" "$@"
}
compile $sources -o "$work/Listo"

# Each unit test is compiled with only the sources it exercises: "Test: source source ...".
unit() {
    test="$1"
    shift
    files=""
    for source in "$@"; do files="$files app/$source.swift"; done
    compile -parse-as-library $files "tests/swift/${test}Tests.swift" -o "$work/test"
    LISTO_LOG_DIR="$work/logs" "$work/test"
}
unit Spacing Paste Interface/MenuModel Problem Account
unit Focus Paste Interface/MenuModel Problem Account
unit Clipboard Paste Interface/MenuModel Problem Account
unit ClipboardBorrow Paste Interface/MenuModel Problem Account
unit InputChoice Input/AudioInput
unit MenuModel Interface/MenuModel Problem Account
unit PushToTalkHold Input/PushToTalkHold
unit ShortcutGate Input/ShortcutGate
unit SetupModel Interface/SetupModel Problem
unit Setup Setup/Relocation Setup/ClaudeFix Problem Engine/Log Engine/Environment Engine/Subprocess
unit Engine Engine/Voice Engine/Engine Engine/Environment Engine/Errors Engine/Session Engine/Tmux \
    Engine/Subprocess Engine/Channel Engine/Log Problem Account
unit Leak Engine/Voice Engine/Engine Engine/Environment Engine/Errors Engine/Session Engine/Tmux \
    Engine/Subprocess Engine/Channel Engine/Log Problem Account

# The engine end to end: the app's own executable, the tmux that ships with it, and a stand-in for
# Claude Code. The test and the stand-in are Python (macOS's /usr/bin/python3), which the build
# itself also uses: build-tmux.sh collects the licence notices with scripts/license-notices.py.
scripts/build-tmux.sh "$work/tmux"
LISTO_ENGINE="$work/Listo" LISTO_TMUX="$work/tmux" LISTO_LOG_DIR="$work/logs" LISTO_TMP="$sockets" \
    /usr/bin/python3 -B tests/engine/test_engine.py

# The app's side of an engine's life and death, with the same tmux and stand-in. The test is its
# own engine, as the app is.
compile -parse-as-library app/Helper.swift app/Problem.swift app/Account.swift app/Engine/*.swift \
    tests/swift/HelperTests.swift -o "$work/test"
LISTO_CLAUDE="$PWD/tests/engine/fake_claude.py" LISTO_LOGIN_ENV=0 LISTO_WORKSPACE="$work/workspace" \
    LISTO_TMUX="$work/tmux" LISTO_LOG_DIR="$work/logs" LISTO_TMP="$sockets" "$work/test"
