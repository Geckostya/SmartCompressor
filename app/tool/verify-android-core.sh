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
bash tool/verify-android-ready.sh 2>&1 | tee "$output/device-readiness.log"
status=${PIPESTATUS[0]}
if [[ $status -eq 0 ]]; then
  timeout --signal=TERM --kill-after=30s 20m flutter test --no-uninstall integration_test/acceptance_test.dart -d emulator-5554 --reporter expanded 2>&1 | tee "$output/process.log"
  status=${PIPESTATUS[0]}
fi
set -e
if [[ $status -ne 0 ]]; then
  # Disposable emulator only. Capture app/runtime startup diagnostics without
  # changing renderer, device security, permissions, or test assertions.
  timeout 15s adb -s emulator-5554 logcat -d -v threadtime Flutter:V flutter:V AndroidRuntime:E ActivityManager:I SystemServer:E libc:F '*:S' > "$output/logcat.log" 2>&1 || true
  timeout 15s adb -s emulator-5554 logcat -b crash -d > "$output/crash.log" 2>&1 || true
  timeout 15s adb -s emulator-5554 shell service list > "$output/services.log" 2>&1 || true
  timeout 15s adb -s emulator-5554 shell dumpsys meminfo com.example.smart_compressor > "$output/meminfo.log" 2>&1 || true
fi
api=$(adb -s emulator-5554 shell getprop ro.build.version.sdk | tr -d '\r')
printf '{"exit_code":%s,"device":"Android API %s emulator","cold_prepare":false,"physical_device":false}\n' "$status" "$api" > "$output/result.json"
exit "$status"
