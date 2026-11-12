#!/usr/bin/env bash
set -euo pipefail
if [[ $(adb -s emulator-5554 shell getprop ro.kernel.qemu | tr -d '\r') != 1 ]]; then
  echo 'Readiness check is limited to the disposable emulator'
  exit 1
fi
# sys.boot_completed is insufficient if system_server restarted or crashed.
for attempt in $(seq 1 20); do
  if timeout 5s adb -s emulator-5554 shell cmd package path android 2>/dev/null | grep -q '^package:'; then
    echo 'Android package service is ready'
    exit 0
  fi
  sleep 2
done
echo 'Android package service did not become ready; no test was started'
exit 1
