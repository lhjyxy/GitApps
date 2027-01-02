// 备份导入导出纯逻辑：设置+画像台账+收藏+账号索引（不含
// token，凭据只在 DPAPI）。导入合并/替换两模式，坏数据拒绝。
import 'dart:convert';

import 'app_settings.dart';

const backupFormatVersion = 1;

String encodeBackup(AppSettings settings, {String activeAccount = ''}) =>
    const JsonEncoder.withIndent('  ').convert({
      'format': 'gitapps-windows-backup',
      'version': backupFormatVersion,
      'exportedAt': DateTime.now().toIso8601String(),
      'settings': jsonDecode(settings.encode()),
      'activeAccount': activeAccount,
    });

class BackupData {
  const BackupData(this.settings, this.activeAccount);
  final AppSettings settings;
  final String activeAccount;
}

BackupData? decodeBackup(String raw) {
  try {
    final j = jsonDecode(raw);
    if (j is! Map || j['format'] != 'gitapps-windows-backup') return null;
    final v = (j['version'] as num?)?.toInt() ?? 0;
    if (v < 1 || v > backupFormatVersion) return null;
    final s = j['settings'];
    if (s is! Map) return null;
    return BackupData(
      AppSettings.decode(jsonEncode(s)),
      '${j['activeAccount'] ?? ''}',
    );
  } catch (_) {
    return null;
  }
}

/// 合并：收藏并集、信号分取较大绝对值侧、已看并集；
/// 外观/语言保留当前（不被备份冲掉正在用的界面）。
AppSettings mergeBackup(AppSettings current, AppSettings incoming) {
  final merged = AppSettings.decode(current.encode());
  merged.ledger.favorites.addAll(incoming.ledger.favorites);
  merged.ledger.seen.addAll(incoming.ledger.seen);
  for (final e in incoming.ledger.scores.entries) {
    final cur = merged.ledger.scores[e.key] ?? 0;
    if (e.value.abs() > cur.abs()) merged.ledger.scores[e.key] = e.value;
  }
  return merged;
}
