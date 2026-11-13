#!/usr/bin/env bash
set -euo pipefail
serial=emulator-5554
if [[ $(adb -s "$serial" shell getprop ro.kernel.qemu | tr -d '\r') != 1 ]]; then
  echo 'Catalog CI requires a disposable emulator, never a personal device'
  exit 1
fi
cd "$(dirname "$0")/.."
output=build/verification/android-catalog
mkdir -p "$output/fixtures"
# Own synthetic JPEGs, with different comment lengths for sorting. Also add
# an unsupported PNG: it must never appear among selectable catalog rows.
python3 - "$output/fixtures" <<'PY'
import base64,pathlib,re,struct,sys,zlib
root=pathlib.Path(sys.argv[1])
jpeg=base64.b64decode(re.search(r'"([A-Za-z0-9+/=]+)"', pathlib.Path('integration_test/support/jpeg_fixture.dart').read_text()).group(1))
def chunk(kind,data):
    return struct.pack('>I',len(data))+kind+data+struct.pack('>I',zlib.crc32(kind+data)&0xffffffff)
for i in range(5):
    w,h=32+i*32,32+i*16
    raw=b''.join(b'\0'+bytes((x*7+y*3+i)%256 for x in range(w*3)) for y in range(h))
    png=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',w,h,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(raw))+chunk(b'IEND',b'')
    comment=bytes([i])*((i+1)*100)
    (root/f'sc_catalog_synthetic_{i}.jpg').write_bytes(jpeg[:2]+b'\xff\xfe'+struct.pack('>H',len(comment)+2)+comment+jpeg[2:])
    if i==0: (root/'sc_catalog_synthetic_unsupported.png').write_bytes(png)
PY
adb -s "$serial" shell mkdir -p /sdcard/Pictures/SmartCompressorCatalogTest
for file in "$output"/fixtures/*; do
  name=$(basename "$file")
  adb -s "$serial" push "$file" "/sdcard/Pictures/SmartCompressorCatalogTest/$name"
  adb -s "$serial" shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file:///sdcard/Pictures/SmartCompressorCatalogTest/$name"
done
package=com.example.smart_compressor
api=$(adb -s "$serial" shell getprop ro.build.version.sdk | tr -d '\r')
# Navigation smoke installed the same debuggable package. Only the ephemeral
# emulator receives grants; the product requests access by a user action.
if (( api >= 33 )); then
  adb -s "$serial" shell pm grant "$package" android.permission.READ_MEDIA_IMAGES
  adb -s "$serial" shell pm grant "$package" android.permission.READ_MEDIA_VIDEO
else
  adb -s "$serial" shell pm grant "$package" android.permission.READ_EXTERNAL_STORAGE
fi
# Scanning is asynchronous on software-emulated devices. Wait only for the
# five generated names, rather than racing the provider after a fixed sleep.
scanned=0
for attempt in $(seq 1 30); do
  rows=$(adb -s "$serial" shell "content query --uri content://media/external/file --projection _id --where \"_display_name LIKE 'sc_catalog_synthetic_%'\"" | tr -d '\r')
  scanned=$(printf '%s\n' "$rows" | grep -c '^Row:' || true)
  (( scanned >= 5 )) && break
  sleep 1
done
if (( scanned < 5 )); then
  echo 'Synthetic MediaStore fixtures did not become visible'
  exit 1
fi
set +e
bash tool/verify-android-ready.sh 2>&1 | tee "$output/device-readiness.log"
status=${PIPESTATUS[0]}
if [[ $status -eq 0 ]]; then
  timeout --signal=TERM --kill-after=30s 15m flutter test --no-uninstall integration_test/media_catalog_test.dart -d "$serial" --dart-define=SC_CATALOG_EMULATOR=true --dart-define=SC_CATALOG_ACCESS=full --dart-define=SC_CATALOG_EXPECT_MEDIA=true --reporter expanded 2>&1 | tee "$output/process.log"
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
while IFS= read -r path; do
  if [[ "$path" =~ ^/data/(user/0|data)/com\.example\.smart_compressor/[A-Za-z0-9_./-]+/android-catalog-evidence/[A-Za-z0-9_.-]+\.png$ ]]; then
    file=$(basename "$path")
    adb -s "$serial" exec-out run-as "$package" cat "$path" > "$output/$file" || status=1
    test -s "$output/$file" || status=1
  else
    echo 'Refusing unexpected catalog screenshot path'
    status=1
  fi
done < <(sed -n 's/.*ANDROID_CATALOG_SCREENSHOT //p' "$output/process.log" | tr -d '\r' | sort -u)
if [[ $status -eq 0 && $(find "$output" -maxdepth 1 -name '*.png' | wc -l) -ne 2 ]]; then
  echo 'Expected two native catalog screenshots'
  status=1
fi
if [[ $status -eq 0 ]]; then
  markers=$(sed -n 's/.*ANDROID_CATALOG_SCREENSHOT //p' "$output/process.log" | tr -d '\r' | sort -u | wc -l)
  if [[ $markers -ne 2 ]]; then
    echo 'Missing current-run screenshot markers'
    status=1
  fi
  python3 tool/verify_png_evidence.py "$output" 2 || status=1
fi
printf '{"exit_code":%s,"api":%s,"physical_device":false,"fixtures":"synthetic JPEG and unsupported PNG"}\n' "$status" "$api" > "$output/result.json"
exit "$status"
