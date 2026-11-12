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
timeout --signal=TERM --kill-after=30s 10m flutter test integration_test/android_navigation_test.dart -d emulator-5554 --reporter expanded 2>&1 | tee "$output/process.log"
status=${PIPESTATUS[0]}
set -e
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
printf '{"exit_code":%s,"device":"Android API %s emulator","physical_device":false}\n' "$status" "$api" > "$output/result.json"
exit "$status"
