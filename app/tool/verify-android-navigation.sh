#!/usr/bin/env bash
set -euo pipefail
if [[ $(adb -s emulator-5554 shell getprop ro.kernel.qemu | tr -d '\r') != 1 ]]; then
  echo 'This CI script requires the disposable Android emulator'
  exit 1
fi
cd "$(dirname "$0")/.."
output=build/verification/android-navigation
mkdir -p "$output"
set +e
bash tool/verify-android-ready.sh 2>&1 | tee "$output/device-readiness.log"
status=${PIPESTATUS[0]}
if [[ $status -eq 0 ]]; then
  timeout --signal=TERM --kill-after=30s 15m flutter test --no-uninstall integration_test/android_navigation_test.dart -d emulator-5554 --reporter expanded 2>&1 | tee "$output/process.log"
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
# Read only the synthetic PNG paths explicitly emitted by this test. run-as
# accesses this debuggable app's own sandbox; no adb root or permission changes.
while IFS= read -r path; do
  if [[ "$path" =~ ^/data/(user/0|data)/com\.example\.smart_compressor/[A-Za-z0-9_./-]+/android-navigation-evidence/[A-Za-z0-9_.-]+\.png$ ]]; then
    file=$(basename "$path")
    adb -s emulator-5554 exec-out run-as com.example.smart_compressor cat "$path" > "$output/$file" || status=1
    test -s "$output/$file" || status=1
  else
    echo "Unexpected screenshot path; refusing extraction"
    status=1
  fi
done < <(sed -n 's/.*ANDROID_NAVIGATION_SCREENSHOT //p' "$output/process.log" | tr -d '\r' | sort -u)
if [[ $status -eq 0 && $(find "$output" -maxdepth 1 -name '*.png' | wc -l) -ne 8 ]]; then
  echo 'Expected eight synthetic navigation screenshots'
  status=1
fi
api=$(adb -s emulator-5554 shell getprop ro.build.version.sdk | tr -d '\r')
if [[ $status -eq 0 ]]; then
  markers=$(sed -n 's/.*ANDROID_NAVIGATION_SCREENSHOT //p' "$output/process.log" | tr -d '\r' | sort -u | wc -l)
  if [[ $markers -ne 8 ]]; then
    echo 'Missing current-run screenshot markers'
    status=1
  fi
  python3 tool/verify_png_evidence.py "$output" 8 || status=1
fi
printf '{"exit_code":%s,"device":"Android API %s emulator","physical_device":false}\n' "$status" "$api" > "$output/result.json"
exit "$status"
