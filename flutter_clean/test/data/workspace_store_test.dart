import 'dart:io';

import 'package:daypick/core/errors.dart';
import 'package:daypick/data/local/encrypted_workspace_store.dart';
import 'package:daypick/domain/rules/seed.dart';
import 'package:flutter_test/flutter_test.dart';

class MemoryVault implements KeyVault {
  final values = <String, String>{};
  @override
  Future<String?> read(String name) async => values[name];
  @override
  Future<void> write(String name, String value) async => values[name] = value;
}

void main() {
  test('the workspace file is encrypted and reads back', () async {
    final dir = await Directory.systemTemp.createTemp('daypick');
    addTearDown(() => dir.delete(recursive: true));
    final vault = MemoryVault();
    final store = await EncryptedWorkspaceStore.open(vault: vault, folder: dir);
    expect(await store.load(), isNull);
    final data = seedWorkspace();
    await store.save(data);
    final bytes = await File('${dir.path}/workspace.dat').readAsBytes();
    expect(String.fromCharCodes(bytes.sublist(0, 4)), 'DPF1');
    expect(String.fromCharCodes(bytes).contains('Quick Start'), isFalse);
    final back = await (await EncryptedWorkspaceStore.open(vault: vault, folder: dir)).load();
    expect(back!['selected'], data['selected']);
  });

  test('a file whose key is missing is never overwritten', () async {
    final dir = await Directory.systemTemp.createTemp('daypick');
    addTearDown(() => dir.delete(recursive: true));
    await (await EncryptedWorkspaceStore.open(vault: MemoryVault(), folder: dir)).save(seedWorkspace());
    await expectLater(EncryptedWorkspaceStore.open(vault: MemoryVault(), folder: dir), throwsA(isA<AppError>()));
  });
}
