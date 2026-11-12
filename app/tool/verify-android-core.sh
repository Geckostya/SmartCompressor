#!/usr/bin/env bash
set -euo pipefail
if [[ $(adb -s emulator-5554 shell getprop ro.kernel.qemu | tr -d '\r') != 1 ]]; then
  echo 'This CI script requires the disposable Android emulator'
  exit 1
fi
cd "$(dirname "$0")/.."
output=build/verification/android-core
mkdir -p "$output"
set +e
# Fixtures create synthetic media in a disposable emulator. Cold preparation
# stays disabled; no user media or physical-device acceptance is implied.
timeout --signal=TERM --kill-after=30s 20m flutter test integration_test/acceptance_test.dart -d emulator-5554 --reporter expanded 2>&1 | tee "$output/process.log"
status=${PIPESTATUS[0]}
set -e
api=$(adb -s emulator-5554 shell getprop ro.build.version.sdk | tr -d '\r')
printf '{"exit_code":%s,"device":"Android API %s emulator","cold_prepare":false,"physical_device":false}\n' "$status" "$api" > "$output/result.json"
exit "$status"
