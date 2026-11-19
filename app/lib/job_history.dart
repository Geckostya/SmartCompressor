import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// The final unterminated record may be a torn write.
Stream<Uint8List> completeJournalRecords(File file, int length) async* {
  if (length == 0) return;
  final record = BytesBuilder(copy: false);
  await for (final chunk in file.openRead(0, length)) {
    var start = 0;
    var newline = chunk.indexOf(10);
    while (newline != -1) {
      record.add(chunk.sublist(start, newline + 1));
      yield record.takeBytes();
      start = newline + 1;
      newline = chunk.indexOf(10, start);
    }
    if (start < chunk.length) record.add(chunk.sublist(start));
  }
}

final _jobId = RegExp(r'^[a-f0-9]{32}$');

String? _identifier(Object? value) =>
    value is String && value.length == 32 && _jobId.hasMatch(value)
    ? value
    : null;

Iterable<String> historyIds(Object? value) =>
    value is List ? value.map(_identifier).whereType<String>() : const [];

const _phases = {
  'checking',
  'ready',
  'queued',
  'encoding',
  'sending',
  'onComputer',
  'receiving',
  'waiting',
  'cancelPending',
  'review',
  'publishing',
  'saved',
  'skipped',
  'failed',
  'cancelled',
  'awaiting_input',
  'storage_wait',
  'delivered',
};

const _reasons = {
  'access',
  'already_delivered',
  'background_stopped',
  'background_timeout',
  'busy',
  'cancelled',
  'cancel_unconfirmed',
  'codec_unavailable',
  'companion_quota',
  'connection',
  'duration_limit',
  'destination_unavailable',
  'invalid_destination',
  'file_limit',
  'image_limit',
  'input_missing',
  'input_mismatch',
  'invalid_encoding_profile',
  'invalid_manifest',
  'invalid_media',
  'invalid_response',
  'invalid_result',
  'io',
  'job_cancelled',
  'legacy_error',
  'manifest_conflict',
  'media_failed',
  'metadata_access',
  'metadata_changed',
  'metadata_unsupported',
  'working_copy_required',
  'file_in_use',
  'unsupported_video_target',
  'new_jobs_paused',
  'no_space',
  'other_error',
  'output_changed',
  'output_missing',
  'output_unavailable',
  'protocol_version',
  'publication_conflict',
  'publication_invalid',
  'publish_failed',
  'receipt_mismatch',
  'receipt_unconfirmed',
  'remote_state',
  'resource_limit',
  'result_cleared',
  'result_corrupt',
  'result_identity',
  'result_length',
  'result_mismatch',
  'result_missing',
  'result_unavailable',
  'saved_copy_missing',
  'source_changed',
  'source_mismatch',
  'source_missing',
  'storage_error',
  'storage_unavailable',
  'tls_certificate_time',
  'transfer_timeout',
  'type_mismatch',
  'unauthorized',
  'unsupported_audio',
  'unsupported_hdr',
  'unsupported_jpeg',
  'unsupported_media',
  'unsupported_profile',
  'unsupported_tracks',
  'unsupported_video',
  'video_frame_loss',
  'local_video_size_unsupported',
  'local_video_aspect_unsupported',
  'video_aspect_changed',
  'video_audio_changed',
  'hdr_conversion_unavailable',
  'local_video_color_unsupported',
  'video_color_changed',
  'windows_codec',
  'worker_failed',
  'worker_limits_unavailable',
  'worker_stalled',
  'worker_unavailable',
  'worker_stopped',
  'wrong_peer',
  'wrong_tls_pin',
};

String diagnosticReason(Object? value) =>
    value is String && _reasons.contains(value) ? value : 'other_error';

/// A complete Android journal line holds either a single item or a batch.
Iterable<Map<String, Object?>> androidJournalItems(Map<String, Object?> entry) {
  if (entry.containsKey('hiddenHistory') ||
      entry.containsKey('restoredHistory')) {
    return const [];
  }
  final batch = entry['items'];
  if (batch == null) return [entry];
  return (batch as List).cast<Map<String, Object?>>();
}

/// A new allowlisted representation. Never serializes an original journal row.
final class DiagnosticReport {
  DiagnosticReport._(this.json, this.eventCount);

  final String json;
  final int eventCount;

  factory DiagnosticReport.fromJournal(
    Iterable<String> lines, {
    required bool companion,
    required Set<String> hidden,
  }) {
    final events = <Map<String, Object>>[];
    for (final line in lines) {
      _addEvents(events, line, companion, hidden);
    }
    return _encode(events, companion);
  }

  static Future<DiagnosticReport> fromJournalFile(
    File file,
    int length, {
    required bool companion,
    required Set<String> hidden,
  }) async {
    final events = <Map<String, Object>>[];
    await for (final record in completeJournalRecords(file, length)) {
      _addEvents(events, utf8.decode(record), companion, hidden);
    }
    return _encode(events, companion);
  }

  static void _addEvents(
    List<Map<String, Object>> events,
    String line,
    bool companion,
    Set<String> hidden,
  ) {
    final entry = jsonDecode(line);
    if (entry is! Map<String, dynamic>) return;
    final Iterable<Object?> rows = companion
        ? [entry['job']]
        : androidJournalItems(entry);
    for (final row in rows) {
      if (row is! Map<String, dynamic>) continue;
      final id = _identifier(row['id']);
      final phase = row[companion ? 'state' : 'phase'];
      if (id == null || hidden.contains(id) || !_phases.contains(phase)) {
        continue;
      }
      final item = companion ? _identifier(row['item']) : id;
      final attempt = _identifier(row['attempt']) ?? (companion ? id : null);
      final reason = companion ? row['error'] : row['errorCode'];
      events.add({
        'sequence': events.length + 1,
        if (companion) 'job': id,
        'item': ?item,
        'attempt': ?attempt,
        'phase': phase as String,
        'route': companion || row['peerKey'] != null ? 'computer' : 'phone',
        if (reason != null)
          'reason': diagnosticReason(reason)
        else if (!companion && row['error'] != null)
          'reason': 'legacy_error',
        if (row['receiptPending'] == true) 'receiptPending': true,
        if (row['remoteReady'] == true) 'remoteReady': true,
        if (row['resultCleared'] == true) 'resultCleared': true,
      });
    }
  }

  static DiagnosticReport _encode(
    List<Map<String, Object>> events,
    bool companion,
  ) {
    return DiagnosticReport._(
      const JsonEncoder.withIndent('  ').convert({
        'schema': 1,
        'node': companion ? 'windows' : 'android',
        'events': events,
      }),
      events.length,
    );
  }
}
