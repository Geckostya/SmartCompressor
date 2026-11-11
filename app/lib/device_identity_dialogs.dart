import 'package:flutter/material.dart';

import 'device_identity.dart';

class DeviceIdentityDetails extends StatelessWidget {
  const DeviceIdentityDetails({
    super.key,
    required this.computerName,
    this.phoneName,
    this.address,
    this.certificateDigest,
    this.pairingId,
  });
  final String computerName;
  final String? phoneName;
  final String? address;
  final String? certificateDigest;
  final String? pairingId;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(computerName, style: Theme.of(context).textTheme.titleMedium),
      if (address != null) Text(address!),
      if (phoneName != null) Text('Телефон: ${phoneName!}'),
      if (certificateDigest != null) ...[
        const SizedBox(height: 8),
        const Text('Отпечаток ПК'),
        SelectableText(formatIdentity(certificateDigest!)),
      ],
      if (pairingId != null) ...[
        const SizedBox(height: 8),
        const Text('Код сопряжения'),
        SelectableText(formatIdentity(pairingId!)),
      ],
    ],
  );
}

Future<String?> editDeviceName(
  BuildContext context, {
  required String title,
  required String initial,
}) async {
  var name = initial;
  final form = GlobalKey<FormState>();
  return await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(title),
      content: Form(
        key: form,
        child: TextFormField(
          initialValue: initial,
          onChanged: (text) => name = text,
          autofocus: true,
          maxLength: 64,
          decoration: const InputDecoration(labelText: 'Имя устройства'),
          validator: (text) => isDeviceName(text)
              ? null
              : 'Введите имя до 64 символов без переносов строк.',
          onFieldSubmitted: (_) {
            if (form.currentState!.validate()) {
              Navigator.pop(context, name.trim());
            }
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Назад'),
        ),
        FilledButton(
          onPressed: () {
            if (form.currentState!.validate()) {
              Navigator.pop(context, name.trim());
            }
          },
          child: const Text('Сохранить имя'),
        ),
      ],
    ),
  );
}

Future<bool> confirmComputerIdentity(
  BuildContext context, {
  required String computerName,
  required String address,
  required String certificateDigest,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Проверить компьютер'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DeviceIdentityDetails(
              computerName: computerName,
              address: address,
              certificateDigest: certificateDigest,
            ),
            const SizedBox(height: 18),
            const Text(
              'Сравните весь отпечаток со строкой в спутнике на вашем ПК. '
              'Имя можно повторить на другом устройстве; доверие связано с отпечатком. '
              'Если он не совпадает, вернитесь и получите новое приглашение.',
            ),
          ],
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Назад'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Совпадает · подключить'),
          ),
        ],
      ),
    ) ==
    true;
