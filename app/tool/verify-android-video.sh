#!/usr/bin/env bash
set -euo pipefail
serial=${1:-emulator-5554}
if [[ "$serial" != emulator-* || $(adb -s "$serial" shell getprop ro.kernel.qemu | tr -d '\r') != 1 ]]; then
  echo 'Video regression requires a disposable Android emulator'
  exit 1
fi
cd "$(dirname "$0")/.."
output=build/verification/android-video
mkdir -p "$output/comparison"
package=com.example.smart_compressor
root=files/smartcompressor
set +e
timeout --signal=TERM --kill-after=30s 18m flutter test --no-uninstall integration_test/android_video_test.dart \
  -d "$serial" --reporter expanded \
  --dart-define=SC_COMPARE_ANDROID=true --dart-define=SC_COMPARE_CASE=ci \
  --dart-define=SC_COMPAT_QUEUE=true --dart-define=SC_COLOR_REVIEW=true \
  --dart-define=SC_COLOR_CASES_DIR=ci-video-cases 2>&1 | tee "$output/process.log"
status=${PIPESTATUS[0]}
set -e
if [[ $status -eq 0 ]]; then
  if ! (
    adb -s "$serial" exec-out run-as "$package" tar -cf - -C "$root/comparison-avd-review/ci" . |
      tar -xf - -C "$output/comparison" &&
    adb -s "$serial" exec-out run-as "$package" cat "$root/ci-video-cases/reports.json" > "$output/color-reports.json" &&
    python3 tool/verify_png_evidence.py "$output/comparison" 7
  ); then
    status=1
  fi
else
  timeout 15s adb -s "$serial" logcat -d -v threadtime Flutter:V flutter:V AndroidRuntime:E '*:S' > "$output/logcat.log" 2>&1 || true
fi
api=$(adb -s "$serial" shell getprop ro.build.version.sdk | tr -d '\r')
printf '{"exit_code":%s,"device":"Android API %s emulator","physical_device":false}\n' "$status" "$api" > "$output/result.json"
exit "$status"
