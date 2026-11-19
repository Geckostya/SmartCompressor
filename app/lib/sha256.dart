import 'dart:typed_data';

/// Streaming SHA-256 (FIPS 180-4) for TLS pins and file integrity.
final class Sha256 {
  static const _mask = 0xffffffff;
  static const _rounds = [
    0x428a2f98,
    0x71374491,
    0xb5c0fbcf,
    0xe9b5dba5,
    0x3956c25b,
    0x59f111f1,
    0x923f82a4,
    0xab1c5ed5,
    0xd807aa98,
    0x12835b01,
    0x243185be,
    0x550c7dc3,
    0x72be5d74,
    0x80deb1fe,
    0x9bdc06a7,
    0xc19bf174,
    0xe49b69c1,
    0xefbe4786,
    0x0fc19dc6,
    0x240ca1cc,
    0x2de92c6f,
    0x4a7484aa,
    0x5cb0a9dc,
    0x76f988da,
    0x983e5152,
    0xa831c66d,
    0xb00327c8,
    0xbf597fc7,
    0xc6e00bf3,
    0xd5a79147,
    0x06ca6351,
    0x14292967,
    0x27b70a85,
    0x2e1b2138,
    0x4d2c6dfc,
    0x53380d13,
    0x650a7354,
    0x766a0abb,
    0x81c2c92e,
    0x92722c85,
    0xa2bfe8a1,
    0xa81a664b,
    0xc24b8b70,
    0xc76c51a3,
    0xd192e819,
    0xd6990624,
    0xf40e3585,
    0x106aa070,
    0x19a4c116,
    0x1e376c08,
    0x2748774c,
    0x34b0bcb5,
    0x391c0cb3,
    0x4ed8aa4a,
    0x5b9cca4f,
    0x682e6ff3,
    0x748f82ee,
    0x78a5636f,
    0x84c87814,
    0x8cc70208,
    0x90befffa,
    0xa4506ceb,
    0xbef9a3f7,
    0xc67178f2,
  ];

  final _state = Uint32List.fromList([
    0x6a09e667,
    0xbb67ae85,
    0x3c6ef372,
    0xa54ff53a,
    0x510e527f,
    0x9b05688c,
    0x1f83d9ab,
    0x5be0cd19,
  ]);
  final _words = Uint32List(64);
  final _tail = Uint8List(64);
  int _length = 0;
  int _pending = 0;
  String? _hex;

  static String of(List<int> bytes) => (Sha256()..add(bytes)).close();

  /// Digest of the bytes seen so far, leaving this stream open for appends.
  String snapshot() {
    if (_hex case final digest?) return digest;
    final copy = Sha256()
      .._length = _length
      .._pending = _pending;
    copy._state.setAll(0, _state);
    copy._tail.setAll(0, _tail);
    return copy.close();
  }

  void add(List<int> bytes) {
    if (_hex != null) throw StateError('Hash is finalized');
    _length += bytes.length;
    var offset = 0;
    if (_pending != 0) {
      final count = bytes.length.clamp(0, 64 - _pending);
      _tail.setRange(_pending, _pending + count, bytes);
      _pending += count;
      offset = count;
      if (_pending < 64) return;
      _block(_tail, 0);
      _pending = 0;
    }
    while (offset + 64 <= bytes.length) {
      _block(bytes, offset);
      offset += 64;
    }
    _pending = bytes.length - offset;
    _tail.setRange(0, _pending, bytes, offset);
  }

  String close() {
    if (_hex case final digest?) return digest;
    _tail[_pending++] = 0x80;
    if (_pending > 56) {
      _tail.fillRange(_pending, 64, 0);
      _block(_tail, 0);
      _pending = 0;
    }
    _tail.fillRange(_pending, 56, 0);
    ByteData.sublistView(_tail).setUint64(56, _length * 8);
    _block(_tail, 0);
    return _hex = _state
        .map((value) => value.toRadixString(16).padLeft(8, '0'))
        .join();
  }

  static int _ror(int word, int bits) =>
      (word >>> bits) | ((word << (32 - bits)) & _mask);

  void _block(List<int> bytes, int offset) {
    final w = _words;
    for (var i = 0; i < 16; i++) {
      final j = offset + i * 4;
      w[i] =
          (bytes[j] << 24) |
          (bytes[j + 1] << 16) |
          (bytes[j + 2] << 8) |
          bytes[j + 3];
    }
    for (var i = 16; i < 64; i++) {
      final x = w[i - 15];
      final y = w[i - 2];
      final s0 = _ror(x, 7) ^ _ror(x, 18) ^ (x >>> 3);
      final s1 = _ror(y, 17) ^ _ror(y, 19) ^ (y >>> 10);
      w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    var a = _state[0], b = _state[1], c = _state[2], d = _state[3];
    var e = _state[4], f = _state[5], g = _state[6], h = _state[7];
    for (var i = 0; i < 64; i++) {
      final s1 = _ror(e, 6) ^ _ror(e, 11) ^ _ror(e, 25);
      final choose = (e & f) ^ (~e & g);
      final t1 = h + s1 + choose + _rounds[i] + w[i];
      final s0 = _ror(a, 2) ^ _ror(a, 13) ^ _ror(a, 22);
      final majority = (a & b) ^ (a & c) ^ (b & c);
      h = g;
      g = f;
      f = e;
      e = (d + t1) & _mask;
      d = c;
      c = b;
      b = a;
      a = (t1 + s0 + majority) & _mask;
    }
    _state[0] += a;
    _state[1] += b;
    _state[2] += c;
    _state[3] += d;
    _state[4] += e;
    _state[5] += f;
    _state[6] += g;
    _state[7] += h;
  }
}
