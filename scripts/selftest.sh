#!/bin/sh
# Builds a separate copy of the app with a self-test compiled in and runs it against the real
# Claude Code on this Mac: the engine, the bundled tmux and the app's own capture path, with no
# keyboard tap, no paste and no permission prompt. It has its own bundle identifier, so an
# installed Listo is not disturbed. Extra arguments are VAR=value settings for the run, such as
# LISTO_CLAUDE=/nonexistent to see how a missing Claude Code is reported.
#
# Usage: scripts/selftest.sh [arm64|x86_64] [VAR=value ...]
set -eu
cd "$(dirname "$0")/.."
arch="$(uname -m)"
case "${1:-}" in arm64|x86_64) arch="$1"; shift ;; esac
app="$PWD/.build/selftest/Listo.app"
LISTO_APP="$app" LISTO_BUNDLE_ID=local.listo.selftest LISTO_SWIFT_FLAGS="-D SELFTEST" scripts/build.sh >/dev/null
# Started the way Finder starts an app: a bare environment, with no shell behind it.
exec env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="${TMPDIR:-/tmp}" \
    "$@" arch "-$arch" "$app/Contents/MacOS/Listo"
