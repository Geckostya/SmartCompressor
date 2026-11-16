import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'sha256.dart';
import 'media_limits.dart';
import 'device_identity.dart';

const companionProtocolVersion = 1;
const _timeout = Duration(seconds: 20);
final _digest = RegExp(r'^[0-9a-f]{64}$');
final _token = RegExp(r'^[A-Za-z0-9_-]{43}$');

bool isCompanionLanAddress(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  final octets = address.rawAddress;
  return octets[0] == 10 ||
      (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31) ||
      (octets[0] == 192 && octets[1] == 168);
}

final class CompanionError implements Exception {
  const CompanionError(this.code, [this.status]);
  final String code;
  final int? status;

  @override
  String toString() => code;
}

/// Credentials to store using the phone's protected storage.
final class CompanionPeer {
  CompanionPeer(
    this.address,
    this.pin,
    this.token, {
    String computerName = 'Компьютер',
    String phoneName = 'Телефон',
  }) : computerName = readDeviceName(computerName, 'Компьютер'),
       phoneName = readDeviceName(phoneName, 'Телефон') {
    if (!_validAddress(address) ||
        !_digest.hasMatch(pin) ||
        !_token.hasMatch(token)) {
      throw const FormatException('Invalid companion credentials');
    }
  }

  factory CompanionPeer.fromJson(Map<String, dynamic> json) => CompanionPeer(
    Uri.parse(json['address'] as String),
    json['pin'] as String,
    json['token'] as String,
    computerName: readDeviceName(json['computerName'], 'Компьютер'),
    phoneName: readDeviceName(json['phoneName'], 'Телефон'),
  );

  final Uri address;
  final String pin;
  final String token;
  final String computerName;
  final String phoneName;
  String get pairingId => pairingIdentity(pin, Sha256.of(ascii.encode(token)));

  CompanionPeer withAddress(String authority) => CompanionPeer(
    Uri.parse('https://${authority.trim()}'),
    pin,
    token,
    computerName: computerName,
    phoneName: phoneName,
  );

  CompanionPeer withPhoneName(String name) => CompanionPeer(
    address,
    pin,
    token,
    computerName: computerName,
    phoneName: name,
  );

  Map<String, dynamic> toJson() => {
    'address': address.toString(),
    'pin': pin,
    'token': token,
    'computerName': computerName,
    'phoneName': phoneName,
  };

  static bool _validAddress(Uri uri) {
    final address = InternetAddress.tryParse(uri.host);
    return uri.scheme == 'https' &&
        address != null &&
        (address.isLoopback || isCompanionLanAddress(address)) &&
        uri.hasPort &&
        uri.port > 0 &&
        uri.port < 65536 &&
        uri.userInfo.isEmpty &&
        (uri.path.isEmpty || uri.path == '/') &&
        !uri.hasQuery &&
        !uri.hasFragment;
  }
}

final class CompanionInvitation {
  CompanionInvitation.parse(String text) {
    final value = text.trim();
    if (!value.startsWith('sc1.') || value.length > 1024) {
      throw const FormatException('Invalid companion invitation');
    }
    final data = jsonDecode(utf8.decode(base64Url.decode(value.substring(4))));
    if (data is! Map<String, dynamic> ||
        data['address'] is! String ||
        data['pin'] is! String ||
        data['code'] is! String ||
        !_token.hasMatch(data['code'] as String)) {
      throw const FormatException('Invalid companion invitation');
    }
    code = data['code'] as String;
    final random = Random.secure();
    final token = base64Url
        .encode(List<int>.generate(32, (_) => random.nextInt(256)))
        .replaceAll('=', '');
    peer = CompanionPeer(
      Uri.parse(data['address'] as String),
      data['pin'] as String,
      token,
      computerName: readDeviceName(data['computerName'], 'Компьютер'),
    );
  }

  late final String code;
  late final CompanionPeer peer;
}

/// The trust store starts empty. Only this exact address and certificate can
/// receive an invitation or bearer credential.
final class CompanionClient {
  CompanionClient(this.peer)
    : _http = HttpClient(context: SecurityContext(withTrustedRoots: false)) {
    _http.connectionTimeout = _timeout;
    _http.findProxy = (_) => 'DIRECT';
    _http.badCertificateCallback = (certificate, host, port) {
      if (host != peer.address.host ||
          port != peer.address.port ||
          Sha256.of(certificate.der) != peer.pin) {
        _certificateError = 'wrong_tls_pin';
        return false;
      }
      final now = DateTime.now();
      final valid =
          now.isAfter(certificate.startValidity) &&
          now.isBefore(certificate.endValidity);
      _certificateError = valid ? null : 'tls_certificate_time';
      return valid;
    };
  }

  final CompanionPeer peer;
  final HttpClient _http;
  String? _certificateError;

  void close() => _http.close(force: true);

  Future<void> pair(String code) async {
    final result = await _json(
      'POST',
      '/v1/pair',
      body: {'code': code, 'token': peer.token, 'phoneName': peer.phoneName},
      auth: false,
    );
    _checkVersion(result);
  }

  Future<Map<String, dynamic>> capabilities() async {
    final result = await _json('GET', '/v1/capabilities');
    _checkVersion(result);
    return result;
  }

  static void _checkVersion(Map<String, dynamic> reply) {
    if (reply['version'] is! int ||
        reply['version'] != companionProtocolVersion) {
      throw const CompanionError('protocol_version');
    }
  }

  static void checkInput(
    Map<String, dynamic> capabilities, {
    required String? mime,
    required String profile,
    required bool hasAudio,
    required int? bytes,
    String? videoCodec,
    String? audioCodec,
    int? videoTargetKbps,
  }) {
    if (videoTargetKbps != null && capabilities['videoTargetKbps'] != true) {
      throw const CompanionError('unsupported_video_target');
    }
    final media = capabilities['media'];
    final profiles = capabilities['profiles'];
    final metadata = capabilities['photoMetadata'];
    final maximum = capabilities['maxBytes'];
    final available = capabilities['available'];
    final reserve = capabilities['reserveBytes'] ?? 0;
    final quota = capabilities['quotaAvailable'];
    final aac = capabilities['aac'];
    final outputReserve = capabilities['outputReserveBytes'];
    final videoCodecs = capabilities['inputVideoCodecs'] ?? const ['video/avc'];
    final audioCodecs =
        capabilities['inputAudioCodecs'] ?? const ['audio/mp4a-latm'];
    if (media is! List ||
        profiles is! List ||
        metadata is! List ||
        maximum is! int ||
        maximum < 1 ||
        available is! int ||
        available < 0 ||
        reserve is! int ||
        reserve < 0 ||
        (quota != null && (quota is! int || quota < 0)) ||
        (aac != null && aac is! bool) ||
        videoCodecs is! List ||
        videoCodecs.any((value) => value is! String) ||
        audioCodecs is! List ||
        audioCodecs.any((value) => value is! String) ||
        (outputReserve != null &&
            (outputReserve is! int ||
                outputReserve < 1 ||
                outputReserve > maximum))) {
      throw const CompanionError('invalid_response');
    }
    if (!media.contains(mime) ||
        (mime == 'video/mp4' &&
            hasAudio &&
            audioCodec != null &&
            !audioCodecs.contains(audioCodec)) ||
        (mime == 'video/mp4' &&
            videoCodec != null &&
            !videoCodecs.contains(videoCodec)) ||
        (mime == 'video/mp4' && hasAudio && aac == false)) {
      throw const CompanionError('codec_unavailable');
    }
    if (!profiles.contains(profile) ||
        (mime == 'image/jpeg' && !metadata.contains('strip'))) {
      throw const CompanionError('unsupported_profile');
    }
    if (bytes == null || bytes < 1 || bytes > maximum) {
      throw const CompanionError('file_limit');
    }
    // Old companions reserve their advertised maximum. The newer additive
    // field estimates output space; encoding still checks live disk resources.
    final outputBudget = outputReserve is int
        ? max(bytes, outputReserve)
        : maximum;
    if (outputBudget > available ||
        reserve > available - outputBudget ||
        bytes > available - outputBudget - reserve) {
      throw const CompanionError('no_space');
    }
    if (quota is int && bytes > quota - outputBudget) {
      throw const CompanionError('companion_quota');
    }
  }

  static void checkJobIdentity(
    Map<String, dynamic> reply,
    String id,
    Map<String, dynamic> manifest,
  ) {
    if (reply['id'] == id) {
      // A cancellation recorded before the manifest has no media identity.
      if (reply['state'] == 'cancelled' && reply['bytes'] == 0) return;
      const fields = ['item', 'attempt', 'sha256', 'bytes', 'mime', 'profile'];
      if (fields.every((field) => reply[field] == manifest[field]) &&
          (!reply.containsKey('hasAudio') ||
              reply['hasAudio'] == manifest['hasAudio']) &&
          (manifest['videoTargetKbps'] == null ||
              reply['videoTargetKbps'] == manifest['videoTargetKbps'])) {
        return;
      }
    }
    throw const CompanionError('result_identity');
  }

  Future<Map<String, dynamic>> status(String id) =>
      _json('GET', '/v1/jobs/$id');

  Future<Map<String, dynamic>?> readyResult(String id) async {
    try {
      final job = await status(id);
      return const {'ready', 'delivered'}.contains(job['state']) ? job : null;
    } on CompanionError catch (failure) {
      if (failure.code == 'unknown_job' && failure.status == 404) return null;
      rethrow;
    }
  }

  Future<Map<String, dynamic>> prepare(
    String id,
    Map<String, dynamic> manifest,
  ) => _json('PUT', '/v1/jobs/$id', body: manifest);

  Future<Map<String, dynamic>> cancel(String id) =>
      _json('PUT', '/v1/jobs/$id/cancel');

  Future<Map<String, dynamic>> receipt(
    String id,
    Map<String, dynamic> record,
  ) => _json('PUT', '/v1/jobs/$id/receipt', body: record);

  Future<Map<String, dynamic>> upload(
    String id,
    File input,
    int length, {
    void Function(int, int)? onProgress,
  }) async {
    final request = await _open('PUT', '/v1/jobs/$id/input');
    request.contentLength = length;
    request.headers.contentType = ContentType.binary;
    try {
      // A progressing upload has no total wall-clock deadline. An independent
      // watchdog also covers socket backpressure (a paused stream's own timeout
      // would stop counting while the socket is stalled).
      Timer? idle;
      void progress() {
        idle?.cancel();
        idle = Timer(
          _timeout,
          () => request.abort(const CompanionError('transfer_timeout')),
        );
      }

      var sent = 0;
      progress();
      try {
        await request.addStream(
          input.openRead().map((chunk) {
            progress();
            sent += chunk.length;
            onProgress?.call(sent, length);
            return chunk;
          }),
        );
      } finally {
        idle?.cancel();
      }
      return await _reply(await request.close().timeout(_timeout));
    } catch (_) {
      request.abort();
      rethrow;
    }
  }

  /// Writes a caller-owned scratch path. The caller may commit the verified
  /// file only after this method returns and its media validator accepts it.
  Future<void> download(
    String id,
    File scratch,
    int length,
    String expectedHash, {
    bool verifyStoredResult = false,
    void Function(int, int)? onProgress,
  }) async {
    if (length < 1 ||
        length > maxMediaBytes ||
        !_digest.hasMatch(expectedHash)) {
      throw const CompanionError('invalid_result');
    }
    final request = await _open(
      'GET',
      '/v1/jobs/$id/result',
      query: verifyStoredResult ? {'verify': '1'} : null,
    );
    var created = false;
    try {
      final response = verifyStoredResult
          ? await _closeWhileVerifying(request, id)
          : await request.close().timeout(_timeout);
      if (response.statusCode != 200) {
        await _reply(response);
        throw const CompanionError('invalid_result');
      }
      if (response.contentLength != length) {
        throw const CompanionError('result_length');
      }
      await scratch.create(exclusive: true);
      created = true;
      final sink = await scratch.open(mode: FileMode.write);
      final hash = Sha256();
      // Coalesce TLS fragments into bounded writes to the work file.
      final buffer = Uint8List(128 * 1024);
      var buffered = 0;
      var received = 0;
      try {
        await for (final chunk in response.timeout(_timeout)) {
          received += chunk.length;
          onProgress?.call(received, length);
          if (received > length) throw const CompanionError('result_length');
          hash.add(chunk);
          var offset = 0;
          while (offset < chunk.length) {
            final count = min(buffer.length - buffered, chunk.length - offset);
            buffer.setRange(buffered, buffered + count, chunk, offset);
            buffered += count;
            offset += count;
            if (buffered == buffer.length) {
              await sink.writeFrom(buffer);
              buffered = 0;
            }
          }
        }
        if (received != length || hash.close() != expectedHash) {
          throw const CompanionError('result_mismatch');
        }
        if (buffered != 0) await sink.writeFrom(buffer, 0, buffered);
        await sink.flush();
      } finally {
        await sink.close();
      }
    } catch (_) {
      request.abort();
      if (created) {
        try {
          await scratch.delete();
        } on FileSystemException {
          // A missing or unavailable volume must not replace the original error.
        }
      }
      rethrow;
    }
  }

  Future<HttpClientResponse> _closeWhileVerifying(
    HttpClientRequest request,
    String id,
  ) async {
    Timer? idle;
    var active = true;
    var polling = false;
    int? previous;
    void advance() {
      idle?.cancel();
      idle = Timer(
        const Duration(minutes: 2),
        () => request.abort(const CompanionError('transfer_timeout')),
      );
    }

    advance();
    final poll = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (polling || !active) return;
      polling = true;
      try {
        final value = (await status(id))['verificationBytes'];
        if (active && value is int && (previous == null || value > previous!)) {
          previous = value;
          advance();
        }
      } on Object {
        // An unreachable peer never extends the progress watchdog.
      } finally {
        polling = false;
      }
    });
    try {
      return await request.close();
    } finally {
      active = false;
      poll.cancel();
      idle?.cancel();
    }
  }

  Future<HttpClientRequest> _open(
    String method,
    String path, {
    bool auth = true,
    Map<String, String>? query,
  }) async {
    _certificateError = null;
    final HttpClientRequest request;
    try {
      request = await _http
          .openUrl(
            method,
            peer.address.replace(path: path, queryParameters: query),
          )
          .timeout(_timeout);
    } on HandshakeException {
      if (_certificateError case final code?) throw CompanionError(code);
      rethrow;
    }
    request.followRedirects = false;
    if (auth) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${peer.token}',
      );
    }
    return request;
  }

  Future<Map<String, dynamic>> _json(
    String method,
    String path, {
    Map<String, dynamic>? body,
    bool auth = true,
  }) async {
    final request = await _open(method, path, auth: auth);
    if (body != null) {
      final bytes = utf8.encode(jsonEncode(body));
      request.headers.contentType = ContentType.json;
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    try {
      return await _reply(await request.close().timeout(_timeout));
    } catch (_) {
      request.abort();
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _reply(HttpClientResponse response) async {
    final bytes = <int>[];
    await for (final chunk in response.timeout(_timeout)) {
      bytes.addAll(chunk);
      if (bytes.length > 8192) throw const CompanionError('invalid_response');
    }
    final Object? data;
    try {
      data = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw CompanionError('invalid_response', response.statusCode);
    }
    if (data is! Map<String, dynamic>) {
      throw const CompanionError('invalid_response');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw CompanionError(
        data['error'] as String? ?? 'request_failed',
        response.statusCode,
      );
    }
    return data;
  }
}
