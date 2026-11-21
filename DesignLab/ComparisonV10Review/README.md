# SmartCompressor comparison and queue review v10

This source snapshot includes the previously unpublished queue, direct-access, metadata, trash/history, live ETA/device cache and media-viewer changes through v10. The standalone Android review APK was built from the verified working-tree checkpoint before this publication commit. `source-provenance.json` records all 81 changed source/test files retained in this commit, their build-time SHA-256 and canonical Git blobs. The two generated Windows Flutter plugin registration files are excluded from the commit; Flutter regenerates them from the pinned package graph. They are not Android build inputs.

## Build

Run `flutter pub get --enforce-lockfile`, then `flutter build apk --release --target-platform android-arm64 --build-number 10` from `app`. The pubspec default build number is overridden explicitly. Use the Flutter/Dart revisions recorded in the provenance file. The release build currently uses the existing local debug signing certificate. No keystore, local SDK path or credentials are published; another machine's default debug key produces a different signature.

APK: `SmartCompressor-comparison-v10-review-2026-11-16.apk`, 20,462,647 bytes, version 1.0.0 (10), arm64-v8a only, release/non-debuggable. SHA-256 `7f18463cc7a40b7b2a2ab41ef4b4750222c1313ac6f6fab1299d8de139e4226e`. Certificate SHA-256 `8254d3591e1cd4431b2f6e0f8a709a09c2ddd8be92a1f873f4344f5d4ef6302b`, unchanged from v9. This is a test build.

## Validation available before publication

- Locked dependencies, formatting and analyzer clean; 271 Dart tests passed.
- Android API29 real decoders: five geometry scenarios, 93 captured states, maximum change of all seven control/stage rectangles 0 dp across pinch/button zoom, pan, version toggles, long time values and playback. Two additional photo/video/recovery scenarios and two saved-card/history scenarios passed at 100%/200% text.
- Windows: three strict geometry and five layout scenarios passed, including wide side-by-side and 200% text. Twenty app JVM tests have retained successful results; the final task was UP-TO-DATE, not a fresh execution of their bodies.
- Approved local PNG was opened and hash-verified, then compared with a genuine Android screenshot at equal app-content scale. Remaining intentional/minor differences: flat chevrons, zoom group +6 dp for touch targets, icon/font raster details, synthetic media and OS insets. v9 saved-card/history source is preserved.
- A combined desktop runner was stopped after its successful UI suites during redundant Flutter debug compilation for JVM tests; the focused app JVM task succeeded with Dart/assets build tasks excluded. An earlier screenshot-host test timed out awaiting human ACK; the inspected/ACKed repeat passed. These interrupted harness runs are not counted as passes.

No full TalkBack audit, all-OEM decoder claim, exact video-frame comparison across different GOPs, Android14 permissions/trash audit or complete remote-PC workflow is established by this UI review. The v10 visual change does not weaken HDR/color/integrity checks. Phone validation is separate and is not claimed by the emulator screenshots. Exact-commit CI starts on PR update and must be reported independently; earlier CI does not validate this binary.

All embedded media test patterns are synthetic. No user media, private screenshots, raw device logs, GPS values, APKs or signing keys are committed here. The APK is distributed only as the prerelease asset.
