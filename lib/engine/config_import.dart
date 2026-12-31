// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 镜像/加速/翻译配置导入导出（clean-room 自写）。
/// 格式选型对照成熟做法：Obtainium 式 JSON 主格式
/// （format/version/exportedAt 分节，凭据字段剔除）+
/// 代理订阅式纯文本一行一条模板兜底，方便群里分享。
/// 安全：只认 https 模板、封禁子域拒绝、Token/凭据
/// 字段一律忽略不导入，镜像永不带 Token（api 红线）。
library;

import 'dart:convert';

import 'mirrors.dart';
import 'settings.dart';
import 'translate.dart' show defaultTranslateEngineOrder;

/// 导入预览计划：校验结果、条数、冲突与坏条目报告。
class ConfigImportPlan {
  const ConfigImportPlan({
    required this.customMirrors,
    required this.accelCustomTemplate,
    required this.translateEngineOrder,
    required this.translateEngineDisabled,
    required this.skipped,
    required this.conflicts,
    this.hasMirrorSection = false,
    this.hasAccelSection = false,
  });

  final List<CustomMirror> customMirrors;
  final String? accelCustomTemplate;
  final List<String>? translateEngineOrder;
  final List<String>? translateEngineDisabled;

  /// 坏条目跳过说明（逐条）。
  final List<String> skipped;

  /// 与现有自定义线路 id/模板冲突数。
  final int conflicts;

  /// 导入文件是否含镜像/加速分节：replace 只替换文件
  /// 里有的分节，仅含翻译的配置不得清空现有镜像。
  final bool hasMirrorSection;
  final bool hasAccelSection;

  bool get isEmpty =>
      customMirrors.isEmpty &&
      accelCustomTemplate == null &&
      translateEngineOrder == null &&
      translateEngineDisabled == null;

  String get summary =>
      '镜像 ${customMirrors.length} 条'
      '${accelCustomTemplate != null ? ' · 加速模板 1 条' : ''}'
      '${translateEngineOrder != null || translateEngineDisabled != null ? ' · 翻译设置' : ''}'
      '${conflicts > 0 ? ' · 冲突 $conflicts' : ''}'
      '${skipped.isNotEmpty ? ' · 跳过 ${skipped.length}' : ''}';
}

String _slugId(String template, int index) {
  final host = Uri.tryParse(template)?.host.toLowerCase() ?? 'mirror';
  final slug = host.replaceAll(RegExp(r'[^a-z0-9]+'), '_');
  return 'custom_${slug}_$index';
}

bool _looksCredentialKey(String key) {
  final k = key.toLowerCase();
  return k.contains('token') ||
      k.contains('password') ||
      k.contains('secret') ||
      k.contains('credential') ||
      k.contains('apikey') ||
      k.contains('api_key');
}

/// 解析导入文本：JSON 主格式或纯文本一行一条模板。
/// [existing] 现有自定义线路，用于冲突计数。
ConfigImportPlan parseConfigImport(
  String text, {
  List<CustomMirror> existing = const [],
}) {
  final skipped = <String>[];
  final mirrors = <CustomMirror>[];
  String? accelTemplate;
  var hasMirrorSection = false;
  var hasAccelSection = false;
  List<String>? translateOrder;
  List<String>? translateDisabled;

  void addMirror(Object? raw, int index) {
    CustomMirror? m;
    if (raw is String) {
      final t = raw.trim();
      if (t.isEmpty || t.startsWith('#')) return;
      // 纯文本一行一条：无占位符的 https 前缀自动补 {url}。
      final template = t.contains('{') ? t : '$t{url}';
      m = CustomMirror.fromJson({
        'id': _slugId(template, index),
        'urlTemplate': template,
      });
      if (m == null) skipped.add('第 ${index + 1} 行模板不合法或被封禁：$t');
    } else if (raw is Map) {
      final clean = <String, Object?>{};
      for (final e in raw.entries) {
        final key = '${e.key}';
        if (_looksCredentialKey(key)) {
          skipped.add('凭据字段已忽略：$key');
          continue;
        }
        clean[key] = e.value;
      }
      clean['id'] ??= _slugId('${clean['urlTemplate'] ?? ''}', index);
      m = CustomMirror.fromJson(clean);
      if (m == null) skipped.add('镜像条目不合法或被封禁：${clean['id']}');
    } else {
      skipped.add('无法识别的条目：$raw');
    }
    if (m == null) return;
    if (mirrors.any((e) => e.id == m!.id || e.urlTemplate == m.urlTemplate)) {
      skipped.add('重复条目跳过：${m.name}');
      return;
    }
    mirrors.add(m);
  }

  final trimmed = text.trim();
  Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } catch (_) {
    decoded = null;
  }
  if (decoded is Map) {
    final root = decoded;
    final mirrorList = root['mirrors'] ?? root['customMirrors'];
    hasMirrorSection = mirrorList is List;
    if (mirrorList is List) {
      for (var i = 0; i < mirrorList.length && i < 256; i++) {
        addMirror(mirrorList[i], i);
      }
    }
    final accel = root['accel'];
    hasAccelSection = accel is Map;
    if (accel is Map) {
      final t = accel['customTemplate'] ?? accel['template'];
      if (t is String && t.trim().isNotEmpty) {
        if (isValidMirrorTemplate(t) && !isBannedMirrorTemplate(t)) {
          accelTemplate = t.trim();
        } else {
          skipped.add('加速模板不合法或被封禁，已跳过');
        }
      }
    }
    final translate = root['translate'];
    if (translate is Map) {
      List<String>? engineList(Object? v) => v is List
          ? v
                .whereType<String>()
                .where(defaultTranslateEngineOrder.contains)
                .toList()
          : null;
      translateOrder = engineList(translate['engineOrder']);
      translateDisabled = engineList(translate['engineDisabled']);
      if (translateOrder != null && translateOrder.isEmpty) {
        translateOrder = null;
        skipped.add('翻译引擎顺序无有效条目，已跳过');
      }
    }
    if (mirrorList == null && accel == null && translate == null) {
      skipped.add('配置文件缺少镜像/加速/翻译分节');
    }
  } else if (decoded is List) {
    hasMirrorSection = true;
    for (var i = 0; i < decoded.length && i < 256; i++) {
      addMirror(decoded[i], i);
    }
  } else {
    hasMirrorSection = true;
    final lines = trimmed.split('\n');
    for (var i = 0; i < lines.length && i < 256; i++) {
      addMirror(lines[i], i);
    }
  }

  final conflicts = mirrors
      .where(
        (m) =>
            existing.any((e) => e.id == m.id || e.urlTemplate == m.urlTemplate),
      )
      .length;
  return ConfigImportPlan(
    customMirrors: mirrors,
    accelCustomTemplate: accelTemplate,
    translateEngineOrder: translateOrder,
    translateEngineDisabled: translateDisabled,
    skipped: skipped,
    conflicts: conflicts,
    hasMirrorSection: hasMirrorSection,
    hasAccelSection: hasAccelSection,
  );
}

/// 应用导入计划到设置：merge 合并（冲突以导入为准更新同 id）
/// 或 replace 替换自定义线路。初始 14 条与内置池永不删除。
void applyConfigImport(
  AppSettings settings,
  ConfigImportPlan plan, {
  required bool replace,
}) {
  if (replace && plan.hasMirrorSection) {
    settings.customMirrors = List.of(plan.customMirrors);
  } else if (!replace) {
    final merged = [...settings.customMirrors];
    for (final m in plan.customMirrors) {
      final i = merged.indexWhere(
        (e) => e.id == m.id || e.urlTemplate == m.urlTemplate,
      );
      if (i >= 0) {
        merged[i] = m;
      } else {
        merged.add(m);
      }
    }
    settings.customMirrors = merged.take(256).toList();
  }
  if (plan.accelCustomTemplate != null) {
    settings.accelCustomTemplate = plan.accelCustomTemplate!;
  } else if (replace && plan.hasAccelSection) {
    settings.accelCustomTemplate = '';
  }
  if (plan.translateEngineOrder != null) {
    settings.translateEngineOrder = [
      ...plan.translateEngineOrder!,
      ...defaultTranslateEngineOrder.where(
        (e) => !plan.translateEngineOrder!.contains(e),
      ),
    ];
  }
  if (plan.translateEngineDisabled != null) {
    settings.translateEngineDisabled = plan.translateEngineDisabled!;
  }
  syncCustomMirrors(settings.customMirrors);
}

/// 导出自己的镜像/加速/翻译配置（不含任何凭据）。
String exportRouteConfig(AppSettings settings) =>
    const JsonEncoder.withIndent('  ').convert({
      'format': 'gitapps-route-config',
      'version': 1,
      'exportedAt': DateTime.now().toIso8601String(),
      'mirrors': [for (final m in settings.customMirrors) m.toJson()],
      'accel': {'customTemplate': settings.accelCustomTemplate},
      'translate': {
        'engineOrder': settings.translateEngineOrder,
        'engineDisabled': settings.translateEngineDisabled,
      },
    });

/// 恢复默认：初始 14 条开启、其余内置恢复默认启停，
/// 自定义线路保留（用户自己的不删）。
void restoreDefaultMirrors(AppSettings settings) {
  settings.mirrorOrder = List.of(defaultMirrorOrder);
  settings.mirrorDisabled = List.of(defaultMirrorDisabled);
  settings.mirrorUserDisabled = [];
}
