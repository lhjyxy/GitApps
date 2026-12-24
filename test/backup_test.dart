import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/state.dart';

void main() {
  test('备份导出→恢复往返一致，坏文件不破坏现有数据', () async {
    final dir = await Directory.systemTemp.createTemp('backup_test');
    addTearDown(() => dir.delete(recursive: true));
    final state = AppState(supportDir: dir.path, downloadDir: dir.path);
    state.settings.seedColor = 0xFF30D158;
    state.settings.mirrorAutoSwitch = false;
    state.favorites['a/b'] = const Repo(
      name: 'b',
      fullName: 'a/b',
      ownerLogin: 'a',
    );
    final text = state.exportBackup();
    expect(text, contains('gitapps-backup'));
    expect(text.toLowerCase(), isNot(contains('password')));
    expect(text.toLowerCase(), isNot(contains('token')));

    final restored = AppState(supportDir: dir.path, downloadDir: dir.path);
    restored.importBackup(text);
    expect(restored.settings.seedColor, 0xFF30D158);
    expect(restored.settings.mirrorAutoSwitch, isFalse);
    expect(restored.favorites.keys, contains('a/b'));

    expect(() => restored.importBackup('{"format":"x"}'), throwsFormatException);
    expect(restored.favorites.keys, contains('a/b')); // 未被破坏
  });
}
