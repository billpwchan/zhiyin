#!/usr/bin/env bash
# The app's tests on a simulator: the unit tests, or walks through the whole app against a local server (server.py).
#   ios/tools/walk.sh unit
#   ios/tools/walk.sh testHere testPlayer …      walks from ZhiyinUITests/Walk.swift
# SIM="iPhone 17 Pro"  LANG_ARGS="-AppleLanguages (en) -AppleLocale en_US"  SHOTS=<folder for a picture of every step>
set -euo pipefail
cd "$(dirname "$0")/.."
SIM=${SIM:-iPhone 17 Pro}; SHOTS=${SHOTS:-$(mktemp -d)}; OUT=${OUT:-build}
xcodegen generate -q
xc() { xcodebuild -project Zhiyin.xcodeproj -scheme Zhiyin -destination "platform=iOS Simulator,name=$SIM" -derivedDataPath "$OUT" CODE_SIGNING_ALLOWED=NO "$@"; }
if [ "${1:-unit}" = unit ]; then xc -quiet -only-testing:ZhiyinTests test; echo "unit tests passed"; exit; fi

../.venv/bin/python tools/server.py & server=$!
trap 'kill $server 2>/dev/null' EXIT
until curl -fsS -o /dev/null http://localhost:8853/healthz 2>/dev/null; do kill -0 $server; sleep 0.3; done
only=(); for t in "$@"; do only+=("-only-testing:ZhiyinUITests/Walk/$t"); done
xc -quiet build-for-testing
TEST_RUNNER_ARGS=${LANG_ARGS:-} TEST_RUNNER_SHOTS=$SHOTS TEST_RUNNER_HANDED=$(../.venv/bin/python tools/server.py --handed) \
  xc "${only[@]}" test-without-building | grep -E "error:|Test Case.*(passed|failed)"
echo "pictures in $SHOTS"
