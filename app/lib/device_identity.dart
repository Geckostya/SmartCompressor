import 'dart:convert';

import 'sha256.dart';

bool isDeviceName(Object? value) =>
    value is String &&
    value.trim().isNotEmpty &&
    value.runes.length <= 64 &&
    !RegExp(r'[\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]')
        .hasMatch(value);

String readDeviceName(Object? value, String fallback) {
  if (value == null) return fallback;
  if (!isDeviceName(value)) throw const FormatException('Invalid device name');
  return (value as String).trim();
}

/// Public comparison value, never a bearer credential.
String pairingIdentity(String certificateDigest, String credentialDigest) =>
    Sha256.of(
      utf8.encode(
        'SmartCompressor pairing v1\n$certificateDigest\n$credentialDigest',
      ),
    );

String formatIdentity(String digest) =>
    RegExp('.{1,4}')
        .allMatches(digest.toUpperCase())
        .map((m) => m[0])
        .join(' ');
