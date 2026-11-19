import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/companion_client.dart';
import 'package:smart_compressor/companion_server.dart';
import 'package:smart_compressor/device_identity.dart';
import 'package:smart_compressor/sha256.dart';

void main() {
  final pin = 'a' * 64, token = 'b' * 43;

  test('legacy credentials survive name migration and an endpoint change retains identity', () {
    final legacy = {
      'address': 'https://192.168.1.5:43851',
      'pin': pin,
      'token': token,
    };
    final old = CompanionPeer.fromJson(legacy);
    expect(old.computerName, 'Компьютер');
    expect(old.phoneName, 'Телефон');
    final named = CompanionPeer(
      old.address,
      pin,
      token,
      computerName: 'Мой ПК',
      phoneName: 'Мой телефон',
    );
    final moved = CompanionPeer.fromJson(named.toJson())
        .withAddress('192.168.1.8:43851');
    expect(moved.computerName, 'Мой ПК');
    expect(moved.phoneName, 'Мой телефон');
    expect(moved.pairingId, named.pairingId);
    expect(moved.token, token);
    expect(moved.pin, pin);
    expect(
      moved.pairingId,
      pairingIdentity(pin, Sha256.of(ascii.encode(token))),
    );
  });

  test(
    'names reject controls, invisible direction changes and unbounded values',
    () {
      for (final name in [
        '',
        ' ',
        'a' * 65,
        'ПК\nдругой',
        '\u202eПодмена',
        42,
      ]) {
        expect(() => readDeviceName(name, 'Компьютер'), throwsFormatException);
      }
      expect(readDeviceName('  ПК Анны  ', 'Компьютер'), 'ПК Анны');
      expect(isDeviceName('📱' * 64), isTrue);
    },
  );

  test('named invitation is compatible with v1 and untrusted names cannot break display', () {
    String invite(Object? name) =>
        'sc1.${base64Url.encode(utf8.encode(jsonEncode({'address': 'https://192.168.1.5:43851', 'pin': pin, 'code': token, 'computerName': ?name})))}';
    expect(
      CompanionInvitation.parse(invite('Рабочий ПК')).peer.computerName,
      'Рабочий ПК',
    );
    expect(
      CompanionInvitation.parse(invite(null)).peer.computerName,
      'Компьютер',
    );
    expect(
      () => CompanionInvitation.parse(invite('ПК\nПодмена')),
      throwsFormatException,
    );
  });

  test('computer and phone names persist; revoked historical token cannot restore identity', () async {
    final root = Directory.systemTemp.createTempSync('sc-identity-test-');
    var server = CompanionServer(root: root, worker: '');
    try {
      await server.renameComputer('Рабочая станция');
      await server.close();
      File('${root.path}/journal.jsonl').writeAsStringSync(
        '${jsonEncode({'peer': 'c' * 64, 'phoneName': 'Телефон Анны'})}\n',
        mode: FileMode.append,
        flush: true,
      );
      server = CompanionServer(root: root, worker: '');
      await server.loadStorage();
      expect(server.computerName, 'Рабочая станция');
      expect(server.phoneName, 'Телефон Анны');
      await server.revoke();
      await server.close();
      File('${root.path}/journal.jsonl').writeAsStringSync(
        '${jsonEncode({'peer': 'c' * 64, 'phoneName': 'Подмена'})}\n',
        mode: FileMode.append,
        flush: true,
      );
      server = CompanionServer(root: root, worker: '');
      await server.loadStorage();
      expect(server.computerName, 'Рабочая станция');
      expect(server.paired, isFalse);
      expect(server.phoneName, isNull);
      expect(server.pairingId, isNull);
    } finally {
      await server.close();
      root.deleteSync(recursive: true);
    }
  });
}
