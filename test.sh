#!/bin/bash
# Runs the tests in Tests/WallpaperRailTests. Needs Xcode installed, as build.sh does.
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
swift test "$@"
