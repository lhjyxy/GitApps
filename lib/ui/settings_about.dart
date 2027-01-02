// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 设置页（功能→个性化→高级→其他）+ 关于页。全部做实、即时生效。
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/accelerator.dart';
import '../engine/config_import.dart';
import '../engine/github_read.dart';
import '../engine/hidden_apps.dart';
import '../engine/image_accel.dart';
import '../engine/api.dart';
import '../engine/mirrors.dart';
import '../engine/models.dart';

import '../engine/platform.dart';
import '../engine/recommendation_v2.dart';
import '../engine/settings.dart';
import '../engine/state.dart';
import '../engine/support_developer.dart';
import '../engine/translate.dart';
import '../engine/update_logic.dart';
import 'bar.dart';
import 'browser.dart';
import 'common.dart';
import 'l10n.dart';
import 'glyphs.dart';
import 'installed.dart';
import 'link_open.dart';
import 'onboarding.dart';
import 'panel_edit.dart';
import 'pages.dart';
import 'profile.dart';
import 'swipe_feed.dart';

/// 新版提示小红点（关于入口/版本行共用）。
Widget selfUpdateDot(BuildContext context) => Container(
  width: 9,
  height: 9,
  decoration: BoxDecoration(
    shape: BoxShape.circle,
    color: context.colorScheme.error,
  ),
);

Widget _dotChevron(BuildContext context, bool dot) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    if (dot) ...[selfUpdateDot(context), const SizedBox(width: AppSpace.sm)],
    const GlyphIcon(Glyphs.chevronForward, size: AppIconSize.sm),
  ],
);

/// 路线配置导入预览（成熟方案口径：先预览后确认）。
/// 设置页、功能页入口、分享文件打开导入共用此流程：
/// 条数/冲突/坏条目明细 → 合并或替换 → 导入前自动
/// 备份可回退 → 探活新线路。初始 14 条永不删除。
Future<void> showRouteConfigImportPreview(
  BuildContext context,
  AppState state,
  String text,
) async {
  final plan = parseConfigImport(text, existing: state.settings.customMirrors);
  if (plan.isEmpty) {
    showBanner(
      context,
      tr(
        '没有可导入的条目：${plan.skipped.join('；')}',
        'Nothing importable: ${plan.skipped.join('; ')}',
      ),
      error: true,
    );
    return;
  }
  final lines = <String>[
    plan.summary,
    if (plan.customMirrors.isNotEmpty) tr('镜像线路：', 'Mirror routes:'),
    for (final m in plan.customMirrors.take(12))
      '· ${m.name}  ${m.urlTemplate}',
    if (plan.customMirrors.length > 12)
      tr(
        '· …等共 ${plan.customMirrors.length} 条',
        '· …${plan.customMirrors.length} routes in total',
      ),
    if (plan.accelCustomTemplate != null)
      '${tr('加速模板：', 'Accel template: ')}${plan.accelCustomTemplate}',
    if (plan.translateEngineOrder != null ||
        plan.translateEngineDisabled != null)
      tr('翻译引擎顺序/启停设置', 'Translation engine order/enabled settings'),
    if (plan.conflicts > 0)
      tr(
        '与现有线路冲突 ${plan.conflicts} 条（合并时以导入为准）',
        '${plan.conflicts} conflicts with existing routes (import wins on merge)',
      ),
    tr(
      '初始 14 条线路保留，导入前自动备份可回退',
      'Initial 14 routes are kept; current config is backed up for rollback',
    ),
    if (plan.skipped.isNotEmpty) ...[
      tr('跳过的坏条目：', 'Skipped invalid entries:'),
      for (final s in plan.skipped.take(8)) '· $s',
    ],
  ];
  final mode = await showFloatingDialog<String>(
    context: context,
    child: AlertDialog(
      title: tr('导入预览', 'Import preview'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr('取消', 'Cancel')),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop('replace'),
          child: Text(tr('替换我的线路', 'Replace mine')),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop('merge'),
          child: Text(tr('合并导入', 'Merge')),
        ),
      ],
      child: SizedBox(
        width: MediaQuery.sizeOf(context).width * 0.86 > 520
            ? 520
            : MediaQuery.sizeOf(context).width * 0.86,
        child: SingleChildScrollView(child: Text(lines.join('\n'))),
      ),
    ),
  );
  if (!context.mounted || mode == null) return;
  state.importRouteConfig(plan, replace: mode == 'replace');
  showBanner(
    context,
    tr(
      '导入完成：${plan.summary}，正在探活新线路',
      'Imported: ${plan.summary}; probing new routes',
    ),
    actionLabel: tr('回退', 'Rollback'),
    onAction: () {
      if (state.rollbackRouteConfig()) {
        showBanner(context, tr('已回退到导入前配置', 'Rolled back'));
      }
    },
  );
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.state, this.category});

  final AppState state;

  /// null=设置主页（只留分类入口）；非 null=二级页分类名。
  final String? category;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  // 横屏两页不联动（只有首页同时拖动）：左分类页与右内容页联动滚动。
  final _scrollGroup = LinkedScrollGroup();
  late final _leftScroll = _scrollGroup.addAndGet();
  late final _rightScroll = _scrollGroup.addAndGet();
  int? _cacheBytes;
  Future<List<(String, int, int, int)>>? _apiOverviewFuture;
  String? _apiOverviewLogin;
  final _settingsSearch = TextEditingController();
  String _settingsQuery = '';

  /// 横屏设置分左右两页：左分类入口、右选中分类内容。
  String _landscapeCategory = 'appearance';

  bool _twoPane(BuildContext context) => landscapeTwoPane(context);

  Widget _categorySection(String category) => switch (category) {
    'download' => _downloadSection(),
    'mirror' => _mirrorSection(),
    'library' => _librarySection(),
    'advanced' => _advancedSection(),
    'tabs' => _tabsHomeSection(),
    'swipe' => _swipeSection(),
    'translate' => _translateSection(),
    'data' => _dataSection(),
    'personalization' => _personalizationSection(),
    'texture' => _appearanceSection(textureOnly: true),
    'login' => _loginSection(),
    'windows' => _windowsSection(),
    _ => _appearanceSection(),
  };

  AppState get state => widget.state;
  AppSettings get settings => state.settings;

  @override
  void initState() {
    super.initState();
    _refreshCache();
  }

  @override
  void dispose() {
    _settingsSearch.dispose();
    _scrollGroup.dispose();
    super.dispose();
  }

  Future<void> _refreshCache() async {
    final bytes = await state.cacheSizeBytes();
    if (mounted) setState(() => _cacheBytes = bytes);
  }

  void _update(void Function(AppSettings s) change) {
    state.updateSettings(change);
    iconFrameMode = settings.iconFrameMode;
    iconFrameColor = settings.iconFrameColor;
    if (mounted) setState(() {});
  }

  Future<void> _editDownloadThreads() async {
    final v = await showAppNumberDialog(
      context,
      title: tr('下载线程数', 'Download threads'),
      value: settings.downloadThreads.toDouble(),
      min: 1,
      max: 128,
      integer: true,
      suffixText: tr('线程', 'Thread'),
    );
    if (v != null) _update((s) => s.downloadThreads = v.round());
  }

  Future<void> _editLoadFailureWait() async {
    final v = await showAppNumberDialog(
      context,
      title: tr('加载失败等待', 'Load-failure wait'),
      value: settings.loadFailureWaitSeconds.toDouble(),
      min: 0,
      max: 30,
      integer: true,
      suffixText: tr('秒', 'Seconds'),
    );
    if (v != null) _update((s) => s.loadFailureWaitSeconds = v.round());
  }

  Future<void> _editMaxTextScale() async {
    final v = await showAppNumberDialog(
      context,
      title: tr('大字号封顶', 'Large font size cap'),
      value: settings.maxTextScale,
      min: 1.0,
      max: 2.0,
      suffixText: tr('倍', 'Times'),
    );
    if (v != null) _update((s) => s.maxTextScale = v);
  }

  /// 导入镜像/加速/翻译配置：文件或粘贴文本，预览校验后
  /// 合并或替换，导入前自动备份可回退。初始 14 条保留。
  Future<void> _importRouteConfig() async {
    final source = await showSheet<String>(
      context: context,
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        children: flatMenuRows([
          FlatMenuItem(
            leading: const GlyphIcon(AppGlyphs.folder),
            title: Text(tr('从文件导入', 'Import from file')),
            subtitle: Text(
              tr('配置文件或一行一条模板的文本', 'JSON config or one template per line'),
            ),
            onPressed: () => Navigator.of(sheetContext).pop('file'),
          ),
          FlatMenuItem(
            leading: const GlyphIcon(AppGlyphs.file),
            title: Text(tr('粘贴文本导入', 'Paste text to import')),
            subtitle: Text(tr('粘贴群里分享的线路配置', 'Paste a shared route config')),
            onPressed: () => Navigator.of(sheetContext).pop('paste'),
          ),
        ]),
      ),
    );
    if (!mounted || source == null) return;
    String? text;
    if (source == 'file') {
      text = await PlatformBridge.instance.importBackupFile();
    } else {
      final controller = TextEditingController();
      final ok = await showFloatingDialog<bool>(
        context: context,
        child: AlertDialog(
          title: tr('粘贴线路配置', 'Paste route config'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(tr('取消', 'Cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(tr('预览', 'Preview')),
            ),
          ],
          child: SizedBox(
            width: MediaQuery.sizeOf(context).width * 0.86 > 520
                ? 520
                : MediaQuery.sizeOf(context).width * 0.86,
            child: TextField(
              controller: controller,
              minLines: 6,
              maxLines: 12,
              decoration: InputDecoration(
                hintText: tr(
                  '配置文件或一行一条 https 镜像模板',
                  'JSON or one https mirror template per line',
                ),
              ),
            ),
          ),
        ),
      );
      if (ok == true) text = controller.text;
      controller.dispose();
    }
    if (!mounted || text == null || text.trim().isEmpty) return;
    await showRouteConfigImportPreview(context, state, text);
    if (mounted) setState(() {});
  }

  /// 我的线路管理：自定义增删开关，初始 14 条保留说明，
  /// 恢复默认一键（自定义保留）。
  Future<void> _myRoutesSheet() async {
    await showSheet<void>(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          void refresh() {
            if (mounted) setState(() {});
            setSheetState(() {});
          }

          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.info),
                title: Text(
                  tr('初始 14 条线路一直保留', 'Initial 14 routes are always kept'),
                ),
                subtitle: Text(
                  tr(
                    '可开关不可删默认集；下面是导入/自定义的我的线路，可开关删除',
                    'Toggleable but not deletable; your imported routes below can be toggled or deleted',
                  ),
                ),
              ),
              if (settings.customMirrors.isEmpty)
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.link),
                  title: Text(tr('暂无我的线路', 'No custom routes yet')),
                  subtitle: Text(
                    tr('用上方导入功能添加自己的线路', 'Import your own routes above'),
                  ),
                ),
              for (final m in settings.customMirrors)
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.link),
                  title: Text(m.name, maxLines: 3),
                  subtitle: Text(m.urlTemplate, maxLines: 3),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AbsorbPointer(
                        child: Switch(value: m.enabled, onChanged: (_) {}),
                      ),
                      IconButton(
                        onPressed: () {
                          _update(
                            (s) => s.customMirrors = [
                              for (final e in s.customMirrors)
                                if (e.id != m.id) e,
                            ],
                          );
                          refresh();
                        },
                        icon: const GlyphIcon(AppGlyphs.trash),
                        tooltip: tr('删除我的线路', 'Delete my route'),
                      ),
                    ],
                  ),
                  onPressed: () {
                    _update(
                      (s) => s.customMirrors = [
                        for (final e in s.customMirrors)
                          e.id == m.id ? e.copyWith(enabled: !e.enabled) : e,
                      ],
                    );
                    refresh();
                  },
                ),
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.refresh),
                title: Text(tr('恢复默认线路', 'Restore default routes')),
                subtitle: Text(
                  tr(
                    '初始 14 条与内置池恢复默认启停，我的线路保留',
                    'Restore initial 14 and built-in defaults; keep my routes',
                  ),
                ),
                onPressed: () {
                  _update(restoreDefaultMirrors);
                  refresh();
                  showBanner(context, tr('已恢复默认线路', 'Default routes restored'));
                },
              ),
            ],
          );
        },
      ),
    );
  }

  /// 自定义 AI 翻译设置（批 C）：开关默认关，OpenAI 兼容
  /// base_url/模型存 settings，密钥只存本机安全存储
  /// （Windows DPAPI），不进备份；测试连接用表单当前值真发。
  Future<void> _aiTranslateDialog() async {
    final urlC = TextEditingController(text: settings.aiBaseUrl);
    final modelC = TextEditingController(text: settings.aiModel);
    final keyC = TextEditingController(text: state.aiTranslateKey);
    var enabled = settings.aiTranslateEnabled;
    var testing = false;
    String? testResult;
    var testOk = false;
    String? formError;
    final ok = await showFloatingDialog<bool>(
      context: context,
      child: StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: tr('自定义 AI 翻译', 'Custom AI translation'),
          actions: [
            TextButton(
              onPressed: testing
                  ? null
                  : () => Navigator.of(dialogContext).pop(false),
              child: Text(tr('取消', 'Cancel')),
            ),
            TextButton(
              onPressed: testing
                  ? null
                  : () {
                      if (enabled &&
                          (urlC.text.trim().isEmpty ||
                              modelC.text.trim().isEmpty ||
                              keyC.text.trim().isEmpty)) {
                        setDialogState(
                          () => formError = tr(
                            '开启前请填全 base_url、模型与 API 密钥',
                            'Fill in base_url, model and API key before enabling',
                          ),
                        );
                        return;
                      }
                      Navigator.of(dialogContext).pop(true);
                    },
              child: Text(tr('保存', 'Save')),
            ),
          ],
          child: SizedBox(
            width: MediaQuery.sizeOf(dialogContext).width * 0.86 > 520
                ? 520
                : MediaQuery.sizeOf(dialogContext).width * 0.86,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  tr(
                    'OpenAI 兼容端点，如 https://api.deepseek.com/v1。默认关，开启且填全后作翻译链尾兜底；密钥只存本机安全存储（DPAPI），不进备份。http 明文端点会明文传输密钥，不建议。',
                    'OpenAI-compatible endpoint, e.g. https://api.deepseek.com/v1. Off by default; when enabled and fully filled it is the translation fallback. The key stays in local secure storage (DPAPI), never in backups. Plain http sends the key in clear text.',
                  ),
                ),
                const SizedBox(height: AppSpace.sm),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr('启用自定义 AI 翻译', 'Enable custom AI translation'),
                      ),
                    ),
                    Switch(
                      value: enabled,
                      onChanged: (v) => setDialogState(() {
                        enabled = v;
                        formError = null;
                      }),
                    ),
                  ],
                ),
                TextField(
                  controller: urlC,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    hintText: 'base_url（https://…/v1）',
                  ),
                ),
                TextField(
                  controller: modelC,
                  autocorrect: false,
                  decoration: const InputDecoration(hintText: 'model'),
                ),
                TextField(
                  controller: keyC,
                  obscureText: true,
                  autocorrect: false,
                  decoration: const InputDecoration(hintText: 'API key'),
                ),
                if (formError != null) ...[
                  const SizedBox(height: AppSpace.sm),
                  Text(
                    formError!,
                    style: TextStyle(color: dialogContext.colorScheme.error),
                  ),
                ],
                const SizedBox(height: AppSpace.sm),
                Row(
                  children: [
                    TextButton(
                      onPressed: testing
                          ? null
                          : () async {
                              setDialogState(() {
                                testing = true;
                                testResult = null;
                                formError = null;
                              });
                              try {
                                final sample = await state.testAiTranslate(
                                  baseUrl: urlC.text,
                                  model: modelC.text,
                                  key: keyC.text,
                                );
                                if (!dialogContext.mounted) return;
                                setDialogState(() {
                                  testing = false;
                                  testOk = true;
                                  testResult = tr(
                                    '连接成功，样例译文：$sample',
                                    'Connected. Sample: $sample',
                                  );
                                });
                              } catch (e) {
                                if (!dialogContext.mounted) return;
                                setDialogState(() {
                                  testing = false;
                                  testOk = false;
                                  testResult = tr(
                                    '连接失败：$e',
                                    'Connection failed: $e',
                                  );
                                });
                              }
                            },
                      child: Text(
                        testing
                            ? tr('测试中…', 'Testing…')
                            : tr('测试连接', 'Test connection'),
                      ),
                    ),
                  ],
                ),
                if (testResult != null)
                  Text(
                    testResult!,
                    style: TextStyle(
                      color: testOk ? null : dialogContext.colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (ok == true) {
      final keySaved = await state.saveAiTranslateKey(keyC.text.trim());
      _update((st) {
        st.aiBaseUrl = urlC.text.trim();
        st.aiModel = modelC.text.trim();
        // 密钥没落盘就不假开：关开关明示，防重启后失效。
        st.aiTranslateEnabled = enabled && keySaved;
      });
      if (mounted) {
        setState(() {});
        showBanner(
          context,
          keySaved
              ? tr('已保存自定义 AI 翻译', 'Custom AI translation saved')
              : tr(
                  '密钥保存失败，AI 翻译未开启',
                  'Failed to save the key; AI translation stays off',
                ),
          error: !keySaved,
        );
      }
    }
    urlC.dispose();
    modelC.dispose();
    keyC.dispose();
  }

  Widget _switchRow({
    required Glyph glyph,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return DecorationListItem(
      leading: GlyphIcon(glyph),
      title: Text(title, maxLines: 3, softWrap: true),
      subtitle: Text(subtitle),
      // 开关本体吸收点按，整行 onPressed 统一切换，避免双触发抵消。
      trailing: AbsorbPointer(
        child: Switch(value: value, onChanged: onChanged),
      ),
      onPressed: () {
        switchHaptic();
        onChanged(!value);
      },
    );
  }

  String _accelLatencyLabel(String id) {
    final ms = accelLatencyOf(id);
    if (ms == null) return tr('未测速', 'Not tested');
    if (ms < 0) return tr('测速失败', 'Test failed');
    return '$ms ms';
  }

  String _accelUsesLabel(AccelRoute r) {
    final parts = <String>[
      if (r.supports(AccelUse.download)) tr('下载', 'Download'),
      if (r.supports(AccelUse.api)) 'API',
      if (r.supports(AccelUse.web)) tr('网页', 'Web'),
      if (r.supports(AccelUse.raw)) 'raw',
      if (r.supports(AccelUse.auth)) tr('登录尝试', 'Sign-in attempt'),
    ];
    return parts.join('/');
  }

  String _accelCurrentSummary() {
    if (!settings.accelEnabled) {
      return tr(
        '免注册稳定线路默认优先，需注册线路排后；点按查看全部线路、开关与排序',
        'Stable no-registration routes first, registration routes last; tap to view, toggle and reorder',
      );
    }
    final accel = Accelerator.instance;
    String nameOf(AccelRoute r) => r.isDirect ? accel.directName : r.name;
    return tr(
      '当前 API ${nameOf(accel.selected(AccelUse.api))} · 下载 ${nameOf(accel.selected(AccelUse.download))} · 登录 ${settings.accelMode == accelModeFull ? tr('加速尝试/回退直连', 'route attempt / direct fallback') : tr('直连', 'Direct')}',
      'API ${nameOf(accel.selected(AccelUse.api))} · Download ${nameOf(accel.selected(AccelUse.download))} · Sign-in ${settings.accelMode == accelModeFull ? 'route attempt / direct fallback' : 'Direct'}',
    );
  }

  /// 加速档位选择：切全部加速必须风险确认，取消保持安全档。
  Future<void> _accelModeSheet() async {
    final chosen = await showChoiceSheet(
      context,
      title: tr('加速档位', 'Acceleration mode'),
      labels: [tr('安全档', 'Safe'), tr('全部加速（测试）', 'Full acceleration (Test)')],
      subtitles: [
        tr(
          '只加速公开搜索/下载/原始文件；登录、星标与令牌永远直连 GitHub',
          'Only public search/download/raw; sign-in, stars and token always direct',
        ),
        tr(
          '申请码、轮询与令牌也走加速线路（授权页永远直连官方），适合根本访问不了 GitHub 时；需确认风险',
          'Sign-in code, polling and token also use routes (authorization page always direct to official GitHub), for when GitHub is unreachable; risk confirmation required',
        ),
      ],
      current: settings.accelMode == accelModeFull ? 1 : 0,
    );
    if (chosen == null || !mounted) return;
    if (chosen == 0) {
      _update((s) {
        s.accelMode = accelModeSafe;
        s.accelFullAck = false;
      });
      return;
    }
    final ok = await showConfirmDialog(
      context,
      title: tr('开启全部加速？', 'Enable full acceleration?'),
      body: tr(
        '开启后登录码与令牌经加速线路，运营方理论上可见。授权页永远直连官方。默认安全档登录不加速。',
        'With full acceleration, requesting the sign-in code and polling are forwarded through accelerator routes; the device code and the GitHub token it returns pass through the winning route operator, who could theoretically see them. The authorization page (password and two-factor code) always opens the official GitHub address directly, never via a route. Use only when direct access is completely unavailable; switch back to Safe anytime (Safe keeps code, polling and token fully direct). Unsupported routes fall back to direct.',
      ),
      confirmLabel: tr('我已了解，开启全部加速', 'I understand, enable'),
      destructive: true,
    );
    if (ok == true && mounted) {
      _update((s) {
        s.accelMode = accelModeFull;
        s.accelFullAck = true;
        s.accelEnabled = true;
      });
      state.probeAcceleratorNow();
    }
  }

  /// 加速线路列表：逐条名称/是否需注册/用途/测速，单独开关、
  /// 点按上移改优先级；需注册条目可打开官方注册页、填地址
  /// 与密钥（密钥进安全存储，不收集该服务密码、不代注册）。
  Future<void> _accelRoutesSheet() async {
    await showSheet<void>(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final routes = Accelerator.instance
              .routes()
              .where((r) => !r.isDirect)
              .toList();
          void refresh() {
            if (mounted) setState(() {});
            setSheetState(() {});
          }

          return PrismScaffold(
            bar: prismBar(
              sheetContext,
              AppBar(
                leading: IconButton(
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  icon: const GlyphIcon(Glyphs.close),
                  tooltip: tr('关闭', 'Close'),
                ),
                title: Text(tr('加速线路与优先级', 'Acceleration routes & priority')),
                centerTitle: true,
              ),
            ),
            body: SectionsView(
              children: [
                generateSection(
                  title: tr(
                    '全部线路（点按上移，开关启停）',
                    'All routes (tap to move up, switch to toggle)',
                  ),
                  footer: tr(
                    '默认免注册稳定线路优先、需注册排后；自动选线尊重此顺序。直连始终兜底。未填地址的需注册线路不参与选线。',
                    'Stable no-registration routes first by default, registration routes last; auto selection respects this order. Direct is always the fallback. Registration routes without an address do not participate.',
                  ),
                  items: [
                    // 直连锁定态：始终兜底、不可关闭，开关
                    // 恒开且禁用，明示而非藏起来假装可关。
                    DecorationListItem(
                      leading: const GlyphIcon(AppGlyphs.link),
                      title: Text(Accelerator.instance.directName),
                      subtitle: Text(
                        tr(
                          '直连始终兜底，不可关闭',
                          'Direct is always the fallback and cannot be turned off',
                        ),
                      ),
                      trailing: const Switch(value: true, onChanged: null),
                    ),
                    for (var i = 0; i < routes.length; i++)
                      DecorationListItem(
                        leading: const GlyphIcon(AppGlyphs.link),
                        title: Text(
                          '${i + 1}. ${routes[i].name}'
                          '${routes[i].requiresRegistration ? tr('（需注册）', ' (registration)') : tr('（免注册）', ' (no registration)')}',
                          maxLines: 3,
                        ),
                        subtitle: Text(
                          '${_accelUsesLabel(routes[i])} · ${_accelLatencyLabel(routes[i].id)}'
                          '${routes[i].manualOnly ? tr(' · 需手动导入，不自动选线', ' · Manual import, not auto-selected') : ''}'
                          '${!routes[i].ready ? tr(' · 未填地址，不参与选线', ' · No address yet, not participating') : ''}'
                          '${routes[i].note.isNotEmpty ? ' · ${routes[i].note}' : ''}'
                          // 总开关禁用时明示锁定原因，开关值仍
                          // 是名单原状，不假装已关/已开。
                          '${!settings.accelEnabled
                              ? tr(' · 加速总开关已关，开关暂不可改（手动关闭记录保留）', ' · Acceleration is off; switch locked (manual-off record kept)')
                              : (!settings.mirrorEnabled && isMirrorAccelRouteId(routes[i].id))
                              ? tr(' · 镜像总开关已关，该线路暂不参与选线，开关暂不可改（手动关闭记录保留）', ' · Mirror master switch is off; this route is inactive and its switch is locked (manual-off record kept)')
                              : ''}',
                          maxLines: 6,
                        ),
                        trailing: Switch(
                          // 只看 disabled 名单，不看总开关折算
                          // 的 enabled，防假开关抹手动关闭。
                          value: accelRouteSwitchValue(
                            routes[i].id,
                            settings.accelRouteDisabled,
                          ),
                          onChanged:
                              accelRouteSwitchLocked(
                                isDirect: routes[i].isDirect,
                                accelEnabled: settings.accelEnabled,
                                mirrorEnabled: settings.mirrorEnabled,
                                isMirrorRoute: isMirrorAccelRouteId(
                                  routes[i].id,
                                ),
                              )
                              ? null
                              : (v) {
                                  _update((s) {
                                    s.accelRouteDisabled = v
                                        ? s.accelRouteDisabled
                                              .where((e) => e != routes[i].id)
                                              .toList()
                                        : [
                                            ...s.accelRouteDisabled,
                                            routes[i].id,
                                          ];
                                    // 手动关闭单独记录：扩池迁移永不
                                    // 重开用户关掉的线路（P1-5）。
                                    s.accelRouteUserDisabled = v
                                        ? s.accelRouteUserDisabled
                                              .where((e) => e != routes[i].id)
                                              .toList()
                                        : [
                                            ...s.accelRouteUserDisabled,
                                            routes[i].id,
                                          ];
                                  });
                                  refresh();
                                },
                        ),
                        onPressed: () async {
                          // 需注册/自填条目点按先给操作菜单，其余上移。
                          if (routes[i].requiresRegistration ||
                              routes[i].isCustom) {
                            await _accelRouteActions(routes[i], refresh);
                            return;
                          }
                          if (i == 0) return;
                          _update((s) {
                            final order = List<String>.of(s.accelRouteOrder);
                            final idx = order.indexOf(routes[i].id);
                            if (idx > 0) {
                              order.insert(idx - 1, order.removeAt(idx));
                              s.accelRouteOrder = order;
                            }
                          });
                          refresh();
                        },
                      ),
                    DecorationListItem(
                      leading: const GlyphIcon(AppGlyphs.refresh),
                      title: Text(tr('恢复默认优先级', 'Restore default priority')),
                      subtitle: Text(
                        tr(
                          '免注册稳定线路优先、需注册排后，不稳定线路默认关闭',
                          'Stable no-registration routes first, registration last, unstable routes off by default',
                        ),
                      ),
                      onPressed: () {
                        _update((s) {
                          s.accelRouteOrder = defaultAccelRouteOrder(
                            s.mirrorOrder,
                          );
                          s.accelRouteDisabled = List.of(
                            defaultAccelRouteDisabled,
                          );
                          s.accelRouteUserDisabled = [];
                          s.accelManualRouteId = '';
                        });
                        refresh();
                      },
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _accelRouteActions(
    AccelRoute route,
    void Function() refresh,
  ) async {
    final labels = <String>[
      if (route.requiresRegistration)
        tr('打开官方注册/登录页', 'Open official sign-up / sign-in'),
      tr('填写加速地址', 'Set route address'),
      if (route.requiresRegistration)
        tr('填写服务密钥（可选）', 'Set service key (optional)'),
      tr('上移一位（提高优先级）', 'Move up (higher priority)'),
      tr('手动指定为首选线路', 'Pin as preferred route'),
    ];
    final chosen = await showChoiceSheet(
      context,
      title: route.name,
      labels: labels,
      current: -1,
    );
    if (chosen == null || !mounted) return;
    var idx = chosen;
    if (route.requiresRegistration) {
      if (idx == 0) {
        await openWeb(context, state, route.registerUrl, title: route.name);
        return;
      }
      idx--;
    }
    if (idx == 0) {
      final current = route.isCustom
          ? settings.accelCustomTemplate
          : (settings.accelServiceAddresses[route.id] ?? '');
      final v = await showAppInputDialog(
        context,
        title: tr('加速地址', 'Route address'),
        value: current,
        hintText: 'https://example.com/{url}',
        validator: (text) {
          final t = (text ?? '').trim();
          if (t.isEmpty) return null;
          return isValidAccelTemplate(t)
              ? null
              : tr(
                  '只接受 https 地址模板',
                  'Only https address templates are accepted',
                );
        },
      );
      if (v == null || !mounted) return;
      _update((s) {
        if (route.isCustom) {
          s.accelCustomTemplate = v.trim();
        } else {
          s.accelServiceAddresses = {
            ...s.accelServiceAddresses,
            route.id: v.trim(),
          };
        }
      });
      refresh();
      return;
    }
    idx--;
    if (route.requiresRegistration) {
      if (idx == 0) {
        final v = await showAppInputDialog(
          context,
          title: tr('服务密钥', 'Service key'),
          hintText: tr(
            '粘贴该服务的令牌/密钥，留空清除；不要填账号密码',
            'Paste the service token/key, empty to clear; never your password',
          ),
          // 密钥遮蔽（小改进 120）：prism SecretTextFormField
          // 遮蔽显示+密码键盘+关输入法学习，可点眼睛核对。
          obscureText: true,
        );
        if (v == null || !mounted) return;
        await state.setAccelServiceKey(route.id, v);
        refresh();
        return;
      }
      idx--;
    }
    if (idx == 0) {
      _update((s) {
        final order = List<String>.of(s.accelRouteOrder);
        final at = order.indexOf(route.id);
        if (at > 0) {
          order.insert(at - 1, order.removeAt(at));
          s.accelRouteOrder = order;
        }
      });
      refresh();
      return;
    }
    _update((s) => s.accelManualRouteId = route.id);
    refresh();
  }

  /// 镜像优先级半屏：全量目录逐项小字备注（地区/用途/状态），
  /// 点按上移一位、开关启停，至少保留一个开启；下载与搜索共用。
  Future<void> _mirrorPrioritySheet() async {
    final mirrors = await Api.instance.mirrors();
    if (!mounted) return;
    final byId = {for (final m in mirrors) m.id: m};
    await showSheet<void>(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final order = settings.mirrorOrder;
          final disabled = settings.mirrorDisabled;
          final enabledCount = order
              .where((id) => !disabled.contains(id))
              .length;
          return PrismScaffold(
            bar: prismBar(
              sheetContext,
              AppBar(
                leading: IconButton(
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  icon: const GlyphIcon(Glyphs.close),
                  tooltip: tr('关闭', 'Close'),
                ),
                title: Text(tr('镜像优先级', 'Mirror priority')),
                centerTitle: true,
              ),
            ),
            body: SectionsView(
              children: [
                generateSection(
                  title: tr(
                    '全部镜像（点按上移，开关启停）',
                    'Mirror all (tap to move up, switch to start and stop)',
                  ),
                  footer:
                      tr(
                        '共 ${order.length} 个，已开启 $enabledCount 个。下载按此顺序逐个尝试',
                        'There are ${order.length} in total, $enabledCount has been opened. Download and try one by one in this order',
                      ) +
                      tr(
                        '（最多 8 个后回退直连），搜索失败按此顺序切镜像（最多 6 个）。',
                        '(Up to 8 and then fall back to direct connection). If the search fails, mirrors will be cut in this order (up to 6).',
                      ) +
                      tr(
                        '公益镜像随时可能失效，备注含适配地区与状态；只代理公开链接，不带账号令牌。',
                        'The community mirror may expire at any time, and the remarks include the adaptation region and status; it only acts as a proxy for public links, without account tokens.',
                      ),
                  items: [
                    for (var i = 0; i < order.length; i++)
                      if (byId[order[i]] != null)
                        DecorationListItem(
                          leading: const GlyphIcon(AppGlyphs.link),
                          title: Text(
                            '${i + 1}. ${byId[order[i]]!.name}',
                            maxLines: 3,
                          ),
                          subtitle: Text(
                            '${byId[order[i]]!.region} · ${byId[order[i]]!.note}'
                            '${byId[order[i]]!.status.isNotEmpty ? tr(' · 探活 ${byId[order[i]]!.status}', '· Status: ${byId[order[i]]!.status}') : ''}'
                            '${i == 0 ? tr(' · 最高优先级', '·Highest priority') : tr(' · 点按上移一位', '· Tap to move up')}',
                            maxLines: 6,
                          ),
                          trailing: Switch(
                            value: !disabled.contains(order[i]),
                            onChanged: (v) {
                              if (!v && enabledCount <= 1) {
                                showBanner(
                                  sheetContext,
                                  tr(
                                    '至少保留一个镜像开启',
                                    'Keep at least one mirror open',
                                  ),
                                  error: true,
                                );
                                return;
                              }
                              _update((s) {
                                s.mirrorDisabled = v
                                    ? s.mirrorDisabled
                                          .where((e) => e != order[i])
                                          .toList()
                                    : [...s.mirrorDisabled, order[i]];
                                // 手动关闭单独记录：迁移永不重开
                                // （下载/搜索镜像池同口径，P1-5）。
                                s.mirrorUserDisabled = v
                                    ? s.mirrorUserDisabled
                                          .where((e) => e != order[i])
                                          .toList()
                                    : [...s.mirrorUserDisabled, order[i]];
                              });
                              setSheetState(() {});
                            },
                          ),
                          onPressed: i == 0
                              ? null
                              : () {
                                  _update((s) {
                                    final next = List<String>.of(s.mirrorOrder);
                                    final item = next.removeAt(i);
                                    next.insert(i - 1, item);
                                    s.mirrorOrder = next;
                                  });
                                  setSheetState(() {});
                                },
                        ),
                    DecorationListItem(
                      leading: const GlyphIcon(AppGlyphs.refresh),
                      title: Text(tr('恢复默认优先级', 'Restore default priority')),
                      subtitle: Text(
                        tr(
                              'EdgeOne → gh-proxy.org → 香港 → Fastly CDN → IPv6 → gh-proxy.com…，',
                              'EdgeOne → gh-proxy.org → Hong Kong → Fastly CDN → IPv6 → gh-proxy.com…,',
                            ) +
                            tr(
                              '近期可靠组开启、失效/未实测组关闭',
                              'Recently, the reliable group has been opened, and the invalid/untested group has been closed.',
                            ),
                      ),
                      onPressed: () {
                        _update((s) {
                          s.mirrorOrder = List.of(defaultMirrorOrder);
                          s.mirrorDisabled = List.of(defaultMirrorDisabled);
                          s.mirrorUserDisabled = [];
                        });
                        setSheetState(() {});
                      },
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final category = widget.category;
    if (category == null) return _home(context);
    final title = switch (category) {
      'download' => tr('下载与更新', 'Downloads & updates'),
      'mirror' => tr('镜像与加速', 'Mirrors & acceleration'),
      'library' => tr('应用库与识别', 'Library & recognition'),
      'advanced' => tr('高级与诊断', 'Advanced & diagnostics'),
      'tabs' => tr('侧边栏与首页', 'Sidebar & home'),
      'swipe' => tr('刷项目', 'Swipe projects'),
      'translate' => tr('翻译', 'Translation'),
      'data' => tr('数据管理', 'Data management'),
      'personalization' => tr('个性化数据', 'Personalization data'),
      'texture' => tr('质感', 'Texture'),
      'login' => tr('登录选项', 'Sign-in options'),
      'windows' => tr('Windows', 'Windows'),
      _ => tr('外观与个性化', 'Appearance & personalization'),
    };
    return PrismScaffold(
      showTopButton: false,
      bar: prismBar(
        context,
        AppBar(leading: const GlassBackButton(), title: Text(title)),
      ),
      body: SectionsView(children: [_categorySection(category)]),
    );
  }

  /// 设置主页：只留分类入口，点进二级页才是具体开关。
  Widget _home(BuildContext context) {
    Widget entry(
      Glyph glyph,
      String title,
      String subtitle,
      String category, [
      GlyphTone tone = GlyphTone.settings,
    ]) {
      void open() {
        // 横屏两页：左页点分类只换右页，不再推新页。
        if (_twoPane(context)) {
          setState(() => _landscapeCategory = category);
        } else {
          pushPage(
            context,
            () => SettingsPage(state: state, category: category),
          );
        }
      }

      // 设置不要左滑菜单：直接点按进入，箭头向右。
      return DecorationListItem(
        leading: GlyphIcon(glyph),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: const GlassChevron(),
        onPressed: open,
      );
    }

    final user = state.githubUser;
    // API 概览按登录账号缓存：登录/退出/切号后重查，
    // 未登录概览绝不残留上一个账号。
    final apiLogin = state.isLoggedIn ? user?.login : null;
    if (_apiOverviewLogin != apiLogin) {
      _apiOverviewLogin = apiLogin;
      _apiOverviewFuture = null;
    }
    // 收藏页快捷入口条件：收藏/我的开关关，或已登录（侧边栏
    // 收藏位已换成「我的」，收藏页改从这里打开）。
    final hasHiddenEntry =
        !settings.showSearchTab ||
        !settings.showLibraryTab ||
        !settings.showFavoritesTab ||
        !settings.showAboutTab ||
        !settings.showSwipeTab ||
        state.isLoggedIn;
    final sections = <Widget>[
      // 账号板块：独立置顶，与下方设置分类分开（lhj 定版）。
      // 登录后头像+名称直接显示在账号块；未登录显示登录入口。
      generateSection(
        title: tr('账号', 'Account'),
        items: [
          DecorationListItem(
            leading: Avatar(
              url: state.isLoggedIn ? (user?.avatarUrl ?? '') : '',
              cacheable: true,
              size: AppAvatarSize.list,
              radius: AppCorner.md,
              fallbackGlyph: AppGlyphs.person,
              showFrame: false,
            ),
            title: Text(
              state.isLoggedIn
                  ? ((user?.name.isNotEmpty ?? false)
                        ? user!.name
                        : (user?.login ?? tr('GitHub 账号', 'GitHub account')))
                  : tr('登录 GitHub', 'Sign in to GitHub'),
            ),
            subtitle: Text(
              state.isLoggedIn
                  ? tr(
                      '@${user?.login ?? ''} · 共 ${state.githubAccounts.length} 个账号，点进「我的」切换',
                      '@${user?.login ?? ''} · ${state.githubAccounts.length} account(s), open "My" to switch',
                    )
                  : tr(
                      '登录后收藏就是星标，未登录本地收藏',
                      'After logging in, the collection will be a star. If you are not logged in, the local collection will be displayed.',
                    ),
            ),
            trailing: const GlassChevron(),
            onPressed: () => state.isLoggedIn
                ? pushPage(
                    context,
                    () => PrismScaffold(
                      bar: prismBar(
                        context,
                        AppBar(title: Text(tr('我的', 'Me'))),
                      ),
                      body: ProfilePage(state: state),
                    ),
                  )
                : showGithubLogin(context, state),
          ),
          // 查询次数：已登录整行去掉（用户定版）；未登录只显示
          // 次数，不查账号、不显示仓库/关注者假数据。
          if (!state.isLoggedIn)
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.link),
              title: Text(tr('GitHub 查询次数', 'GitHub lookup allowance')),
              subtitle: FutureBuilder(
                future: _apiOverviewFuture ??= GithubRead.instance
                    .rateLimitOverview()
                    .catchError((_) => const <(String, int, int, int)>[]),
                builder: (context, snap) {
                  if (!snap.hasData) return Text(tr('正在获取…', 'Loading…'));
                  final limits = snap.data!;
                  String plainLimit(dynamic e) {
                    final name = switch (e.$1 as String) {
                      'core' => tr('普通查询', 'Regular lookups'),
                      'search' => tr('搜索', 'Search'),
                      'graphql' => tr('高级查询', 'Advanced lookups'),
                      _ => tr('查询', 'Lookups'),
                    };
                    final reset = e.$4 as int;
                    final when = reset > 0
                        ? () {
                            final t = DateTime.fromMillisecondsSinceEpoch(
                              reset * 1000,
                            );
                            final hh = t.hour.toString().padLeft(2, '0');
                            final mm = t.minute.toString().padLeft(2, '0');
                            return tr('，$hh:$mm 恢复', ', resets at $hh:$mm');
                          }()
                        : '';
                    return tr(
                      '$name还剩 ${e.$2} 次（最多 ${e.$3} 次$when）',
                      '$name: ${e.$2} left (max ${e.$3}$when)',
                    );
                  }

                  return Text(
                    limits.isEmpty
                        ? tr(
                            '暂时查不到，已改用网页数据',
                            'Cannot check right now; web data is used instead',
                          )
                        : limits.map(plainLimit).join('\n'),
                  );
                },
              ),
            ),
          // 登录选项二次界面（用户定版）：账号板块只留入口，
          // 点开进二级页再调三项，登录界面不显示。
          entry(
            AppGlyphs.person,
            tr('登录选项', 'Sign-in options'),
            tr(
              '授权码预填、跨设备二维码、令牌粘贴导入',
              'Device-code prefill, cross-device QR, PAT paste import',
            ),
            'login',
          ),
        ],
      ),
      // 外观与界面板块
      generateSection(
        title: tr('外观与界面', 'Appearance & interface'),
        items: [
          entry(
            AppGlyphs.star,
            tr('外观与个性化', 'Appearance & personalization'),
            tr(
              '主题、种子色、玻璃、减动画、启动页',
              'Theme, seed color, glass, subtraction animation, startup page',
            ),
            'appearance',
            GlyphTone.data,
          ),
          entry(
            AppGlyphs.star,
            tr('质感', 'Texture'),
            tr(
              '液态玻璃档位、图标框、减动画',
              'Liquid glass tier, icon frame, reduce motion',
            ),
            'texture',
            GlyphTone.data,
          ),
          entry(
            AppGlyphs.phone,
            tr('侧边栏与首页', 'Sidebar & home'),
            tr(
              '标签显示/独立搜索、启动默认页、发现默认分类',
              'Tag display/independent search, start default page, discover default categories',
            ),
            'tabs',
            GlyphTone.data,
          ),
          entry(
            AppGlyphs.settings,
            tr('Windows', 'Windows'),
            tr(
              '侧边栏、标题栏主题、托盘、快捷键、拖放',
              'Sidebar, title bar, tray, shortcuts, drag and drop',
            ),
            'windows',
            GlyphTone.system,
          ),
          entry(
            AppGlyphs.compass,
            tr('刷项目', 'Swipe projects'),
            tr(
              '专属设置：侧边栏显示、操作栏左右、个性化',
              'Dedicated: sidebar entry, actions side, personalization',
            ),
            'swipe',
            GlyphTone.data,
          ),
        ],
      ),
      // 功能板块
      generateSection(
        title: tr('功能', 'Features'),
        items: [
          entry(
            AppGlyphs.download,
            tr('下载与更新', 'Downloads & updates'),
            tr(
              '目标架构、自动检查、自动安装、加载失败等待',
              'Target architecture, automatic checking, automatic installation, mirroring, loading failure waiting',
            ),
            'download',
            GlyphTone.connection,
          ),
          entry(
            AppGlyphs.link,
            tr('镜像与加速', 'Mirrors & acceleration'),
            tr(
              '150 镜像、竞速选线、加速线路、探活、导入导出',
              '150 mirrors, line racing, accel routes, probing, import/export',
            ),
            'mirror',
            GlyphTone.connection,
          ),
          entry(
            AppGlyphs.link,
            tr('翻译', 'Translation'),
            tr(
              '引擎顺序与开关、浏览器翻译、翻译搜索',
              'Engine order and switches, browser translation, translation search',
            ),
            'translate',
            GlyphTone.connection,
          ),
          entry(
            AppGlyphs.compass,
            tr('应用库与识别', 'Library & recognition'),
            tr(
              '自动识别开关与识别结果',
              'Automatic recognition switch and recognition results',
            ),
            'library',
            GlyphTone.system,
          ),
        ],
      ),
      if (hasHiddenEntry)
        generateSection(
          title: tr('快捷入口', 'Shortcuts'),
          footer: tr(
            '已从侧边栏取消的页面在这里进入，可在「侧边栏与首页」恢复显示；登录后收藏页也在这里进入。',
            'Pages removed from the sidebar open here and can be restored in "Tab Bar & Home"; signed in, Favorites opens here too.',
          ),
          items: [
            if (!settings.showSearchTab)
              DecorationListItem(
                leading: const GlyphIcon(Glyphs.search),
                title: Text(tr('搜索', 'Search')),
                subtitle: Text(
                  tr('已从侧边栏取消，在这里进入', 'Hidden from sidebar; open here'),
                ),
                trailing: const GlassChevron(),
                // 与其他入口同一搜索页，不再外套一层标题栏造成双标题。
                onPressed: () => openSearchPage(context, state),
              ),
            if (!settings.showLibraryTab)
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.phone),
                title: Text(tr('应用库', 'Library')),
                subtitle: Text(
                  tr('已从侧边栏取消，在这里进入', 'Hidden from sidebar; open here'),
                ),
                trailing: const GlassChevron(),
                onPressed: () => pushPage(
                  context,
                  () => PrismScaffold(
                    bar: prismBar(
                      context,
                      AppBar(title: Text(tr('应用库', 'Library'))),
                    ),
                    body: InstalledPage(state: state),
                  ),
                ),
              ),
            if (!settings.showFavoritesTab || state.isLoggedIn)
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.star),
                title: Text(tr('收藏', 'Favorites')),
                subtitle: Text(
                  state.isLoggedIn && settings.showFavoritesTab
                      ? tr(
                          '登录后侧边栏显示「我的」，收藏页在这里进入',
                          'Signed in, the sidebar shows "Me"; open Favorites here',
                        )
                      : tr('已从侧边栏取消，在这里进入', 'Hidden from sidebar; open here'),
                ),
                trailing: const GlassChevron(),
                onPressed: () => pushPage(
                  context,
                  () => PrismScaffold(
                    bar: prismBar(
                      context,
                      AppBar(title: Text(tr('收藏', 'Favorites'))),
                    ),
                    body: FavoritesPage(
                      state: state,
                      onGoDiscover: () => Navigator.of(context).pop(),
                    ),
                  ),
                ),
              ),
            if (!settings.showSwipeTab)
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.compass),
                title: Text(tr('刷项目', 'Swipe projects')),
                subtitle: Text(
                  tr('已从侧边栏取消，在这里进入', 'Hidden from sidebar; open here'),
                ),
                trailing: const GlassChevron(),
                onPressed: () => pushPage(
                  context,
                  () => PrismScaffold(
                    showTopButton: false, // 刷项目不加置顶（设置进入同口径）
                    bar: prismBar(
                      context,
                      AppBar(title: Text(tr('刷项目', 'Swipe projects'))),
                    ),
                    body: SwipeFeedPage(state: state),
                  ),
                ),
              ),
            if (!settings.showAboutTab)
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.info),
                title: Text(tr('关于', 'About')),
                subtitle: Text(
                  tr('已从侧边栏取消，在这里进入', 'Hidden from sidebar; open here'),
                ),
                trailing: const GlassChevron(),
                onPressed: () =>
                    pushPage(context, () => AboutPage(state: state)),
              ),
          ],
        ),
      // 数据管理板块：单独列出，汇总各处数据（lhj 定版）。
      generateSection(
        title: tr('数据管理', 'Data management'),
        items: [
          entry(
            AppGlyphs.folder,
            tr('数据管理', 'Data management'),
            tr(
              '全备份与线路导入导出、下载缓存、已下载包、识别结果、搜索历史、待确认安装',
              'Full backup and route import/export, download cache, downloaded packages, recognition results, search history, pending installation',
            ),
            'data',
            GlyphTone.data,
          ),
        ],
      ),
      // 高级板块
      generateSection(
        title: tr('高级', 'Advanced'),
        items: [
          entry(
            AppGlyphs.log,
            tr('高级与诊断', 'Advanced & diagnostics'),
            tr(
              '预加载、帧率诊断、内置浏览器、启动引导',
              'Preloading, frame rate diagnostics, built-in browser, startup boot',
            ),
            'advanced',
            GlyphTone.settings,
          ),
        ],
      ),
      // 关于板块
      generateSection(
        title: tr('关于', 'About'),
        items: [
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.info),
            title: Text(tr('关于 GitApps', 'About GitApps')),
            subtitle: Text(
              state.hasSelfUpdate && !settings.hideUpdateHints
                  ? tr(
                      '有新版 ${state.selfUpdateTag} · 版本、开源出处与许可',
                      'There is a new version ${state.selfUpdateTag} · Version, open source source and license',
                    )
                  : tr(
                      '版本、开源出处与许可',
                      'Versions, open source provenance and licensing',
                    ),
            ),
            trailing: _dotChevron(
              context,
              state.hasSelfUpdate && !settings.hideUpdateHints,
            ),
            onPressed: () => pushPage(context, () => AboutPage(state: state)),
          ),
        ],
      ),
    ];
    // 设置搜索重做：顶部液态玻璃搜索框，输入即过滤分类入口
    // （标题/副标题/关键词），点结果直达对应分类；清空恢复全部。
    final query = _settingsQuery.trim().toLowerCase();
    final index = <(Glyph, String, String, String, String)>[
      (
        AppGlyphs.person,
        tr('登录选项', 'Sign-in options'),
        tr('授权码、二维码、令牌', 'Device code, QR, token'),
        'login',
        '登录 账号 令牌 二维码 login token',
      ),
      (
        AppGlyphs.star,
        tr('外观与个性化', 'Appearance'),
        tr('主题、种子色、玻璃', 'Theme, seed, glass'),
        'appearance',
        '主题 颜色 深色 浅色 theme color',
      ),
      (
        AppGlyphs.star,
        tr('质感', 'Texture'),
        tr('液态玻璃、图标', 'Glass, icons'),
        'texture',
        '玻璃 图标 glass icon',
      ),
      (
        AppGlyphs.phone,
        tr('侧边栏与首页', 'Sidebar & home'),
        tr('标签、列数、启动页', 'Tabs, columns, start'),
        'tabs',
        '标签 列数 首页 tab column',
      ),
      (
        AppGlyphs.compass,
        tr('刷项目', 'Swipe projects'),
        tr('刷项目专属设置', 'Swipe settings'),
        'swipe',
        '刷项目 推荐 swipe',
      ),
      (
        AppGlyphs.download,
        tr('下载与更新', 'Downloads & updates'),
        tr('线程、自动安装、删包', 'Threads, install, cleanup'),
        'download',
        '下载 线程 更新 安装 删除 download',
      ),
      (
        AppGlyphs.link,
        tr('镜像与加速', 'Mirrors & acceleration'),
        tr('镜像、竞速、导入导出', 'Mirrors, racing, import'),
        'mirror',
        '镜像 加速 导入 导出 mirror',
      ),
      (
        AppGlyphs.link,
        tr('翻译', 'Translation'),
        tr('翻译引擎与开关', 'Translation engines'),
        'translate',
        '翻译 语言 translate',
      ),
      (
        AppGlyphs.compass,
        tr('应用库与识别', 'Library & recognition'),
        tr('自动识别', 'Recognition'),
        'library',
        '应用库 识别 library',
      ),
      (
        AppGlyphs.folder,
        tr('数据管理', 'Data management'),
        tr('备份、导入导出、缓存', 'Backup, import, cache'),
        'data',
        '备份 导入 导出 数据 backup',
      ),
      (
        AppGlyphs.settings,
        tr('Windows', 'Windows'),
        tr('侧边栏、托盘、快捷键', 'Sidebar, tray, shortcuts'),
        'windows',
        'windows 侧边栏 托盘 快捷键 标题栏 sidebar tray shortcut',
      ),
      (
        AppGlyphs.log,
        tr('高级与诊断', 'Advanced'),
        tr('预加载、诊断', 'Preload, diagnostics'),
        'advanced',
        '高级 诊断 预加载 advanced',
      ),
    ];
    final searchBox = Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: GlassSurface(
        layer: GlassLayer.control,
        radius: AppCorner.full,
        clip: true,
        color: context.colorScheme.surfaceContainerHighest.withValues(
          alpha: 0.45,
        ),
        child: SearchField(
          controller: _settingsSearch,
          fill: const Color(0x00000000),
          hintText: tr('搜索设置', 'Search settings'),
          onChanged: (v) => setState(() => _settingsQuery = v),
        ),
      ),
    );
    if (query.isNotEmpty) {
      final hits = index
          .where((e) => '${e.$2} ${e.$3} ${e.$5}'.toLowerCase().contains(query))
          .toList();
      final resultSections = <Widget>[
        const SizedBox(height: 56),
        searchBox,
        if (hits.isEmpty)
          generateSection(
            title: tr('搜索结果', 'Results'),
            items: [
              DecorationListItem(
                leading: const GlyphIcon(Glyphs.search),
                title: Text(tr('没有匹配的设置', 'No matching settings')),
                subtitle: Text(tr('换个关键词试试', 'Try another keyword')),
              ),
            ],
          )
        else
          generateSection(
            title: tr('搜索结果', 'Results'),
            items: [for (final e in hits) entry(e.$1, e.$2, e.$3, e.$4)],
          ),
      ];
      if (!_twoPane(context)) return SectionsView(children: resultSections);
      Widget pane(List<Widget> children, ScrollController controller) =>
          SingleChildScrollView(
            controller: controller,
            padding: EdgeInsets.fromLTRB(
              16,
              context.contentTopPadding,
              16,
              32 + context.bottomInset,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          );
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(flex: 4, child: pane(resultSections, _leftScroll)),
          Expanded(
            flex: 6,
            child: pane([_categorySection(_landscapeCategory)], _rightScroll),
          ),
        ],
      );
    }
    // 搜索框排在顶部淡入层下方，静止时不被淡入遮挡。
    sections.insertAll(0, [const SizedBox(height: 56), searchBox]);
    if (!_twoPane(context)) return SectionsView(children: sections);
    // 横屏设置分两页、两页不联动（只有首页同时拖动）：
    // 左页分类入口、右页选中分类内容，各自独立滑动。
    Widget pane(List<Widget> children, ScrollController controller) =>
        SingleChildScrollView(
          controller: controller,
          padding: EdgeInsets.fromLTRB(
            16,
            context.contentTopPadding,
            16,
            32 + context.bottomInset,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(flex: 4, child: pane(sections, _leftScroll)),
        Expanded(
          flex: 6,
          child: pane([_categorySection(_landscapeCategory)], _rightScroll),
        ),
      ],
    );
  }

  Widget _windowsSection() {
    return generateSection(
      title: 'Windows',
      footer: tr(
        '快捷键：Ctrl+K/F 搜索、Ctrl+L 应用库、Ctrl+, 设置、Ctrl+B 侧边栏、Ctrl+Tab 切页。拖入配置文件导入、拖入 Windows 安装包安装。',
        'Shortcuts: Ctrl+K/F search, Ctrl+L library, Ctrl+, settings, Ctrl+B sidebar, Ctrl+Tab switch page. Drop config to import, drop Windows installer to install.',
      ),
      items: [
        _switchRow(
          glyph: AppGlyphs.settings,
          title: tr('侧边栏展开', 'Sidebar expanded'),
          subtitle: tr(
            '窄窗口自动折叠为图标，展开状态会记住',
            'Auto-collapses in narrow windows; state is remembered',
          ),
          value: settings.sidebarExpanded,
          onChanged: (v) => _update((x) => x.sidebarExpanded = v),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.settings),
          title: Text(tr('标题栏跟随主题', 'Title bar follows theme')),
          subtitle: Text(
            tr(
              '浅色、深色、纯黑与跟随系统同步到 Windows 标题栏',
              'Light, dark, pure black and system sync to the Windows title bar',
            ),
          ),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.settings),
          title: Text(tr('托盘与任务栏', 'Tray and taskbar')),
          subtitle: Text(
            tr(
              '托盘右键打开/退出，下载进度显示在任务栏',
              'Tray right-click to open/exit; download progress on taskbar',
            ),
          ),
        ),
      ],
    );
  }

  /// 登录选项二级页：授权码预填/跨设备二维码/令牌粘贴导入
  /// 三开关集中一处（用户定版二次界面），账号板块只留入口。
  Widget _loginSection() {
    return generateSection(
      title: tr('登录选项', 'Sign-in options'),
      footer: tr(
        '授权码预填打开授权页自动填好代码；跨设备二维码用另一台已登录设备相机/浏览器扫码确认；令牌只存本机。',
        'Prefill auto-fills the device code; cross-device QR is scanned by another signed-in device camera/browser; tokens stay on this device.',
      ),
      items: [
        _switchRow(
          glyph: AppGlyphs.person,
          title: tr('授权码预填', 'Prefill device code'),
          subtitle: tr(
            '打开授权页自动填好代码',
            'Auto-fill the code on the authorization page',
          ),
          value: settings.loginCodePrefill,
          onChanged: (v) => _update((s) => s.loginCodePrefill = v),
        ),
        _switchRow(
          glyph: AppGlyphs.person,
          title: tr('跨设备二维码授权', 'Cross-device QR sign-in'),
          subtitle: tr(
            '另一台已登录设备相机/浏览器扫码确认，本机自动完成',
            'Scan with another signed-in device camera/browser to confirm',
          ),
          value: settings.loginQrCode,
          onChanged: (v) => _update((s) => s.loginQrCode = v),
        ),
        _switchRow(
          glyph: AppGlyphs.person,
          title: tr('令牌粘贴导入', 'PAT paste import'),
          subtitle: tr('登录界面显示粘贴令牌入口', 'Show paste-token entry on sign-in'),
          value: settings.loginPatImport,
          onChanged: (v) => _update((s) => s.loginPatImport = v),
        ),
      ],
    );
  }

  /// 镜像与加速独立页：150 镜像、竞速选线、加速线路、
  /// 探活测速、导入导出集中一处，下载页不再重复。
  Widget _mirrorSection() {
    return generateSection(
      title: tr('镜像与加速', 'Mirrors & acceleration'),
      footer: tr(
        '下载先直连加镜像共 10 条竞速选最快主力，其余作备选；第三方镜像只代理公开链接，不带账号令牌。',
        'Downloads race direct plus mirrors (10 lines) and pick the fastest; third-party mirrors proxy public links only, never tokens.',
      ),
      items: [
        _switchRow(
          glyph: AppGlyphs.link,
          title: tr('下载镜像', 'Download mirror'),
          subtitle: settings.mirrorEnabled
              ? tr(
                  '当前首选：${settings.mirrorName.isEmpty ? tr('按优先级', 'By priority') : settings.mirrorName}（第三方镜像有完整性风险）',
                  'Current top choice: ${settings.mirrorName.isEmpty ? tr('按优先级', 'By priority') : settings.mirrorName} (Third-party mirrors have integrity risks)',
                )
              : tr(
                  '已关闭，只直连 GitHub（默认打开，下载停滞自动换镜像线路；镜像由第三方运营，有完整性风险）',
                  'Off: direct GitHub only (on by default; stalled downloads switch mirror lines automatically. Mirrors are third-party operated and carry integrity risks)',
                ),
          value: settings.mirrorEnabled,
          onChanged: (v) => _update((s) => s.mirrorEnabled = v),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.link),
          title: Text(tr('镜像优先级', 'Mirror priority')),
          subtitle: Text(
            tr(
                  '共 ${settings.mirrorOrder.length} 个镜像含各国适配备注，',
                  'A total of ${settings.mirrorOrder.length} images include country adaptation notes.',
                ) +
                tr(
                  '已开启 ${settings.mirrorOrder.where((id) => !settings.mirrorDisabled.contains(id)).length} 个；',
                  '${settings.mirrorOrder.where((id) => !settings.mirrorDisabled.contains(id)).length} has been opened;',
                ) +
                tr('下载与搜索共用此顺序', 'Download and search share this order'),
          ),
          trailing: const GlassChevron(),
          onPressed: _mirrorPrioritySheet,
        ),
        _switchRow(
          glyph: AppGlyphs.link,
          title: tr('搜索镜像自动切换', 'Auto-switch search mirrors'),
          subtitle: tr(
            '搜索无结果或联网失败时自动切镜像搜 GitHub；搜索词会经第三方镜像，关掉则只走后端与直连',
            'When the search has no results or fails to connect to the Internet, it will automatically switch to the mirror to search GitHub; the search terms will go through the third-party mirror. If it is turned off, only the backend and direct connection will be used.',
          ),
          value: settings.searchMirrorAuto,
          onChanged: (v) => _update((s) => s.searchMirrorAuto = v),
        ),
        // Private DNS 引导（beta34）：WebView 解析不走应用内
        // DoH，系统 Private DNS 是唯一能帮登录页解析的零代码
        // 手段；默认展示、可关闭，只引导复制、不强制，
        // 明示全系统影响。
        if (settings.privateDnsGuideShown)
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.link),
            title: Text(
              tr('私人 DNS 引导（登录页解析）', 'Private DNS guide (login page)'),
            ),
            subtitle: Text(
              tr(
                '点按复制 dns.alidns.com，到系统设置→网络→私人 DNS 填入（也可填 dot.pub）；对全系统所有应用生效，不只 GitApps，改前请知悉。能改善内置浏览器打开 GitHub 登录页的解析，不改不影响现有加速',
                'Tap to copy dns.alidns.com, then enter it in system Settings → Network → Private DNS (dot.pub also works). This affects all apps system-wide, not only GitApps. It can improve name resolution for the GitHub login page in the built-in browser; leaving it unchanged does not affect existing acceleration',
              ),
            ),
            trailing: const GlassChevron(),
            onPressed: () async {
              await Clipboard.setData(
                const ClipboardData(text: 'dns.alidns.com'),
              );
              if (mounted) {
                showBanner(
                  context,
                  tr(
                    '已复制 dns.alidns.com，请到系统设置→网络→私人 DNS 填入（全系统生效）',
                    'Copied dns.alidns.com. Enter it in system Settings → Network → Private DNS (applies system-wide)',
                  ),
                );
              }
            },
          ),
        _switchRow(
          glyph: AppGlyphs.link,
          title: tr('显示私人 DNS 引导', 'Show Private DNS guide'),
          subtitle: tr(
            '默认展示；关掉后不再显示上方引导卡片',
            'Shown by default; turn off to hide the guide card above',
          ),
          value: settings.privateDnsGuideShown,
          onChanged: (v) => _update((s) => s.privateDnsGuideShown = v),
        ),
        _switchRow(
          glyph: AppGlyphs.refresh,
          title: tr('镜像自动切换', 'Mirror automatic switching'),
          subtitle: tr(
            '镜像已启用时，下载失败自动换下一个镜像，最终回退直连；第三方镜像有完整性风险',
            'When the mirror is enabled, if the download fails, it will automatically switch to the next mirror and eventually fall back to direct connection; third-party mirrors have integrity risks.',
          ),
          value: settings.mirrorAutoSwitch,
          onChanged: (v) => _update((s) => s.mirrorAutoSwitch = v),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.importIcon),
          title: Text(
            tr('导入镜像/加速/翻译配置', 'Import mirror/accel/translation config'),
          ),
          subtitle: Text(
            tr(
              '文件或粘贴文本，预览后合并或替换；也可把配置文件分享到 GitApps 打开',
              'File or pasted text; preview then merge or replace. You can also share a config file to GitApps',
            ),
          ),
          trailing: const GlassChevron(),
          onPressed: _importRouteConfig,
        ),
        _switchRow(
          glyph: AppGlyphs.link,
          title: tr('GitHub 加速', 'GitHub acceleration'),
          subtitle: settings.accelEnabled
              ? tr(
                  '已开启 · ${settings.accelMode == accelModeFull ? tr('全部加速', 'Full') : tr('安全档', 'Safe')}',
                  'On: routes are speed-tested on entry including direct. Only this app is accelerated, no VPN is used, other apps are unaffected. Routes can see public download/search URLs',
                )
              : tr(
                  '默认安全档：只加速公开搜索/下载，登录不加速全直连；全部加速须弹窗警告确认后开启，含登录界面加速。关时不测速、不走加速线路',
                  'Safe by default: only public search/downloads accelerated, sign-in fully direct; Full acceleration needs warning-dialog confirmation and also accelerates sign-in',
                ),
          value: settings.accelEnabled,
          onChanged: (v) {
            _update((s) => s.accelEnabled = v);
            if (v) state.probeAcceleratorNow();
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.link),
          title: Text(tr('加速档位', 'Acceleration mode')),
          subtitle: Text(
            settings.accelMode == accelModeFull
                ? tr(
                    '全部加速：申请码、轮询与令牌也走加速线路（已确认风险），授权页永远直连官方，线路不支持时回退直连',
                    'Full: sign-in code, polling and token also use routes (risk confirmed); authorization page always direct; falls back to direct when unsupported',
                  )
                : tr(
                    '安全档：只加速公开搜索/下载/原始文件，登录与令牌永远直连 GitHub',
                    'Safe (default): only public search/download/raw; sign-in and token always go direct to GitHub',
                  ),
          ),
          trailing: const GlassChevron(),
          onPressed: _accelModeSheet,
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.link),
          title: Text(tr('加速线路与优先级', 'Acceleration routes & priority')),
          subtitle: Text(_accelCurrentSummary()),
          trailing: const GlassChevron(),
          onPressed: _accelRoutesSheet,
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.refresh),
          title: Text(tr('重新测速选线', 'Retest routes')),
          subtitle: Text(
            !settings.accelEnabled
                ? tr('先开启 GitHub 加速再测速', 'Turn on GitHub acceleration first')
                : state.accelProbing
                ? tr('测速中…', 'Testing…')
                : tr(
                    '含直连一起测延迟，自动选最优；直连够快优先直连',
                    'Tests latency including direct and picks the best; direct wins when fast enough',
                  ),
          ),
          onPressed: settings.accelEnabled && !state.accelProbing
              ? () async {
                  await state.probeAcceleratorNow(full: true);
                  if (mounted) setState(() {});
                }
              : null,
        ),
      ],
    );
  }

  Widget _downloadSection() {
    return generateSection(
      title: tr('下载与更新', 'Downloads & updates'),
      footer:
          tr(
            '自动更新按目标架构挑包：优先该架构，其次通用包；',
            'Automatically update and select packages based on the target architecture: give priority to this architecture, followed by general packages;',
          ) +
          tr(
            '只有其他架构时不乱下，会让你手动选。',
            'If you only choose other architectures, you will be asked to manually select them.',
          ),
      items: [
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: Text(tr('下载包系统', 'Download package platform')),
          trailing: GlassChevron(label: settings.downloadPlatform.packageLabel),
          onPressed: () => _pickDownloadPlatform(context),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.phone),
          title: Text(tr('目标架构', 'Target architecture')),
          trailing: GlassChevron(label: settings.targetArch.id),
          onPressed: () => _pickArch(context),
        ),
        _switchRow(
          glyph: AppGlyphs.update,
          title: tr('自动检查更新', 'Auto-check for updates'),
          subtitle: tr(
            '后台检查已关联应用与 GitApps 自身新版，只提示不自动下载',
            'Check the new version of the associated application and GitApps itself in the background, but only prompts that it will not be downloaded automatically.',
          ),
          value: settings.autoCheckUpdates,
          onChanged: (v) {
            _update((s) => s.autoCheckUpdates = v);
            // 联动门控：自动检查关则后台查装一并停，
            // 重开则按后台开关恢复登记。
            PlatformBridge.instance.setBackgroundAutoUpdate(
              v && settings.backgroundAutoUpdate,
            );
          },
        ),
        _switchRow(
          glyph: AppGlyphs.update,
          title: tr('预发布版更新', 'Pre-release updates'),
          subtitle: tr(
            '默认关；关时只推送正式版更新，预发布版不报更新（已装预发布版除外）',
            'Off by default; only stable updates are offered, pre-releases are not reported unless already on a pre-release',
          ),
          value: settings.allowPrereleaseUpdates,
          onChanged: (v) => _update((s) => s.allowPrereleaseUpdates = v),
        ),
        _switchRow(
          glyph: AppGlyphs.update,
          title: tr('关闭所有更新提示', 'Hide all update hints'),
          subtitle: tr(
            '开启后顶栏、侧边栏角标与关于页不再提示更新，只在应用库里显示可更新；检查更新照常进行',
            'When on, no update hints in the top bar, tab badge or About; updates show only in the Library. Checking still runs',
          ),
          value: settings.hideUpdateHints,
          onChanged: (v) => _update((s) => s.hideUpdateHints = v),
        ),
        _switchRow(
          glyph: AppGlyphs.download,
          title: tr(
            '下载完成自动安装',
            'Automatic installation after download is complete',
          ),
          subtitle: tr(
            '关掉后只下载，手动安装',
            'Only download after turning off, install manually',
          ),
          value: settings.autoInstall,
          onChanged: (v) => _update((s) => s.autoInstall = v),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: Text(tr('安装方式', 'Installation method')),
          subtitle: Text(
            tr(
              'EXE/MSI 提权打开系统安装器（UAC 确认），MSIX 用应用安装程序，ZIP/7Z 解压使用，便携版直接运行；静默参数只用已确证的，未知不猜',
              'EXE/MSI open the system installer elevated (UAC), MSIX uses App Installer, ZIP/7Z extract, portable runs directly; silent parameters only when verified',
            ),
          ),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: Text(tr('下载线程数', 'Download threads')),
          subtitle: Text(
            tr(
                  '${settings.downloadThreads} 线程（默认 16，上限 128）；小文件自动降连接，',
                  '${settings.downloadThreads} Threads (default 16, max 128); small files automatically drop connections.',
                ) +
                tr(
                  '线程过高可能被服务器限流或更耗电',
                  'If the number of threads is too high, the server may limit the current flow or consume more power.',
                ),
          ),
          onPressed: _editDownloadThreads,
          trailing: NumberStepperTrailing(
            value: settings.downloadThreads.toDouble(),
            valueLabel: '${settings.downloadThreads}',
            min: 1,
            max: 128,
            onChanged: (v) => _update((s) => s.downloadThreads = v.round()),
            onTapValue: _editDownloadThreads,
          ),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: Text(tr('同时下载应用数', 'Parallel downloads')),
          subtitle: Text(
            tr(
              '同时下载 ${settings.parallelDownloads} 个应用（默认 3，上限 5），超出排队；签名校验与拉起安装逐个进行',
              'Download ${settings.parallelDownloads} apps at once (default 3, max 5); extra downloads queue, verification and installs run one by one',
            ),
          ),
          trailing: NumberStepperTrailing(
            value: settings.parallelDownloads.toDouble(),
            valueLabel: '${settings.parallelDownloads}',
            min: 1,
            max: 5,
            onChanged: (v) => _update((s) => s.parallelDownloads = v.round()),
            onTapValue: () {},
          ),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.refresh),
          title: Text(tr('加载失败等待', 'Load-failure wait')),
          subtitle: Text(
            settings.loadFailureWaitSeconds == 0
                ? tr(
                    '当前 0 秒：联网失败立即显示加载失败',
                    'Current 0 seconds: If the network fails, the loading failure will be displayed immediately.',
                  )
                : tr(
                        '当前 ${settings.loadFailureWaitSeconds} 秒（默认 5 秒）：',
                        'Current ${settings.loadFailureWaitSeconds} seconds (default 5 seconds):',
                      ) +
                      tr(
                        '瞬时联网失败先自动重试，等满再显示加载失败',
                        'If the instantaneous connection fails, it will automatically retry and wait until it is full before displaying the loading failure.',
                      ),
          ),
          onPressed: _editLoadFailureWait,
          trailing: NumberStepperTrailing(
            value: settings.loadFailureWaitSeconds.clamp(0, 30).toDouble(),
            valueLabel: tr(
              '${settings.loadFailureWaitSeconds} 秒',
              '${settings.loadFailureWaitSeconds}s',
            ),
            min: 0,
            max: 30,
            onChanged: (v) =>
                _update((s) => s.loadFailureWaitSeconds = v.round()),
            onTapValue: _editLoadFailureWait,
          ),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: Text(
            tr('安装选择顺序（自动）', 'Installation selection order (automatic)'),
          ),
          subtitle: Text(
            settings.pickOrder.map((c) => pickCriteria[c] ?? c).join(' → '),
          ),
          trailing: const GlassChevron(),
          onPressed: () => _pickOrderSheet(context),
        ),
        _switchRow(
          glyph: AppGlyphs.refresh,
          title: tr(
            '后台自动下载安装（测试）',
            'Automatic download and installation in the background (Test)',
          ),
          subtitle: tr(
            '默认关；开启立即检查，后续检测到更新直接更新',
            'Off by default; enabling checks now, later updates install directly',
          ),
          value: settings.backgroundAutoUpdate,
          onChanged: (v) async {
            _update((s) {
              s.backgroundAutoUpdate = v;
              if (v) s.autoCheckUpdates = true;
            });
            final ok = await PlatformBridge.instance.setBackgroundAutoUpdate(
              v,
              immediateCheck: v,
            );
            if (!ok) {
              // 原生闹钟登记/取消失败：恢复原开关状态，不假成功。
              _update((s) => s.backgroundAutoUpdate = !v);
            }
            if (mounted) {
              showBanner(
                context,
                !ok
                    ? tr(
                        '后台自动更新设置失败，已恢复原状态',
                        'Failed to change background auto-update; previous state restored',
                      )
                    : v
                    ? tr(
                        '后台自动更新已开启，会立即检查一次',
                        'Background automatic updates are turned on and will be checked immediately.',
                      )
                    : tr(
                        '后台自动更新已关闭，后台任务已取消',
                        'Background automatic updates have been turned off and background tasks have been cancelled.',
                      ),
                error: !ok,
              );
            }
          },
        ),
        if (settings.backgroundAutoUpdate)
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.info),
            title: Text(tr('后台任务状态', 'Background task status')),
            subtitle: Text(
              tr(
                '查看定时任务登记与最近一次后台运行是否被系统限制',
                'Check whether the scheduled task is registered and whether the system limited the last background run',
              ),
            ),
            trailing: const GlassChevron(),
            onPressed: () async {
              final health = await PlatformBridge.instance.backgroundHealth();
              if (!mounted) return;
              if (health.isEmpty) {
                showBanner(
                  context,
                  tr(
                    '后台任务状态未知，请重新开关一次后台自动更新',
                    'Background task status unknown; toggle background auto-update off and on again',
                  ),
                  error: true,
                );
                return;
              }
              final scheduleError = '${health['scheduleError'] ?? ''}';
              final blockedAt = (health['startBlockedAt'] as num?) ?? 0;
              final timedOutAt = (health['timedOutAt'] as num?) ?? 0;
              final String message;
              final bool isError;
              if (!settings.autoCheckUpdates) {
                message = tr(
                  '自动检查更新已关闭，后台任务不会检查或安装；打开自动检查更新后恢复',
                  'Automatic update checks are off, so the background task will not check or install; turn them on to resume',
                );
                isError = true;
              } else if (scheduleError.isNotEmpty) {
                message = tr(
                  '后台定时任务登记失败（$scheduleError），请重新开关一次后台自动更新',
                  'Background task registration failed ($scheduleError); toggle background auto-update off and on again',
                );
                isError = true;
              } else if (blockedAt > 0) {
                message = tr(
                  '后台启动曾被系统拒绝（${health['startBlockedWhy'] ?? ''}），请允许后台运行并豁免电池优化',
                  'The system refused a background start (${health['startBlockedWhy'] ?? ''}); allow background running and exempt battery optimization',
                );
                isError = true;
              } else if (timedOutAt > 0) {
                message = tr(
                  '后台任务曾被系统时长上限收掉，下一轮定时任务会自动补跑',
                  'The system stopped a background run at its time limit; the next scheduled run will retry automatically',
                );
                isError = false;
              } else {
                message = tr(
                  '后台定时任务已登记，未发现被系统限制的记录',
                  'Background task is registered; no system restriction recorded',
                );
                isError = false;
              }
              showBanner(context, message, error: isError);
            },
          ),
      ],
    );
  }

  /// 安装选择顺序调整：点一项上移一位，顺序真实生效并持久化。
  Future<void> _pickOrderSheet(BuildContext context) async {
    var order = List<String>.of(settings.pickOrder);
    await showSheet<void>(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => PrismScaffold(
          bar: prismBar(
            sheetContext,
            AppBar(
              leading: IconButton(
                onPressed: () => Navigator.of(sheetContext).pop(),
                icon: const GlyphIcon(Glyphs.close),
                tooltip: tr('关闭', 'Close'),
              ),
              title: Text(tr('安装选择顺序', 'Installation selection sequence')),
              centerTitle: true,
            ),
          ),
          body: SectionsView(
            children: [
              generateSection(
                title: tr(
                  '点一项上移（越靠前优先级越高）',
                  'Click an item to move it up (the higher it is, the higher the priority)',
                ),
                footer:
                    tr(
                      '默认自动按此顺序挑包；改动立即生效，',
                      'By default, packages are automatically picked in this order; changes take effect immediately.',
                    ) +
                    tr(
                      '应用库一键更新与详情下载都按新顺序。',
                      'One-click update of the library and detailed downloads are in the new order.',
                    ),
                items: [
                  for (var i = 0; i < order.length; i++)
                    DecorationListItem(
                      title: Text(
                        '${i + 1}. ${pickCriteria[order[i]] ?? order[i]}',
                      ),
                      subtitle: Text(
                        i == 0
                            ? tr('最高优先级', 'Highest priority')
                            : tr('点按上移一位', 'Tap to move up'),
                      ),
                      trailing: i == 0
                          ? null
                          : const GlyphIcon(
                              AppGlyphs.arrowUp,
                              size: AppIconSize.sm,
                            ),
                      onPressed: i == 0
                          ? null
                          : () {
                              setSheetState(() {
                                final item = order.removeAt(i);
                                order.insert(i - 1, item);
                              });
                              _update((s) => s.pickOrder = List.of(order));
                              state.invalidateUpdateCache();
                            },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 翻译配置页：引擎顺序/开关真配置，翻译链按此走，改动即时生效。
  Widget _translateSection() {
    final order = settings.translateEngineOrder;
    final disabled = settings.translateEngineDisabled;
    return SectionColumn(
      children: [
        generateSection(
          title: tr('翻译功能', 'Translation'),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.compass),
              title: Text(tr('翻译目标语言', 'Translate to')),
              subtitle: Text(
                settings.translateTarget == 'auto'
                    ? '${translateTargetOptions['auto']} · ${Translator.instance.targetLabel}'
                    : translateTargetOptions[settings.translateTarget] ??
                          settings.translateTarget,
              ),
              trailing: GlassChevron(
                label:
                    translateTargetOptions[settings.translateTarget] ??
                    settings.translateTarget,
              ),
              onPressed: () async {
                final keys = translateTargetOptions.keys.toList();
                final i = await showChoiceSheet(
                  context,
                  title: tr('翻译目标语言', 'Translate to'),
                  labels: [for (final k in keys) translateTargetOptions[k]!],
                  current: keys
                      .indexOf(settings.translateTarget)
                      .clamp(0, keys.length - 1),
                );
                if (i != null) {
                  _update((st) {
                    st.translateTarget = keys[i];
                    // 顺序未手动调过时，按新目标语种特调引擎链
                    // （手动调过的顺序不覆盖）。
                    if (isDefaultTranslateOrder(st.translateEngineOrder)) {
                      final resolved = resolveTranslateTarget(
                        st.translateTarget,
                        st.language,
                        L10n.systemLocale.languageCode,
                        L10n.systemLocale.countryCode ?? '',
                      );
                      st.translateEngineOrder = recommendedTranslateEngineOrder(
                        resolved,
                      );
                    }
                  });
                }
              },
            ),
            _switchRow(
              glyph: AppGlyphs.link,
              title: tr('自动翻译', 'Auto-translate'),
              subtitle: tr(
                '总开关，默认开：所有界面自动译为${Translator.instance.targetLabel}；关掉后各分项都不自动译，手动翻译仍可用',
                'Master switch, on by default: auto-translate everywhere; manual translation still works when off',
              ),
              value: settings.autoTranslate,
              onChanged: (v) => _update((s) => s.autoTranslate = v),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.translate),
              title: Text(tr('自定义 AI 翻译', 'Custom AI translation')),
              subtitle: Text(
                settings.aiTranslateEnabled
                    ? '${settings.aiModel} · ${settings.aiBaseUrl}'
                    : tr(
                        '默认关：填 OpenAI 兼容 base_url/模型/密钥后作链尾兜底，密钥只存本机',
                        'Off by default: OpenAI-compatible base_url/model/key as fallback; key stays on this device',
                      ),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Switch(
                    value: settings.aiTranslateEnabled,
                    onChanged: (v) {
                      final configured =
                          settings.aiBaseUrl.trim().isNotEmpty &&
                          settings.aiModel.trim().isNotEmpty &&
                          state.aiTranslateKey.trim().isNotEmpty;
                      if (v && !configured) {
                        _aiTranslateDialog();
                        return;
                      }
                      _update((s) => s.aiTranslateEnabled = v);
                    },
                  ),
                  const GlassChevron(),
                ],
              ),
              onPressed: _aiTranslateDialog,
            ),
            _switchRow(
              glyph: AppGlyphs.translate,
              title: tr('顶栏翻译按钮（测试）', 'Top bar translation button (Test)'),
              subtitle: tr(
                '顶栏右侧的翻译按钮，默认关闭；开启后发现/搜索/收藏等标签页卡片简介才翻译，关闭恢复原文，也可直接点顶栏按钮开关',
                'Button at the right of the top bar, off by default; when on, card descriptions on tab pages are translated, when off the original shows',
              ),
              value: settings.tabBarTranslate,
              onChanged: (v) => _update((s) {
                s.tabBarTranslate = v;
                if (v) {
                  s.autoTranslate = true;
                  s.autoTranslateCards = true;
                }
              }),
            ),
            _switchRow(
              glyph: AppGlyphs.compass,
              title: tr('列表卡片简介', 'List card descriptions'),
              subtitle: tr(
                '发现/搜索/收藏/星标等列表卡片简介翻译；还需开启上方顶栏翻译按钮（默认关）',
                'Auto-translate descriptions on Discover/Search/Favorites cards',
              ),
              value: settings.autoTranslateCards,
              onChanged: (v) => _update((s) {
                s.autoTranslateCards = v;
                if (v) s.autoTranslate = true; // 分项依赖总开关，联动开
              }),
            ),
            _switchRow(
              glyph: AppGlyphs.refresh,
              title: tr('预翻译', 'Pre-translation'),
              subtitle: tr(
                '默认开：预加载到的卡片简介提前低优先翻译，滚动到时已是中文；范围随预加载档位联动，预加载多少就预翻译多少，慢网自动降级',
                'On by default: preloaded card descriptions are translated ahead at low priority; range follows the preload tier and downgrades on weak networks',
              ),
              value: settings.pretranslateEnabled,
              onChanged: (v) => _update((s) => s.pretranslateEnabled = v),
            ),
            _switchRow(
              glyph: AppGlyphs.star,
              title: tr('详情页简介', 'Detail description'),
              subtitle: tr(
                '进仓库详情自动翻译简介，默认开；可点「恢复原文」切回',
                'Auto-translate the repo description on the detail page',
              ),
              value: settings.autoTranslateDetail,
              onChanged: (v) => _update((s) {
                s.autoTranslateDetail = v;
                if (v) s.autoTranslate = true; // 分项依赖总开关，联动开
              }),
            ),
            _switchRow(
              glyph: AppGlyphs.refresh,
              title: tr('更新内容', 'Release notes'),
              subtitle: tr(
                '详情页更新内容自动翻译，默认开；可切回原文',
                'Auto-translate release notes on the detail page',
              ),
              value: settings.autoTranslateNotes,
              onChanged: (v) => _update((s) {
                s.autoTranslateNotes = v;
                if (v) s.autoTranslate = true; // 分项依赖总开关，联动开
              }),
            ),
            _switchRow(
              glyph: AppGlyphs.link,
              title: tr('主题标签', 'Topic tags'),
              subtitle: tr(
                '详情页与相关推荐的主题小标签翻译，默认开启；点按标签仍按原标签搜索',
                'Auto-translate topic tags; tapping still searches the original tag',
              ),
              value: settings.autoTranslateTopics,
              onChanged: (v) => _update((s) {
                s.autoTranslateTopics = v;
                if (v) s.autoTranslate = true; // 分项依赖总开关，联动开
              }),
            ),
            _switchRow(
              glyph: AppGlyphs.link,
              title: tr('浏览器网页', 'Browser pages'),
              subtitle: tr(
                '内置浏览器页面自动译为${Translator.instance.targetLabel}，默认开，也可在浏览器菜单开关',
                'Auto-translate built-in browser pages; also toggleable in the browser menu',
              ),
              value: settings.browserTranslate,
              onChanged: (v) => _update((s) {
                s.browserTranslate = v;
                if (v) s.autoTranslate = true; // 分项依赖总开关，联动开
              }),
            ),
            _switchRow(
              glyph: Glyphs.search,
              title: tr('翻译搜索', 'Translated search'),
              subtitle: tr(
                '母语词扩展英文再搜（如下载器→downloader），默认开',
                'Expand native-language words to English when searching',
              ),
              value: settings.translationSearch,
              onChanged: (v) => _update((s) {
                s.translationSearch = v;
                if (v) s.autoTranslate = true; // 分项依赖总开关，联动开
              }),
            ),
          ],
        ),
        generateSection(
          title: tr(
            '翻译引擎（点按上移，开关启停）',
            'Translation engine (tap to move up, switch to start and stop)',
          ),
          footer:
              tr(
                '已按目标语种（${Translator.instance.targetLabel}）特调默认顺序：',
                'The default order has been specially adjusted according to the target language (${Translator.instance.targetLabel}):',
              ) +
              tr(
                '译中文国内引擎优先，译其他语种国际多语种引擎优先。',
                'Domestic engines for Chinese translation are given priority, and international multilingual engines for translation into other languages are given priority.',
              ) +
              tr(
                '仓库简介/更新内容与浏览器翻译按此顺序逐个尝试，失败自动切下一个，',
                'Repository introduction/update content and browser translation are tried one by one in this order. If it fails, the next one will be automatically cut.',
              ) +
              tr(
                '界面标注实际命中引擎。全部免费免配置，不带账号与令牌。至少保留一个开启。',
                'Interface annotation actually hits the engine. All free and configuration-free, no account or token required. Leave at least one open.',
              ) +
              tr(
                '打开软件时会后台测速各类翻译，未手动调过顺序时优先用测速最快的；手动调过顺序则按你的顺序。',
                'On opening the app, translation engines are speed-tested in the background and the fastest is preferred unless you have manually reordered them.',
              ),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.importIcon),
              title: Text(
                tr('导入镜像/加速/翻译配置', 'Import mirror/accel/translation config'),
              ),
              subtitle: Text(
                tr(
                  '文件或粘贴文本，预览后合并或替换；也可把配置文件分享到 GitApps 打开',
                  'File or pasted text; preview then merge or replace. You can also share a config file to GitApps',
                ),
              ),
              trailing: const GlassChevron(),
              onPressed: _importRouteConfig,
            ),

            for (var i = 0; i < order.length; i++)
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.link),
                title: Text(
                  '${i + 1}. ${translateEngineLabels[order[i]] ?? order[i]}',
                ),
                subtitle: Text(
                  '${translateEngineNotes[order[i]] ?? ''}'
                  '${Translator.instance.latencyMs[order[i]] != null ? tr(' · 上次测速 ${Translator.instance.latencyMs[order[i]]} 毫秒', ' · Last speed test ${Translator.instance.latencyMs[order[i]]} ms') : ''}'
                  '${Translator.instance.nodeHealth[order[i]] != null ? tr(' · 成功率 ${(Translator.instance.nodeHealth[order[i]]!.successRate * 100).round()}%', ' · Success ${(Translator.instance.nodeHealth[order[i]]!.successRate * 100).round()}%') : ''}'
                  '${Translator.instance.lastSuccessfulEngine == order[i] ? tr(' · 当前节点', ' · Current node') : ''}'
                  '${i == 0 ? tr(' · 最高优先级', '·Highest priority') : tr(' · 点按上移一位', '· Tap to move up')}',
                ),
                trailing: Switch(
                  value: !disabled.contains(order[i]),
                  onChanged: (v) {
                    if (!v &&
                        resolveTranslateEngines(order, [
                          ...disabled,
                          order[i],
                        ]).isEmpty) {
                      showBanner(
                        context,
                        tr(
                          '至少保留一个翻译引擎开启',
                          'Keep at least one translation engine open',
                        ),
                        error: true,
                      );
                      return;
                    }
                    _update((s) {
                      s.translateEngineDisabled = v
                          ? s.translateEngineDisabled
                                .where((e) => e != order[i])
                                .toList()
                          : [...s.translateEngineDisabled, order[i]];
                    });
                  },
                ),
                onPressed: i == 0
                    ? null
                    : () => _update((s) {
                        final next = List<String>.of(s.translateEngineOrder);
                        final item = next.removeAt(i);
                        next.insert(i - 1, item);
                        s.translateEngineOrder = next;
                      }),
              ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.refresh),
              title: Text(
                tr(
                  '按目标语种恢复推荐顺序',
                  'Restore recommendation order by target language',
                ),
              ),
              subtitle: Text(
                tr(
                  '${recommendedTranslateEngineOrder(Translator.instance.target).map((id) => translateEngineLabels[id] ?? id).join(' → ')}，全部开启',
                  '${recommendedTranslateEngineOrder(Translator.instance.target).map((id) => translateEngineLabels[id] ?? id).join(' → ')}, all enabled',
                ),
              ),
              onPressed: () => _update((s) {
                s.translateEngineOrder = recommendedTranslateEngineOrder(
                  Translator.instance.target,
                );
                s.translateEngineDisabled = [];
              }),
            ),
          ],
        ),
      ],
    );
  }

  /// 个性化数据页：画像类别推断/手动类型/暂停学习/清除、
  /// 兴趣权重、安装卸载记录、侧边操作栏左右。
  /// 全部只存本机不外发。
  Widget _personalizationSection() {
    final profile = state.recoProfile;
    final types = profile.categoryUserTypes(DateTime.now());
    String typeLabel(RecoCategoryUserType t) => switch (t) {
      RecoCategoryUserType.ordinarySatisfied => tr(
        '普通满足型（同类少推）',
        'Satisfied (fewer alternatives)',
      ),
      RecoCategoryUserType.ordinaryShopping => tr(
        '选购型（正常给替代品）',
        'Shopping (alternatives shown)',
      ),
      RecoCategoryUserType.hobbyist => tr('爱好者', 'Hobbyist'),
      RecoCategoryUserType.professional => tr(
        '专业/收藏型（同类照推）',
        'Professional/collector',
      ),
      RecoCategoryUserType.reviewer => tr('测评型', 'Reviewer'),
      RecoCategoryUserType.dissatisfied => tr(
        '不满意型（同类减半）',
        'Dissatisfied (fewer alternatives)',
      ),
    };
    final metrics = profile.metrics;
    return generateSection(
      title: tr('个性化数据', 'Personalization data'),
      footer: tr(
        '画像、权重与记录只存本机不外发；关闭个性化或新版推荐后停止记录但保留数据，清除后冷启动重建。',
        'Profile, weights and records stay on-device; turning personalization or the new recommender off stops recording but keeps data; clearing rebuilds from cold start.',
      ),
      items: [
        _switchRow(
          glyph: AppGlyphs.compass,
          title: tr('个性化推荐', 'Personalized recommendations'),
          // 副标题与开关同口径：两个字段同开才算已开启，
          // 与外观页同一文案，不一处说开一处说关。
          subtitle:
              settings.personalizedRecommend && settings.recommendV2Enabled
              ? tr(
                  '已开启：按话题、作者、语言与你的停留/星标在本机排序，不外发',
                  'On: ranked on-device by topics, author, language, dwell and stars; never sent',
                )
              : tr(
                  '已关闭：相关推荐只按热门与新鲜度排序，停止记录',
                  'Off: related ranked by popularity and freshness only, recording stops',
                ),
          value: settings.personalizedRecommend && settings.recommendV2Enabled,
          onChanged: (v) {
            // 两个性化推荐集成一个按钮（用户定版，默认开启）：
            // 个性化推荐+新版算法同开同关，字段保留兼容旧数据。
            _update((s) {
              s.personalizedRecommend = v;
              s.recommendV2Enabled = v;
            });
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.compass),
          title: Text(tr('刷项目数据板块', 'Swipe data panel')),
          subtitle: Text(
            settings.swipeChartMode == 'notes'
                ? tr('更新公告', 'Release notes')
                : tr('星标与提交曲线', 'Star & commit chart'),
          ),
          trailing: GlassChevron(
            label: settings.swipeChartMode == 'notes'
                ? tr('更新公告', 'Notes')
                : tr('曲线', 'Chart'),
          ),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('刷项目数据板块', 'Swipe data panel'),
              labels: [
                tr('星标与提交曲线', 'Star & commit chart'),
                tr('更新公告', 'Release notes'),
              ],
              current: settings.swipeChartMode == 'notes' ? 1 : 0,
            );
            if (i != null) {
              _update((s) => s.swipeChartMode = i == 1 ? 'notes' : 'curve');
            }
          },
        ),
        for (final (title, value, set) in <(String, bool, void Function(bool))>[
          (
            tr('刷项目显示关键数字', 'Swipe: key stats'),
            settings.swipeShowStats,
            (v) => _update((s) => s.swipeShowStats = v),
          ),
          (
            tr('刷项目显示数据板块', 'Swipe: data panel'),
            settings.swipeShowChart,
            (v) => _update((s) => s.swipeShowChart = v),
          ),
          (
            tr('刷项目显示详细格', 'Swipe: detail grid'),
            settings.swipeShowDetail,
            (v) => _update((s) => s.swipeShowDetail = v),
          ),
        ])
          _switchRow(
            glyph: AppGlyphs.compass,
            title: title,
            subtitle: tr(
              '关掉后其余板块自动撑满，不留空洞',
              'Other panels expand to fill, no holes',
            ),
            value: value,
            onChanged: set,
          ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.compass),
          title: Text(tr('刷项目板块编辑', 'Edit swipe panels')),
          subtitle: Text(tr('拖动排序，开关增删板块', 'Drag to reorder, toggle panels')),
          trailing: const GlassChevron(),
          onPressed: () =>
              pushPage(context, () => _SwipeBlockEditPage(state: state)),
        ),
        _switchRow(
          glyph: AppGlyphs.compass,
          title: tr('更新公告完全显示', 'Full release notes'),
          subtitle: tr(
            '更新公告完全显示；关：直接省略不可滑动',
            'Show full notes; off: ellipsize, no scrolling',
          ),
          value: settings.fullReleaseNotesInReco,
          onChanged: (v) => _update((s) => s.fullReleaseNotesInReco = v),
        ),
        _switchRow(
          glyph: AppGlyphs.compass,
          title: tr('横屏悬浮按钮', 'Landscape floating buttons'),
          subtitle: tr(
            '默认关；横屏个性化/翻译悬浮按钮显示，单指这个；关后横屏无顶栏也无悬浮',
            'Off by default; show floating Personal/Translate buttons in landscape only',
          ),
          value: settings.showFloatingTopButtons,
          onChanged: (v) => _update((s) => s.showFloatingTopButtons = v),
        ),
        _switchRow(
          glyph: AppGlyphs.pause,
          title: tr('暂停学习', 'Pause learning'),
          subtitle: tr(
            '开：不记录新行为，现有画像保留',
            'On: no new behavior recorded, profile kept',
          ),
          value: profile.pausedLearning,
          onChanged: (v) {
            state.recoSetPaused(v);
            setState(() {});
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.compass),
          title: Text(tr('推荐页操作栏位置', 'Recommendation actions side')),
          subtitle: Text(
            settings.recoActionSide == 'left'
                ? tr('左侧（左撇子）', 'Left side')
                : tr('右侧（右撇子）', 'Right side'),
          ),
          trailing: GlassChevron(
            label: settings.recoActionSide == 'left'
                ? tr('左侧', 'Left')
                : tr('右侧', 'Right'),
          ),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('推荐页操作栏位置', 'Recommendation actions side'),
              labels: [tr('右侧', 'Right'), tr('左侧', 'Left')],
              current: settings.recoActionSide == 'left' ? 1 : 0,
            );
            if (i != null) {
              _update((s) => s.recoActionSide = i == 1 ? 'left' : 'right');
            }
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.person),
          title: Text(tr('兴趣标签（前五）', 'Top interest tags')),
          subtitle: Text(
            profile.topInterestTags(DateTime.now()).isEmpty
                ? tr(
                    '暂无画像，刷相关推荐/安装软件后生成',
                    'No profile yet; browse Related or install apps',
                  )
                : profile
                      .topInterestTags(DateTime.now())
                      .map((t) => t.label)
                      .join('、'),
          ),
        ),
        for (final e
            in (types.entries.toList()..sort(
                  (a, b) => profile
                      .categoryWeight(b.key, DateTime.now())
                      .compareTo(profile.categoryWeight(a.key, DateTime.now())),
                ))
                .take(5))
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.compass),
            title: Text(categoryZhName(e.key)),
            subtitle: Text(
              '${typeLabel(e.value)}${profile.manualCategoryType.containsKey(e.key) ? tr('（手动）', ' (manual)') : ''}',
            ),
            trailing: const GlassChevron(),
            onPressed: () async {
              final labels = [
                tr('自动推断', 'Automatic'),
                for (final t in RecoCategoryUserType.values) typeLabel(t),
                tr('删除该类别画像', 'Delete this category'),
              ];
              final i = await showChoiceSheet(
                context,
                title: categoryZhName(e.key),
                labels: labels,
                current: (profile.manualCategoryType[e.key]?.index ?? -1) + 1,
              );
              if (i == null) return;
              if (i == 0) {
                state.recoSetManualType(e.key, null);
              } else if (i <= RecoCategoryUserType.values.length) {
                state.recoSetManualType(
                  e.key,
                  RecoCategoryUserType.values[i - 1],
                );
              } else {
                state.recoDeleteCategory(e.key);
              }
              if (mounted) setState(() {});
            },
          ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.star),
          title: Text(tr('兴趣权重（旧版）', 'Interest weights (legacy)')),
          subtitle: Text(
            settings.recommendTopicWeights.isEmpty
                ? tr('暂无（新版画像不迁移旧权重）', 'None (not migrated)')
                : settings.recommendTopicWeights.entries
                      .take(8)
                      .map(
                        (e) =>
                            '${e.key} ${e.value > 0 ? '+' : ''}${e.value.toStringAsFixed(1)}',
                      )
                      .join('、'),
          ),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.log),
          title: Text(tr('安装/卸载记录', 'Install/uninstall records')),
          subtitle: Text(
            [
                  ...settings.installRecords.take(5),
                  ...settings.uninstallRecords
                      .take(5)
                      .map((r) => '${tr('卸载', 'Uninstalled')} $r'),
                ].join('\n').isEmpty
                ? tr('暂无记录', 'No records')
                : [
                    ...settings.installRecords.take(5),
                    ...settings.uninstallRecords
                        .take(5)
                        .map((r) => '${tr('卸载', 'Uninstalled')} $r'),
                  ].join('\n'),
          ),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.info),
          title: Text(tr('推荐效果（本机）', 'Recommendation metrics (local)')),
          subtitle: Text(
            '${tr('曝光', 'Impressions')} ${metrics.impressions} · '
            '${tr('点开率', 'Click rate')} ${(metrics.clickRate * 100).toStringAsFixed(1)}% · '
            '${tr('下载转化', 'Download conversion')} ${(metrics.downloadConversion * 100).toStringAsFixed(1)}% · '
            '${tr('秒卸率', 'Quick-uninstall rate')} ${(metrics.secUninstallRate * 100).toStringAsFixed(1)}%',
          ),
        ),
        for (final author in profile.hiddenAuthors.toList()..sort())
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.person),
            title: Text(tr('已隐藏作者 $author', 'Hidden author $author')),
            subtitle: Text(
              tr('点按撤销隐藏，恢复推荐该作者', 'Tap to unhide and recommend again'),
            ),
            trailing: const GlyphIcon(AppGlyphs.minus),
            onPressed: () {
              state.recoUnhideAuthor(author);
              setState(() {});
            },
          ),
        for (final topic in profile.hiddenTopics.toList()..sort())
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.compass),
            title: Text(
              tr(
                '已隐藏类别 ${categoryZhName(topic)}',
                'Hidden category ${categoryZhName(topic)}',
              ),
            ),
            subtitle: Text(
              tr('点按撤销隐藏，恢复推荐这类软件', 'Tap to unhide this category'),
            ),
            trailing: const GlyphIcon(AppGlyphs.minus),
            onPressed: () {
              state.recoUnhideTopic(topic);
              setState(() {});
            },
          ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.trash),
          title: Text(tr('清除个性化数据', 'Clear personalization data')),
          subtitle: Text(
            tr(
              '清除画像与旧权重，冷启动重建；安装/收藏不受影响',
              'Clears profile and legacy weights; installs/favorites kept',
            ),
          ),
          onPressed: () async {
            // 清除不可恢复：先二次确认，取消不清除。
            final ok = await showConfirmDialog(
              context,
              title: tr('清除个性化数据', 'Clear personalization data'),
              body: tr(
                '将清除画像、兴趣权重与旧权重，之后冷启动重建；安装/收藏不受影响。此操作不可恢复，确定清除？',
                'This clears your profile and interest weights and rebuilds from cold start; installs/favorites are kept. This cannot be undone. Clear now?',
              ),
              confirmLabel: tr('清除', 'Clear'),
              destructive: true,
            );
            if (ok != true || !mounted) return;
            state.recoClearProfile();
            setState(() {});
          },
        ),
      ],
    );
  }

  Widget _appearanceSection({bool textureOnly = false}) {
    const themeModes = ['system', 'light', 'dark', 'pureBlack'];
    final themeLabels = [
      tr('跟随系统', 'System'),
      tr('浅色', 'Light'),
      tr('深色', 'Dark'),
      tr('纯黑', 'Pure black'),
    ];
    const colorStyles = ['vivid', 'tinted', 'soft', 'monochrome'];
    final colorStyleLabels = [
      tr('鲜艳', 'Vivid'),
      tr('染色', 'Tinted'),
      tr('柔和', 'Soft'),
      tr('单色', 'Monochrome'),
    ];
    final glassLabels = [
      tr('关闭', 'Off'),
      tr('轻盈（默认）', 'Light (default)'),
      tr('浓郁', 'Rich'),
      tr('全局（实验）', 'Global (experimental)'),
    ];
    final glassSubtitles = [
      tr(
        '全部实色，无玻璃采样，最省电流畅',
        'All solid, no glass sampling, smoothest and most battery-friendly',
      ),
      tr(
        '仅悬浮层玻璃：侧边栏、返回钮、浮层；列表与按钮实色，滚动零玻璃',
        'Glass only on floating layers: sidebar, back button, overlays; lists and buttons solid, zero glass while scrolling',
      ),
      tr(
        '悬浮层加独立控件玻璃：主按钮、胶囊、可点标签；折射更强更吃性能，列表行仍实色',
        'Floating layers plus standalone controls: main buttons, capsules, tappable chips; stronger refraction, more performance cost, list rows stay solid',
      ),
      tr(
        '再加卡片面玻璃（标准质量，一屏上限、滚动冻结）；实验档，低端机可能掉帧',
        'Adds card surfaces (standard quality, per-screen cap, frozen while scrolling); experimental, low-end devices may drop frames',
      ),
    ];
    final frameLabels = [
      tr('关闭', 'Close'),
      tr('默认', 'Default'),
      tr('极其明显', 'Very prominent'),
    ];
    final seedName = seedColorPresets
        .where((preset) => preset.color == settings.seedColor)
        .map((preset) => preset.name)
        .firstOrNull;
    final appearanceSection = generateSection(
      title: tr('外观与个性化', 'Appearance & personalization'),
      footer: tr(
        '液态玻璃按层分级：浮在内容上的才玻璃，内容本身不玻璃，一面一层，重复出现的小件不玻璃。轻盈为默认；全局为实验档，卡片面有数量上限且滚动时冻结，低端机可能掉帧。',
        'Liquid glass is layered: only surfaces floating above content are glass, content itself is not, one pane per surface, repeated small items never are. Light is the default; Global is experimental with a card-pane cap and scroll freeze, and low-end devices may drop frames.',
      ),
      items: [
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.compass),
          title: Text(tr('语言', 'Language')),
          trailing: GlassChevron(label: L10n.pickerLabelOf(settings.language)),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('语言', 'Language'),
              labels: L10n.pickerLabels,
              current: L10n.pickerIndexOf(settings.language),
            );
            if (i != null) {
              _update((s) {
                s.language = uiLanguageSettingValues[i];
                L10n.setting = s.language;
                // 界面语言变了、翻译目标跟随 auto 时，引擎链随语种特调。
                if (s.translateTarget == 'auto' &&
                    isDefaultTranslateOrder(s.translateEngineOrder)) {
                  s.translateEngineOrder = recommendedTranslateEngineOrder(
                    resolveTranslateTarget(
                      s.translateTarget,
                      s.language,
                      L10n.systemLocale.languageCode,
                      L10n.systemLocale.countryCode ?? '',
                    ),
                  );
                }
              });
            }
          },
        ),
        // 并排开关已与列表列数合并（186）：只留下方列数
        // 一处控制，1 列即原并排关闭的一行一个。
        _switchRow(
          glyph: AppGlyphs.compass,
          title: tr('个性化推荐', 'Personalized recommendations'),
          // 副标题与开关同口径：个性化+新版算法同开才算开启。
          subtitle:
              settings.personalizedRecommend && settings.recommendV2Enabled
              ? tr(
                  '已开启：按话题、作者、语言与你的停留/星标在本机排序，不外发',
                  'On: ranked on-device by topics, author, language, dwell and stars; never sent',
                )
              : tr(
                  '已关闭：相关推荐只按热门与新鲜度排序，停止记录',
                  'Off: related ranked by popularity and freshness only, recording stops',
                ),
          value: settings.personalizedRecommend && settings.recommendV2Enabled,
          onChanged: (v) {
            // 两个性化推荐集成一个按钮（用户定版，默认开启）：
            // 个性化推荐+新版算法同开同关，字段保留兼容旧数据。
            _update((s) {
              s.personalizedRecommend = v;
              s.recommendV2Enabled = v;
            });
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.person),
          title: Text(tr('个性化数据', 'Personalization data')),
          subtitle: Text(
            tr(
              '画像推断/暂停学习/清除/记录/操作栏左右',
              'Profile/pause/clear/records/actions side',
            ),
          ),
          trailing: const GlassChevron(),
          onPressed: () => pushPage(
            context,
            () => SettingsPage(state: state, category: 'personalization'),
          ),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.compass),
          title: Text(tr('列表列数', 'List columns')),
          subtitle: Text(
            settings.gridColumns == 0
                ? tr(
                    '自动（默认）：按宽度比例，横屏至少 4 列',
                    'Auto (default): by width, at least 4 in landscape',
                  )
                : tr(
                    '${settings.gridColumns} 列',
                    '${settings.gridColumns} columns',
                  ),
          ),
          trailing: GlassChevron(
            label: settings.gridColumns == 0
                ? tr('自动', 'Auto')
                : tr('${settings.gridColumns} 列', '${settings.gridColumns}'),
          ),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('列表列数', 'List columns'),
              labels: [
                tr('自动（默认，按比例）', 'Auto (default, by width)'),
                tr('1 列', '1 column'),
                tr('2 列', '2 columns'),
                tr('3 列', '3 columns'),
                tr('4 列', '4 columns'),
                tr('5 列', '5 columns'),
                tr('6 列', '6 columns'),
                tr('7 列', '7 columns'),
                tr('8 列', '8 columns'),
              ],
              current: settings.gridColumns,
            );
            if (i != null) {
              _update((s) {
                s.gridColumns = i;
                // 同步旧字段供旧版回退读取（186）。
                s.twoColumnLayout = i != 1;
                s.twoColumnDefaultApplied = true;
              });
            }
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.compass),
          title: Text(tr('侧边栏位置', 'Sidebar position')),
          subtitle: Text(
            settings.landscapeDockSide == 'right'
                ? tr(
                    '靠右；侧边栏在右边、底部悬浮靠右',
                    'Right; side rail or bottom floating on the right',
                  )
                : tr(
                    '靠左；侧边栏在左边、底部悬浮靠左',
                    'Left; side rail or bottom floating on the left',
                  ),
          ),
          trailing: GlassChevron(
            label: settings.landscapeDockSide == 'right'
                ? tr('右侧', 'Right')
                : tr('左侧', 'Left'),
          ),
          onPressed: () async {
            final chosen = await showChoiceSheet(
              context,
              title: tr('侧边栏位置', 'Sidebar position'),
              labels: [tr('左侧', 'Left'), tr('右侧', 'Right')],
              current: settings.landscapeDockSide == 'right' ? 1 : 0,
            );
            if (chosen != null) {
              _update(
                (s) => s.landscapeDockSide = chosen == 1 ? 'right' : 'left',
              );
            }
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.compass),
          title: Text(tr('本地推荐画像', 'Local recommendation profile')),
          subtitle: Text(
            settings.recommendTopicWeights.isEmpty
                ? tr(
                    '暂无画像，刷相关推荐后生成（不外发）',
                    'No profile yet; browse Related to build one (never sent)',
                  )
                : settings.recommendTopicWeights.entries
                      .take(8)
                      .map(
                        (e) =>
                            '${e.key} ${e.value > 0 ? '+' : ''}${e.value.toStringAsFixed(1)}',
                      )
                      .join('、'),
          ),
          trailing: TextButton(
            onPressed:
                settings.recommendTopicWeights.isEmpty &&
                    settings.recommendSeen.isEmpty
                ? null
                : () async {
                    // 清除不可恢复：先二次确认，取消不清除。
                    final ok = await showConfirmDialog(
                      context,
                      title: tr('清除画像', 'Clear profile'),
                      body: tr(
                        '将清除本地推荐画像与已看记录，之后重新积累；安装/收藏不受影响。此操作不可恢复，确定清除？',
                        'This clears the local recommendation profile and seen history; installs/favorites are kept. This cannot be undone. Clear now?',
                      ),
                      confirmLabel: tr('清除', 'Clear'),
                      destructive: true,
                    );
                    if (ok != true || !mounted) return;
                    _update((s) {
                      s.recommendTopicWeights = {};
                      s.recommendSeen = [];
                    });
                  },
            child: Text(tr('清除画像', 'Clear profile')),
          ),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.star),
          title: Text(tr('主题', 'Theme')),
          trailing: GlassChevron(
            label:
                themeLabels[themeModes
                    .indexOf(settings.themeMode)
                    .clamp(0, themeLabels.length - 1)],
          ),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('主题', 'Theme'),
              labels: themeLabels,
              current: themeModes
                  .indexOf(settings.themeMode)
                  .clamp(0, themeLabels.length - 1),
            );
            if (i != null) _update((s) => s.themeMode = themeModes[i]);
          },
        ),
        DecorationListItem(
          leading: _ColorDot(Color(settings.seedColor)),
          title: Text(tr('种子色', 'Seed color')),
          trailing: GlassChevron(
            label: seedName ?? tr('自定义颜色', 'Custom color'),
          ),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('种子色', 'Seed color'),
              labels: [for (final p in seedColorPresets) p.name],
              leadings: [
                for (final p in seedColorPresets) _ColorDot(Color(p.color)),
              ],
              current: seedColorPresets.indexWhere(
                (p) => p.color == settings.seedColor,
              ),
            );
            if (i != null) {
              _update((s) => s.seedColor = seedColorPresets[i].color);
            }
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.star),
          title: Text(tr('配色风格', 'Color matching style')),
          trailing: GlassChevron(
            label:
                colorStyleLabels[colorStyles
                    .indexOf(settings.colorStyle)
                    .clamp(0, colorStyleLabels.length - 1)],
          ),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('配色风格', 'Color matching style'),
              labels: colorStyleLabels,
              current: colorStyles
                  .indexOf(settings.colorStyle)
                  .clamp(0, colorStyleLabels.length - 1),
            );
            if (i != null) _update((s) => s.colorStyle = colorStyles[i]);
          },
        ),
      ],
    );
    final textureSection = generateSection(
      title: tr('质感', 'Texture'),
      footer: tr(
        '材质：玻璃档位影响侧边栏等玻璃效果。',
        'Material: glass tier affects sidebar and overlay effects.',
      ),
      items: [
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.star),
          title: Text(tr('液态玻璃', 'Liquid glass')),
          trailing: GlassChevron(
            label: glassLabels[settings.glass.clamp(0, 3)],
          ),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('液态玻璃', 'Liquid glass'),
              labels: glassLabels,
              subtitles: glassSubtitles,
              current: settings.glass.clamp(0, 3),
            );
            if (i != null) _update((s) => s.glass = i);
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.star),
          title: Text(tr('页面动画', 'Page animation')),
          trailing: GlassChevron(
            label: settings.pageTransition == 'fade'
                ? tr('淡入', 'Fade')
                : tr('滑入', 'Slide'),
          ),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('页面动画', 'Page animation'),
              labels: [tr('滑入', 'Slide'), tr('淡入', 'Fade')],
              current: settings.pageTransition == 'fade' ? 1 : 0,
            );
            if (i != null) {
              _update((s) => s.pageTransition = i == 1 ? 'fade' : 'slide');
              pageTransitionMode = i == 1 ? 'fade' : 'slide';
            }
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.phone),
          title: Text(tr('图标框', 'Icon box')),
          trailing: GlassChevron(
            label: frameLabels[settings.iconFrameMode.clamp(0, 2)],
          ),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('图标框', 'Icon box'),
              labels: frameLabels,
              subtitles: [
                tr(
                  '头像与应用图标不描边',
                  'Avatars and application icons are not outlined',
                ),
                tr('默认描边', 'Default stroke'),
                tr('加粗高对比描边', 'Bold high contrast strokes'),
              ],
              current: settings.iconFrameMode.clamp(0, 2),
            );
            if (i != null) _update((s) => s.iconFrameMode = i);
          },
        ),
        DecorationListItem(
          leading: _ColorDot(
            settings.iconFrameColor == 0
                ? context.colorScheme.primary
                : Color(settings.iconFrameColor),
          ),
          title: Text(tr('图标框颜色', 'Icon box color')),
          subtitle: Text(
            settings.iconFrameColor == 0
                ? tr('跟随主题', 'Follow theme')
                : seedColorPresets
                          .where((p) => p.color == settings.iconFrameColor)
                          .map((p) => p.name)
                          .firstOrNull ??
                      tr('自定义颜色', 'Custom color'),
          ),
          trailing: GlassChevron(
            label: settings.iconFrameColor == 0
                ? tr('跟随主题', 'Theme')
                : (seedColorPresets
                          .where((p) => p.color == settings.iconFrameColor)
                          .map((p) => p.name)
                          .firstOrNull ??
                      tr('自定义', 'Custom')),
          ),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('图标框颜色', 'Icon box color'),
              labels: [
                tr('跟随主题', 'Follow theme'),
                for (final p in seedColorPresets) p.name,
              ],
              leadings: [
                _ColorDot(context.colorScheme.primary),
                for (final p in seedColorPresets) _ColorDot(Color(p.color)),
              ],
              current: settings.iconFrameColor == 0
                  ? 0
                  : () {
                      final idx = seedColorPresets.indexWhere(
                        (p) => p.color == settings.iconFrameColor,
                      );
                      return idx < 0 ? -1 : idx + 1;
                    }(),
            );
            if (i != null) {
              _update(
                (s) => s.iconFrameColor = i == 0
                    ? 0
                    : seedColorPresets[i - 1].color,
              );
            }
          },
        ),
        _switchRow(
          glyph: AppGlyphs.refresh,
          title: tr('减动画', 'Subtract animation'),
          subtitle: tr(
            '应用层拦截动画时长；侧边栏果冻等库内漏网件仍会动',
            'The application layer intercepts the animation duration; leaky network components in the library such as sidebar jelly will still move',
          ),
          value: settings.reduceMotion,
          onChanged: (v) => _update((s) => s.reduceMotion = v),
        ),
        // 动效低风险子集（与安卓同源）：只列 Windows 已
        // 接线项，未接线的波浪/雷达/墨滴不放假开关。
        _switchRow(
          glyph: AppGlyphs.refresh,
          title: tr('下载百分比翻牌计数', 'Flip download percent'),
          subtitle: tr('百分比数字翻牌过渡，默认开', 'Percent digits flip, on by default'),
          value: settings.motionFlipCounter,
          onChanged: (v) => _update((s) => s.motionFlipCounter = v),
        ),
        _switchRow(
          glyph: AppGlyphs.download,
          title: tr('下载完成果冻颤动', 'Jelly on download done'),
          subtitle: tr(
            '完成/校验阶段进度条弹性颤动一次，默认开',
            'Progress bar jelly once on done, on by default',
          ),
          value: settings.motionJellyDone,
          onChanged: (v) => _update((s) => s.motionJellyDone = v),
        ),
        _switchRow(
          glyph: AppGlyphs.compass,
          title: tr('按钮按压回弹', 'Press bounce'),
          subtitle: tr(
            '侧边操作按钮按压缩放回弹，默认开',
            'Side action press bounce, on by default',
          ),
          value: settings.motionPressBounce,
          onChanged: (v) => _update((s) => s.motionPressBounce = v),
        ),
        _switchRow(
          glyph: AppGlyphs.star,
          title: tr('点赞/收藏/星标弹跳', 'Like/favorite/star bounce'),
          subtitle: tr(
            '选中时分层弹跳，默认开',
            'Layered bounce when filled, on by default',
          ),
          value: settings.motionLikeBounce,
          onChanged: (v) => _update((s) => s.motionLikeBounce = v),
        ),
        _switchRow(
          glyph: AppGlyphs.refresh,
          title: tr('骨架交叉淡化', 'Skeleton cross-fade'),
          subtitle: tr(
            '加载骨架到真内容淡化过渡，默认开',
            'Skeleton to content cross-fade, on by default',
          ),
          value: settings.motionSkeletonFade,
          onChanged: (v) => _update((s) => s.motionSkeletonFade = v),
        ),
        _switchRow(
          glyph: AppGlyphs.compass,
          title: tr('刷项目灵敏阈值', 'Swipe sensitive threshold'),
          subtitle: tr(
            '拖过 10% 页高换卡；关为 18%',
            'Commit at 10% page height; off is 18%',
          ),
          value: settings.motionSwipeThreshold,
          onChanged: (v) => _update((s) => s.motionSwipeThreshold = v),
        ),
        _switchRow(
          glyph: AppGlyphs.info,
          title: tr('长按确认防误触', 'Hold to confirm'),
          subtitle: tr(
            '危险确认改长按，默认关',
            'Destructive confirms need hold, off by default',
          ),
          value: settings.motionLongPressConfirm,
          onChanged: (v) => _update((s) => s.motionLongPressConfirm = v),
        ),
        _switchRow(
          glyph: AppGlyphs.info,
          title: tr('空态入场引导', 'Empty-state entrance'),
          subtitle: tr('空状态轻入场动画，默认关', 'Empty state entrance, off by default'),
          value: settings.motionEmptyGuide,
          onChanged: (v) => _update((s) => s.motionEmptyGuide = v),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.refresh),
          title: Text(tr('恢复动效默认', 'Restore motion defaults')),
          subtitle: Text(
            tr('只恢复动效项，不动其他设置', 'Motion only, other settings untouched'),
          ),
          trailing: const GlassChevron(),
          onPressed: () => _update((s) => s.resetMotion()),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.info),
          title: Text(tr('大字号封顶', 'Large font size cap')),
          subtitle: Text(
            tr(
              '系统字体放大时最多 ${settings.maxTextScale.toStringAsFixed(1)} 倍',
              'System fonts can be enlarged up to ${settings.maxTextScale.toStringAsFixed(1)} times',
            ),
          ),
          onPressed: _editMaxTextScale,
          trailing: NumberStepperTrailing(
            value: settings.maxTextScale,
            valueLabel: settings.maxTextScale.toStringAsFixed(1),
            min: 1.0,
            max: 2.0,
            step: 0.1,
            onChanged: (v) =>
                _update((s) => s.maxTextScale = (v * 10).round() / 10),
            onTapValue: _editMaxTextScale,
          ),
        ),
      ],
    );
    return textureOnly ? textureSection : appearanceSection;
  }

  /// 自动识别开关：首次打开先披露外发字段/用途（审计
  /// P1），取消保持关闭且不记同意；已同意或关掉直达。
  /// 应用识别单开关：开时未同意外发先弹同意弹窗，
  /// 取消同意仍开本地离线部分（开关照样翻转，不假死）；
  /// 即时生效不需重启。
  Future<void> _setAppRecognition(bool v) async {
    var consent = settings.autoRecognizeConsent;
    if (v && !consent) {
      consent = await ensureAutoRecognizeConsent(
        context,
        alreadyConsented: false,
      );
    }
    if (!mounted) return;
    await state.setAppRecognition(v, consentGranted: consent);
    if (mounted) setState(() {});
  }

  /// 已隐藏应用管理：手动隐藏逐项/全部恢复，内置名单
  /// 单独标注（总开关在应用库板块），恢复后应用库重新显示。
  Future<void> _hiddenAppsSheet() async {
    await showSheet<void>(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          void refresh() {
            if (mounted) setState(() {});
            setSheetState(() {});
          }

          String labelOf(String pkg) {
            for (final app in state.installedApps) {
              if (app.packageName == pkg) return app.label;
            }
            return pkg;
          }

          final manual = settings.hiddenPackages;
          return PrismScaffold(
            bar: prismBar(
              sheetContext,
              AppBar(
                leading: IconButton(
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  icon: const GlyphIcon(Glyphs.close),
                  tooltip: tr('关闭', 'Close'),
                ),
                title: Text(tr('已隐藏应用', 'Hidden apps')),
                centerTitle: true,
              ),
            ),
            body: SectionsView(
              children: [
                generateSection(
                  title: tr('手动隐藏', 'Manually hidden'),
                  footer: tr(
                    '恢复后应用重新在应用库各分区显示；隐藏不卸载、不影响系统与其它功能。',
                    'Restored apps show in the library again; hiding never uninstalls or affects anything else.',
                  ),
                  items: [
                    if (manual.isEmpty)
                      DecorationListItem(
                        leading: const GlyphIcon(Glyphs.eye),
                        title: Text(tr('暂无手动隐藏的应用', 'No manually hidden apps')),
                        subtitle: Text(
                          tr(
                            '在应用库每项点眼睛图标即可隐藏',
                            'Tap the eye icon on any library item to hide it',
                          ),
                        ),
                      ),
                    for (final pkg in manual)
                      DecorationListItem(
                        leading: const GlyphIcon(Glyphs.eyeOff),
                        title: Text(labelOf(pkg)),
                        subtitle: Text(pkg),
                        trailing: AppTonalButton(
                          label: tr('恢复显示', 'Restore'),
                          onPressed: () {
                            _update(
                              (s) => s.hiddenPackages = s.hiddenPackages
                                  .where((e) => e != pkg)
                                  .toList(),
                            );
                            refresh();
                          },
                        ),
                      ),
                    if (manual.isNotEmpty)
                      DecorationListItem(
                        leading: const GlyphIcon(Glyphs.eye),
                        title: Text(tr('全部恢复显示', 'Restore all')),
                        subtitle: Text(
                          tr(
                            '手动隐藏的 ${manual.length} 个全部恢复',
                            'Restore all ${manual.length} manually hidden apps',
                          ),
                        ),
                        onPressed: () {
                          _update((s) => s.hiddenPackages = []);
                          refresh();
                        },
                      ),
                  ],
                ),
                generateSection(
                  title: tr('内置名单（大陆常见必备软件）', 'Built-in list'),
                  footer: settings.hideBuiltinCommonApps
                      ? tr(
                          '名单内软件默认不在应用库显示；关闭上方「隐藏大陆常见必备软件」开关可全部恢复。',
                          'Listed apps are hidden from the library by default; turn off the switch above to restore all.',
                        )
                      : tr(
                          '总开关已关闭，名单内软件恢复在应用库显示。',
                          'The switch is off; listed apps show in the library again.',
                        ),
                  items: [
                    DecorationListItem(
                      leading: const GlyphIcon(Glyphs.eyeOff),
                      title: Text(
                        tr(
                          '闭源名单已收录 ${builtinHiddenApps.length} 个',
                          '${builtinHiddenApps.length} closed-source apps catalogued',
                        ),
                      ),
                      subtitle: Text(
                        tr(
                          '另有大厂前缀屏蔽 ${closedPrefixRules.length} 条；开源库精确命中的软件不屏蔽，优先自动关联',
                          'Plus ${closedPrefixRules.length} vendor-prefix rules; exact open-source matches are never blocked and link first',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _librarySection() {
    return generateSection(
      title: tr('应用库与识别', 'Library & recognition'),
      footer: tr(
        '识别结果保存在本机；清除入口在设置主页「数据管理」。',
        'The recognition results are saved locally; the clear entry is in the "Data Management" on the settings home page.',
      ),
      items: [
        _switchRow(
          glyph: AppGlyphs.compass,
          title: tr('应用识别', 'App recognition'),
          subtitle: appRecognitionSubtitle(
            consented: settings.autoRecognizeConsent,
            openCount: state.recognitionOpenCount,
            closedCount: state.recognitionClosedCount,
          ),
          value: settings.appRecognition,
          onChanged: _setAppRecognition,
        ),
        _switchRow(
          glyph: AppGlyphs.compass,
          title: tr('不检测系统软件', 'Skip system apps'),
          subtitle: tr(
            '默认开启：系统预装应用不进入应用库检测与计数；关闭后恢复检测，已关联不删除',
            'On by default: preinstalled system apps are excluded from library detection and counts; turning off restores them, existing links are kept',
          ),
          value: settings.skipSystemApps,
          onChanged: (v) => _update((s) => s.skipSystemApps = v),
        ),
        _switchRow(
          glyph: AppGlyphs.compass,
          title: tr('隐藏大陆常见必备软件', 'Hide common mainland essential apps'),
          subtitle: settings.hideBuiltinCommonApps
              ? tr(
                  '已开启：微信、支付宝、淘宝等内置名单软件不在应用库显示',
                  'On: built-in list apps such as WeChat, Alipay and Taobao are hidden from the library',
                )
              : tr(
                  '已关闭：内置名单软件恢复在应用库显示',
                  'Off: built-in list apps show in the library again',
                ),
          value: settings.hideBuiltinCommonApps,
          onChanged: (v) => _update((s) => s.hideBuiltinCommonApps = v),
        ),
        DecorationListItem(
          leading: const GlyphIcon(Glyphs.eyeOff),
          title: Text(tr('已隐藏应用', 'Hidden apps')),
          subtitle: Text(
            tr(
              '手动隐藏 ${settings.hiddenPackages.length} 个，点按查看并恢复显示',
              '${settings.hiddenPackages.length} manually hidden; tap to view and restore',
            ),
          ),
          trailing: const GlassChevron(),
          onPressed: _hiddenAppsSheet,
        ),
        _switchRow(
          glyph: AppGlyphs.compass,
          title: tr(
            '版本与下载名称相同自动关联',
            'Auto-link when version and download name match',
          ),
          subtitle: tr(
            '默认开启：版本与下载名称都相同时自动关联，关时只进待确认',
            'On by default: matching version and download name links automatically; off keeps it pending',
          ),
          value: settings.versionNameAutoAssociate,
          onChanged: (v) => _update((s) => s.versionNameAutoAssociate = v),
        ),
      ],
    );
  }

  Widget _advancedSection() {
    return generateSection(
      title: tr('高级与诊断', 'Advanced & diagnostics'),
      footer: tr(
        '预加载六档：关闭不预取；省流只下一页与首屏头像；均衡（默认）下一页、相邻分类、头像与登录页预热；极速预取3页、超速6页、全速12页，费流量递增。预翻译范围随预加载档位联动，预加载多少就提前翻译多少。计费/弱网自动降一档，下载或登录时暂停预取，恢复自动回升；旧缓存始终先显示。',
        'Six preload tiers: Off, Data saver, Balanced (default), Turbo (3 pages), Ultra (6 pages), Max (12 pages), using more data as tiers rise. Pre-translation range follows the preload tier. Metered/weak networks drop one tier automatically, downloads and sign-in pause prefetching, and old cache always shows first.',
      ),
      items: [
        _switchRow(
          glyph: AppGlyphs.compass,
          title: tr('GitHub 功能增强', 'GitHub feature enhancements'),
          subtitle: settings.githubFeaturesEnabled
              ? tr(
                  '已开启：详情页统计格子可点进星标者、问题、安全公告、说明文档、许可证等只读页面；关掉恢复旧详情页，不删数据',
                  'On: detail statistics open read-only pages such as stargazers, Issues, security advisories, README and license; turn off to restore the old detail page without deleting data',
                )
              : tr(
                  '已关闭：详情页统计不可点、探索区恢复原三行，与旧版本一致；重新开启即恢复',
                  'Off: detail statistics are not tappable and the explore section is back to its original three rows, as in older versions; turn on to restore',
                ),
          value: settings.githubFeaturesEnabled,
          onChanged: (v) => _update((s) => s.githubFeaturesEnabled = v),
        ),
        _switchRow(
          glyph: AppGlyphs.external,
          title: tr('内置浏览器', 'Built-in browser'),
          subtitle: settings.useBuiltInBrowser
              ? tr(
                  '已开启：仓库主页与开发者链接在应用内打开，下载链接走下载引擎',
                  'Enabled: The repository homepage and developer links are opened in the app, and the download links go to the download engine.',
                )
              : tr(
                  '已关闭：网页跳系统浏览器打开（登录授权与编辑资料仍在软件内）',
                  'Closed: The webpage jumps to the system browser and is opened (login authorization and editing information are still within the software)',
                ),
          value: settings.useBuiltInBrowser,
          onChanged: (v) => _update((s) => s.useBuiltInBrowser = v),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.link),
          title: Text(
            tr(
              'GitHub 链接默认用 GitApps 打开',
              'Open GitHub links with GitApps by default',
            ),
          ),
          subtitle: Text(
            tr(
              '点按去系统设置把能添加的 GitHub 相关域名都选为 GitApps 打开；仓库链接直达详情，作者/搜索/主题直达对应页，gist/docs/Pages 等其他页面在应用内打开',
              'Tap to add every addable GitHub-related domain to GitApps in system settings; repositories open directly, authors/search/topics go to matching pages, gist/docs/Pages and other pages open in-app',
            ),
          ),
          trailing: const GlassChevron(),
          onPressed: () async {
            final ok = await PlatformBridge.instance.openDefaultLinkSettings();
            if (!mounted) return;
            if (!ok) {
              showBanner(
                context,
                tr('打不开系统默认打开设置', 'Cannot open system default-app settings'),
                error: true,
              );
            }
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.refresh),
          title: Text(tr('预加载', 'Preloading')),
          subtitle: Text(
            [
              tr('关闭：进页才加载', 'Off: load only when opened'),
              tr(
                '省流：只下一页与首屏头像',
                'Data saver: next page and first-screen avatars only',
              ),
              tr(
                '均衡（默认）：弱网可用，越用越快',
                'Balanced (default): usable on weak networks, faster over time',
              ),
              tr('极速：预取 3 页，费流量', 'Turbo: 3 pages, uses more data'),
              tr('超速：预取 6 页，更费流量', 'Ultra: 6 pages, uses much more data'),
              tr('全速：预取 12 页，最费流量', 'Max: 12 pages, uses the most data'),
            ][settings.preloadTier.clamp(0, 5)],
          ),
          trailing: GlassChevron(
            label: [
              tr('关闭', 'Off'),
              tr('省流', 'Saver'),
              tr('均衡', 'Balanced'),
              tr('极速', 'Turbo'),
              tr('超速', 'Ultra'),
              tr('全速', 'Max'),
            ][settings.preloadTier.clamp(0, 5)],
          ),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: tr('预加载', 'Preloading'),
              labels: [
                tr('关闭', 'Off'),
                tr('省流', 'Data saver'),
                tr('均衡（默认）', 'Balanced (default)'),
                tr('极速', 'Turbo'),
                tr('超速', 'Ultra'),
                tr('全速', 'Max'),
              ],
              subtitles: [
                tr(
                  '不预取任何内容，进页才加载；旧缓存仍显示。适合流量极紧或排查问题',
                  'Prefetches nothing; loads when opened. Old cache still shows. For very tight data or troubleshooting',
                ),
                tr(
                  '只预取下一页与首屏头像，不预热网页、不启动测速，弱网自动停预取',
                  'Only the next page and first-screen avatars; no web warm-up or startup probing; weak networks pause prefetching',
                ),
                tr(
                  '下一页、相邻分类、头像预热、登录页预热，测速错峰空闲跑；大陆弱网默认可用',
                  'Next page, adjacent category, avatar warm-up and sign-in warm-up; probing runs staggered while idle; usable by default on weak mainland networks',
                ),
                tr(
                  '预取 3 页与全部分类、更多头像、网页多页预热；适合 Wi-Fi，费流量',
                  'Prefetches 3 pages and all categories, more avatars and more web pages; for Wi-Fi, uses more data',
                ),
                tr(
                  '预取 6 页、全部分类、96 张头像，预翻译 144 条简介；适合 Wi-Fi',
                  'Prefetches 6 pages, all categories, 96 avatars, pre-translates 144 descriptions; for Wi-Fi',
                ),
                tr(
                  '预取 12 页、全部分类、192 张头像，预翻译 288 条简介；最费流量',
                  'Prefetches 12 pages, all categories, 192 avatars, pre-translates 288 descriptions; uses the most data',
                ),
              ],
              current: settings.preloadTier.clamp(0, 5),
            );
            if (i != null) _update((s) => s.preloadTier = i);
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.log),
          title: Text(tr('帧率诊断（测试）', 'Frame rate diagnostics (Test)')),
          subtitle: Text(FrameStats.instance.summary),
          trailing: Switch(
            value: settings.frameDiagnostics,
            onChanged: (v) {
              state.updateSettings((s) => s.frameDiagnostics = v);
              FrameStats.instance.setEnabled(v);
              if (v) FrameStats.instance.reset();
              setState(() {});
            },
          ),
          onPressed: settings.frameDiagnostics
              ? () {
                  FrameStats.instance.reset();
                  setState(() {});
                  showBanner(
                    context,
                    tr(
                      '帧率统计已清零，滑动列表后再回来查看',
                      'The frame rate statistics have been cleared. Please check back after sliding the list.',
                    ),
                  );
                }
              : null,
        ),
        // 内置浏览器内核版本诊断（v1.6.2.0）：显示系统 WebView
        // 版本，低版本引导扫码/Custom Tabs 登录（凭据页
        // 仍官方直连不变）。prism DecorationListItem 行。
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.compass),
          title: Text(tr('内置浏览器内核版本', 'WebView engine version')),
          subtitle: FutureBuilder<({String packageName, String versionName})>(
            future: PlatformBridge.instance.webViewInfo(),
            builder: (context, snap) {
              final info = snap.data;
              if (info == null) {
                return Text(tr('探测中…', 'Probing…'));
              }
              if (info.versionName.isEmpty) {
                return Text(
                  tr(
                    '未能读取系统内置浏览器版本；登录异常时优先扫码或系统浏览器',
                    'Could not read the system WebView version; prefer QR sign-in or the system browser if sign-in misbehaves',
                  ),
                );
              }
              final low = isLowWebViewVersion(info.versionName);
              return Text(
                low
                    ? tr(
                        '${info.packageName} ${info.versionName}（版本较旧，登录优先扫码或 Custom Tabs/系统浏览器）',
                        '${info.packageName} ${info.versionName} (old engine; prefer QR sign-in or Custom Tabs/system browser)',
                      )
                    : '${info.packageName} ${info.versionName}',
              );
            },
          ),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.info),
          title: Text(tr('最近签名校验', 'Latest signature check')),
          subtitle: Text(
            state.lastSignatureCheck == null
                ? tr(
                    '尚无校验记录；下载安装应用后这里显示时间、包名、判定与原因',
                    'No check recorded yet; after downloading and installing an app, time, package, verdict and reason show here',
                  )
                : '${DateTime.fromMillisecondsSinceEpoch(state.lastSignatureCheck!.timeMs)}\n${state.lastSignatureCheck!.summary}',
          ),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.log),
          title: Text(tr('重新查看启动引导', 'Recheck boot boot')),
          subtitle: Text(
            tr(
              '5 页功能介绍与配置导入导出',
              '5 pages of function introduction and configuration import and export',
            ),
          ),
          trailing: const GlassChevron(),
          onPressed: () => Navigator.of(context).push(
            NoDragCardRoute(
              builder: (_) => OnboardingPage(
                state: state,
                onDone: () => Navigator.of(context).pop(),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 数据管理（lhj 定版单独板块）：散在下载/应用库/高级/外观里的
  /// 数据项全部汇总到这里，原位置不再重复放。全部真操作、带确认。
  Widget _dataSection() {
    return SectionColumn(
      children: [
        generateSection(
          title: tr('本机数据概览', 'Native data overview'),
          footer: tr(
            '以下数据都只存在本机；登录令牌加密存本机，不在备份里，也不在这里清除（退出登录在「我的」）。',
            'The following data only exists on this machine; the login token is encrypted and stored on this machine, and is not in the backup, nor is it cleared here (log out in "My").',
          ),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.folder),
              title: Text(tr('数据概览', 'Data overview')),
              subtitle: Text(
                '${tr('${state.favoriteLabel} ${state.visibleFavorites.length} 个 · ', '${state.favoriteLabel} ${state.visibleFavorites.length} ·')}${tr('识别记录 ${state.matches.length} 条 · ', 'Identification records ${state.matches.length} ·')}${tr('待确认安装 ${state.pendingInstalls.length} 条 · ', 'Pending installation confirmation ${state.pendingInstalls.length} items ·')}${tr('已下载包 ${state.downloadedPackages.length} 个 · ', 'Downloaded packages ${state.downloadedPackages.length} ·')}${tr('搜索历史 ${state.searchHistory.length} 条', 'Search history ${state.searchHistory.length}')}${_cacheBytes == null ? '' : tr(' · 下载缓存 ${formatBytes(_cacheBytes ?? 0)}', '· Download cache ${formatBytes(_cacheBytes ?? 0)}')}',
              ),
            ),
          ],
        ),
        generateSection(
          title: tr('备份与恢复', 'Backup and recovery'),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.exportIcon),
              title: Text(tr('导出全备份', 'Export full backup')),
              subtitle: Text(
                tr(
                  '设置/收藏/关联/安装记录存为一个备份文件，不含密码令牌；只导线路在下方「导出我的线路配置」',
                  'Settings, favorites, links and install records in one backup file, no password or token; for routes only use Export my route config below',
                ),
              ),
              trailing: const GlassChevron(),
              onPressed: () async {
                // 名实相符：全备份真导 exportBackup 全量，
                // 不再挂着全备份副标题只导线路配置。
                final ok = await PlatformBridge.instance.exportBackupFile(
                  'gitapps-backup.json',
                  state.exportBackup(),
                );
                if (mounted) {
                  showBanner(
                    context,
                    ok
                        ? tr('全备份已导出', 'Full backup exported')
                        : tr(
                            '未导出（已取消或导出失败）',
                            'Not exported (canceled or failed)',
                          ),
                    error: !ok,
                  );
                }
              },
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.importIcon),
              title: Text(tr('导入全备份', 'Import full backup')),
              subtitle: Text(
                tr(
                  '从备份文件导入，校验通过才替换现有数据',
                  'Import from the backup file and replace the existing data only after the verification is passed.',
                ),
              ),
              trailing: const GlassChevron(),
              onPressed: () async {
                final text = await PlatformBridge.instance.importBackupFile();
                if (text == null || !mounted) return;
                // 恢复预览：先看备份内容再选合并/替换，
                // 恢复前自动存回退快照。
                final preview = () {
                  try {
                    return state.backupPreview(text);
                  } catch (e) {
                    showBanner(
                      context,
                      tr(
                        '恢复失败，现有数据未改动：${e is FormatException ? e.message : e}',
                        'Restore failed, existing data unchanged: ${e is FormatException ? e.message : e}',
                      ),
                      error: true,
                    );
                    return null;
                  }
                }();
                if (preview == null || !mounted) return;
                final mode = await showChoiceSheet(
                  context,
                  title: tr(
                    '恢复备份（${preview.exportedAt}）：收藏 ${preview.favorites}、关联 ${preview.matches}、安装记录 ${preview.records}，含设置/画像/镜像翻译配置/振动与按钮侧，不含凭据',
                    'Restore backup (${preview.exportedAt}): ${preview.favorites} favorites, ${preview.matches} links, ${preview.records} records, incl. settings/profile/routes/haptics, no credentials',
                  ),
                  labels: [
                    tr('合并恢复（收藏/关联/记录取并集）', 'Merge restore'),
                    tr('替换恢复（全部以备份为准）', 'Replace restore'),
                  ],
                  current: 0,
                );
                if (mode == null || !mounted) return;
                try {
                  state.importBackup(text, merge: mode == 0);
                  // 恢复副作用全同步：帧诊断/触感/图标框/后台任务/缓存大小，
                  // 外壳主题等经 state 通知即时重建，不留旧状态。
                  FrameStats.instance.setEnabled(
                    state.settings.frameDiagnostics,
                  );
                  hapticsEnabled = state.settings.haptics;
                  iconFrameMode = state.settings.iconFrameMode;
                  iconFrameColor = state.settings.iconFrameColor;
                  final backgroundOk = await PlatformBridge.instance
                      .setBackgroundAutoUpdate(
                        state.settings.backgroundAutoUpdate &&
                            state.settings.autoCheckUpdates,
                      );
                  await _refreshCache();
                  if (!mounted) return;
                  setState(() {});
                  showBanner(
                    context,
                    [
                      backgroundOk
                          ? tr('备份恢复完成', 'Backup and restore completed')
                          : tr(
                              '备份已恢复，但后台自动更新任务同步失败，请重新开关一次',
                              'Backup restored, but background auto-update sync failed; toggle it once more',
                            ),
                      // 静默安装降级明示（审计）：导入降级
                      // 必须让用户看见，不静默生效也不静默丢。
                      if (state.backupImportNotice != null)
                        state.backupImportNotice!,
                    ].join('；'),
                    error: !backgroundOk,
                  );
                } catch (e) {
                  showBanner(
                    context,
                    tr(
                      '恢复失败，现有数据未改动：${e is FormatException ? e.message : e}',
                      'Restore failed, existing data has not been changed: ${e is FormatException ? e.message : e}',
                    ),
                    error: true,
                  );
                }
              },
            ),
            if (state.hasBackupRollback)
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.refresh),
                title: Text(tr('回退到恢复前', 'Roll back restore')),
                subtitle: Text(
                  tr(
                    '恢复错了可回到恢复前的数据快照（已落盘，重启后仍可回退）',
                    'Return to the snapshot taken before the restore',
                  ),
                ),
                onPressed: () {
                  final ok = state.restoreBackupRollback();
                  setState(() {});
                  showBanner(
                    context,
                    ok
                        ? tr('已回退到恢复前', 'Rolled back to before restore')
                        : tr(
                            '回退失败：快照损坏或已不存在，现有数据未改动',
                            'Rollback failed: snapshot damaged or gone; data unchanged',
                          ),
                    error: !ok,
                  );
                },
              ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.exportIcon),
              title: Text(tr('导出 Obtainium', 'Export to Obtainium')),
              subtitle: Text(
                tr(
                  '已关联应用导出为 Obtainium 跟踪清单',
                  'Export linked apps as an Obtainium tracking list',
                ),
              ),
              trailing: const GlassChevron(),
              onPressed: () async {
                final ok = await PlatformBridge.instance.exportBackupFile(
                  'obtainium-export.json',
                  state.exportObtainium(),
                );
                if (mounted) {
                  showBanner(
                    context,
                    ok
                        ? tr('Obtainium 清单已导出', 'Obtainium list exported')
                        : tr('已取消导出', 'Export canceled'),
                  );
                }
              },
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.importIcon),
              title: Text(tr('导入 Obtainium', 'Import from Obtainium')),
              subtitle: Text(
                tr(
                  '合并导入跟踪清单，不覆盖已有确认与解除关联',
                  'Merge a tracking list without overwriting confirmed or unlinked apps',
                ),
              ),
              trailing: const GlassChevron(),
              onPressed: () async {
                final text = await PlatformBridge.instance.importBackupFile();
                if (text == null || !mounted) return;
                try {
                  final (added, conflict, skipped) = state.importObtainium(
                    text,
                  );
                  showBanner(
                    context,
                    tr(
                      '导入完成：新建 $added，冲突跳过 $conflict，无效跳过 $skipped',
                      'Import done: $added added, $conflict conflicts skipped, $skipped invalid skipped',
                    ),
                  );
                } catch (e) {
                  showBanner(
                    context,
                    tr(
                      '导入失败，现有数据未改动',
                      'Import failed, existing data unchanged',
                    ),
                    error: true,
                  );
                }
              },
            ),
          ],
        ),
        generateSection(
          title: tr('镜像/加速/翻译配置', 'Mirror/accel/translation config'),
          footer: tr(
            '初始 14 条线路一直保留；可导入自己的线路，换机与群里分享都方便，不含令牌凭据',
            'Initial 14 routes are always kept; import your own routes to share or move devices, no credentials included',
          ),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.importIcon),
              title: Text(
                tr('导入镜像/加速/翻译配置', 'Import mirror/accel/translation config'),
              ),
              subtitle: Text(
                tr(
                  '文件或粘贴文本，预览校验后合并或替换',
                  'File or pasted text; preview, then merge or replace',
                ),
              ),
              trailing: const GlassChevron(),
              onPressed: _importRouteConfig,
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.exportIcon),
              title: Text(tr('导出我的线路配置', 'Export my route config')),
              subtitle: Text(
                tr(
                  '只导镜像/加速/翻译线路，不含收藏设置与令牌；可存文件或分享文本',
                  'Routes only (mirror/accel/translation), no favorites, settings or tokens; save as file or share text',
                ),
              ),
              trailing: const GlassChevron(),
              onPressed: () async {
                final how = await showSheet<String>(
                  context: context,
                  builder: (sheetContext) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DecorationListItem(
                        leading: const GlyphIcon(AppGlyphs.folder),
                        title: Text(tr('导出为文件', 'Export as file')),
                        subtitle: Text(
                          tr('保存线路配置文件', 'Save a route config file'),
                        ),
                        onPressed: () => Navigator.of(sheetContext).pop('file'),
                      ),
                      DecorationListItem(
                        leading: const GlyphIcon(AppGlyphs.share),
                        title: Text(tr('分享线路配置文本', 'Share route config text')),
                        subtitle: Text(
                          tr(
                            '发到群里，别人可粘贴或分享回 GitApps 导入',
                            'Send to a group; others can paste it or share it back to GitApps to import',
                          ),
                        ),
                        onPressed: () =>
                            Navigator.of(sheetContext).pop('share'),
                      ),
                    ],
                  ),
                );
                if (!mounted || how == null) return;
                if (how == 'share') {
                  await PlatformBridge.instance.shareText(
                    state.exportRouteConfigText(),
                    title: tr('GitApps 线路配置', 'GitApps route config'),
                  );
                  return;
                }
                final ok = await PlatformBridge.instance.exportBackupFile(
                  'gitapps-route-config.json',
                  state.exportRouteConfigText(),
                );
                if (mounted) {
                  showBanner(
                    context,
                    ok
                        ? tr('线路配置已导出', 'Route config exported')
                        : tr(
                            '未导出（已取消或导出失败）',
                            'Not exported (canceled or failed)',
                          ),
                    error: !ok,
                  );
                }
              },
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.link),
              title: Text(tr('我的线路管理', 'My routes')),
              subtitle: Text(
                tr(
                  '自定义 ${settings.customMirrors.length} 条 · 初始 14 条保留 · 可恢复默认',
                  '${settings.customMirrors.length} custom · initial 14 kept · restore defaults',
                ),
              ),
              trailing: const GlassChevron(),
              onPressed: _myRoutesSheet,
            ),
          ],
        ),
        generateSection(
          title: tr('下载数据', 'Download data'),
          items: [
            _switchRow(
              glyph: AppGlyphs.trash,
              title: tr('安装完成后删除安装包', 'Delete package after install'),
              subtitle: tr(
                '默认开启：更新与下载安装确认装好后自动删除下载包，失败/取消保留可重试；分享提取的临时包也自动清理（宽限 1 小时防分享未读完），保存到下载目录的文件不删。关闭后全部保留',
                'On by default: downloaded packages are deleted after a confirmed install (updates included); failures and cancellations keep the package for retry. Temporary share extracts are cleaned after a 1-hour grace period; files saved to Downloads are kept. Turn off to keep everything',
              ),
              value: settings.deletePackageAfterInstall,
              onChanged: (v) => _update((s) => s.deletePackageAfterInstall = v),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.download),
              title: Text(tr('安装与卸载记录', 'Install & uninstall records')),
              subtitle: Text(
                tr(
                  '安装 ${settings.installRecords.length} 条 · 卸载 ${settings.uninstallRecords.length} 条，超 ${settings.installRecordLimit} 条或 ${settings.installRecordDays} 天自动清除',
                  '${settings.installRecords.length} installs · ${settings.uninstallRecords.length} uninstalls, auto-cleared over ${settings.installRecordLimit} entries or ${settings.installRecordDays} days',
                ),
              ),
              trailing: const GlassChevron(),
              onPressed: () => showConfirmDialog(
                context,
                title: tr('安装与卸载记录', 'Install & uninstall records'),
                body: [
                  for (final r in settings.installRecords.take(30)) r,
                  for (final r in settings.uninstallRecords.take(30))
                    '${tr('卸载', 'Uninstalled')} $r',
                ].join('\n'),
                confirmLabel: tr('知道了', 'OK'),
              ),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.trash),
              title: Text(tr('自动清缓存上限', 'Auto cache-clean limit')),
              subtitle: Text(
                settings.cacheLimitMb <= 0
                    ? tr('已关闭：不自动清理', 'Off: no automatic cleaning')
                    : tr(
                        '应用缓存超过 ${settings.cacheLimitMb} MB 时按最久未用清理${state.lastCacheCleanedBytes > 0 ? ' · 上次清理 ${formatBytes(state.lastCacheCleanedBytes)}' : ''}；已下载包按上方选项装后删，不删收藏与登录',
                        'When app cache exceeds ${settings.cacheLimitMb} MB, least-recently-used files are cleaned; downloaded packages follow the option above, favorites and sign-in are kept',
                      ),
              ),
              trailing: GlassChevron(
                label: settings.cacheLimitMb <= 0
                    ? tr('关闭', 'Off')
                    : '${settings.cacheLimitMb} MB',
              ),
              onPressed: () async {
                const options = [0, 200, 500, 1024, 2048];
                final i = await showChoiceSheet(
                  context,
                  title: tr('自动清缓存上限', 'Auto cache-clean limit'),
                  labels: [
                    tr('关闭', 'Off'),
                    '200 MB',
                    '500 MB（${tr('默认', 'default')}）',
                    '1 GB',
                    '2 GB',
                  ],
                  current: options.contains(settings.cacheLimitMb)
                      ? options.indexOf(settings.cacheLimitMb)
                      : 2,
                );
                if (i != null) {
                  _update((s) => s.cacheLimitMb = options[i]);
                  await state.maybeAutoCleanCache(force: true);
                  await _refreshCache();
                }
              },
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.folder),
              title: Text(tr('下载保存位置', 'Download save location')),
              subtitle: Text(switch (settings.downloadLocation) {
                'public' => tr(
                  '先存本地，完成后保存到公共下载目录 Downloads/GitApps；没权限时保留本地',
                  'Saved locally first, then to public Downloads/GitApps; kept locally without permission',
                ),
                'custom' => tr(
                  '先存本地，完成后保存到自定义文件夹${settings.downloadCustomLabel.isEmpty ? '' : '「${settings.downloadCustomLabel}」'}；没权限时保留本地',
                  'Saved locally first, then to the custom folder${settings.downloadCustomLabel.isEmpty ? '' : ' "${settings.downloadCustomLabel}"'}; kept locally without permission',
                ),
                _ => tr(
                  '本地（默认）：应用目录，无需存储权限，可正常安装和分享',
                  'Local (default): app folder, no storage permission needed, install and share work',
                ),
              }),
              trailing: GlassChevron(
                label: switch (settings.downloadLocation) {
                  'public' => tr('下载文件夹', 'Downloads'),
                  'custom' => tr('自定义', 'Custom'),
                  _ => tr('本地', 'Local'),
                },
              ),
              onPressed: () async {
                const modes = ['local', 'public', 'custom'];
                final i = await showChoiceSheet(
                  context,
                  title: tr('下载保存位置', 'Download save location'),
                  labels: [
                    tr('应用本地目录（无需权限）', 'App local folder (no permission)'),
                    tr(
                      '下载文件夹 Downloads/GitApps（默认，无需授权）',
                      'Downloads/GitApps (default, no permission)',
                    ),
                    tr('自定义文件夹…', 'Custom folder…'),
                  ],
                  current: modes.indexOf(settings.downloadLocation),
                );
                if (i == null || !mounted) return;
                if (modes[i] == 'custom') {
                  final picked = await PlatformBridge.instance
                      .pickDownloadFolder();
                  if (!mounted) return;
                  if (picked == null) {
                    // 没授予权限/取消：保持原位置，不报错。
                    showBanner(
                      context,
                      tr(
                        '没有授予文件夹权限，保存位置保持不变',
                        'Folder permission not granted; save location unchanged',
                      ),
                    );
                    return;
                  }
                  _update((s) {
                    s.downloadLocation = 'custom';
                    s.downloadCustomTreeUri = picked.uri;
                    s.downloadCustomLabel = picked.label;
                  });
                } else {
                  _update((s) => s.downloadLocation = modes[i]);
                }
              },
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.folder),
              title: Text(tr('打开下载目录', 'Open download folder')),
              subtitle: Text(state.downloadDir),
              trailing: const GlassChevron(),
              onPressed: () async {
                final ok = await PlatformBridge.instance.openDownloadDir();
                if (!ok && mounted) {
                  await Clipboard.setData(
                    ClipboardData(text: state.downloadDir),
                  );
                  if (mounted) {
                    showBanner(
                      context,
                      tr(
                        '打不开下载目录，路径已复制：${state.downloadDir}',
                        'Could not open the download folder; path copied: ${state.downloadDir}',
                      ),
                    );
                  }
                }
              },
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.folder),
              title: Text(tr('下载缓存', 'Download cache')),
              subtitle: Text(
                _cacheBytes == null
                    ? state.downloadDir
                    : '${formatBytes(_cacheBytes ?? 0)} · ${state.downloadDir}',
              ),
              trailing: const GlassChevron(),
              onPressed: () async {
                final ok = await _confirm(
                  context,
                  tr('清空下载缓存？', 'Clear download cache?'),
                  tr(
                    '下载目录里的安装包文件会被删除，已安装的应用不受影响。',
                    'Installer files in the download directory will be deleted, and installed applications will not be affected.',
                  ),
                );
                if (ok == true) {
                  final cleared = await state.clearCache();
                  await _refreshCache();
                  if (mounted) {
                    showBanner(
                      context,
                      cleared
                          ? tr('下载缓存已清空', 'Download cache cleared')
                          : tr(
                              '正在下载，不能清空缓存',
                              'Downloading, cannot clear cache',
                            ),
                      error: !cleared,
                    );
                  }
                }
              },
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.trash),
              title: Text(tr('清理已下载包', 'Clean downloaded packages')),
              subtitle: Text(
                state.downloadedPackages.isEmpty
                    ? tr(
                        '暂无已下载包记录',
                        'There is no downloaded package record yet',
                      )
                    : tr(
                        '保留 ${state.downloadedPackages.length} 个${_cacheBytes == null ? '' : ' · 共 ${formatBytes(_cacheBytes ?? 0)}'}，清理后需重新下载',
                        '${state.downloadedPackages.length} kept${_cacheBytes == null ? '' : ' · ${formatBytes(_cacheBytes ?? 0)} total'}; cleaning requires re-downloading.',
                      ),
              ),
              trailing: const GlassChevron(),
              onPressed: () async {
                final ok = await _confirm(
                  context,
                  tr('清理已下载包？', 'Clean downloaded packages?'),
                  tr(
                    '已下载的安装包文件会被删除，已安装的应用不受影响，之后需重新下载。',
                    'The downloaded APK package file will be deleted, but the installed applications will not be affected and will need to be downloaded again.',
                  ),
                );
                if (ok != true || !mounted) return;
                final count = await state.clearDownloadedPackagesAsync();
                await _refreshCache();
                if (!mounted) return;
                showBanner(
                  context,
                  count < 0
                      ? tr(
                          '正在下载，不能清理已下载包',
                          'Downloading, cannot clean downloaded packages',
                        )
                      : tr(
                          '已清理 $count 个已下载包',
                          'Cleaned $count downloaded packages',
                        ),
                  error: count < 0,
                );
                setState(() {});
              },
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.trash),
              title: Text(
                tr('清除待确认安装记录', 'Clear pending installation records'),
              ),
              subtitle: Text(
                state.pendingInstalls.isEmpty
                    ? tr(
                        '暂无待确认安装记录',
                        'There is no installation record yet to be confirmed.',
                      )
                    : tr(
                        '共 ${state.pendingInstalls.length} 条，只删记录，不卸载应用、不删已下载包',
                        'Total ${state.pendingInstalls.length} items, only delete records, do not uninstall applications, do not delete downloaded packages',
                      ),
              ),
              trailing: const GlassChevron(),
              onPressed: state.pendingInstalls.isEmpty
                  ? null
                  : () async {
                      final ok = await _confirm(
                        context,
                        tr('清除待确认安装记录？', 'Clear pending installation records?'),
                        tr(
                          '应用库顶部待确认安装列表会清空；已下载包与已装应用不动，装好的应用仍可自动识别关联。',
                          'The list of pending installations at the top of the library will be cleared; downloaded packages and installed applications will not move, and installed applications can still be automatically identified and associated.',
                        ),
                      );
                      if (ok == true && mounted) {
                        state.clearPendingInstalls();
                        setState(() {});
                        showBanner(
                          context,
                          tr(
                            '待确认安装记录已清除',
                            'Pending confirmation that the installation record has been cleared',
                          ),
                        );
                      }
                    },
            ),
          ],
        ),
        generateSection(
          title: tr('识别与历史', 'Identity and History'),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.trash),
              title: Text(tr('清除识别结果', 'Clear recognition results')),
              subtitle: Text(
                tr(
                  '已缓存 ${state.matches.length} 条识别记录',
                  '${state.matches.length} identification records cached',
                ),
              ),
              trailing: const GlassChevron(),
              onPressed: () async {
                final ok = await _confirm(
                  context,
                  tr('清除识别结果？', 'Clear recognition results?'),
                  tr(
                    '自动识别的关联会被清掉，下次进应用库重新识别；经 GitApps 安装收录的关联、收藏与安装记录不动。',
                    'The automatically recognized associations will be cleared and will be re-identified next time you enter the library; the associations, collections, and installation records included through GitApps installation will not change.',
                  ),
                );
                if (ok == true) {
                  state.clearRecognition();
                  if (mounted) {
                    setState(() {});
                    showBanner(
                      context,
                      tr('识别结果已清除', 'The recognition result has been cleared'),
                    );
                  }
                }
              },
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.trash),
              title: Text(tr('清除搜索历史', 'Clear search history')),
              subtitle: Text(
                state.searchHistory.isEmpty
                    ? tr('暂无搜索历史', 'No search history yet')
                    : tr(
                        '共 ${state.searchHistory.length} 条，清除后搜索页不再显示最近搜索',
                        'A total of ${state.searchHistory.length} items. After clearing, the search page will no longer display recent searches.',
                      ),
              ),
              trailing: const GlassChevron(),
              onPressed: state.searchHistory.isEmpty
                  ? null
                  : () async {
                      final ok = await _confirm(
                        context,
                        tr('清除搜索历史？', 'Clear search history?'),
                        tr(
                          '最近搜索记录会被清空，热门搜索不受影响。',
                          'Recent search history will be cleared, and popular searches will not be affected.',
                        ),
                      );
                      if (ok == true && mounted) {
                        state.clearSearchHistory();
                        setState(() {});
                        showBanner(
                          context,
                          tr('搜索历史已清除', 'Search history cleared'),
                        );
                      }
                    },
            ),
          ],
        ),
        generateSection(
          title: tr('重置', 'Reset'),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.refresh),
              title: Text(tr('恢复个性化默认', 'Restore personalized defaults')),
              subtitle: Text(
                tr(
                  '重置外观、启动项、侧边栏显示与预加载，不动加速配置与收藏/识别/记录',
                  'Reset appearance, startup items, sidebar display and preloading; acceleration settings and favorites/recognition/records are untouched',
                ),
              ),
              trailing: const GlassChevron(),
              onPressed: () => _resetPersonalization(context),
            ),
          ],
        ),
      ],
    );
  }

  /// 侧边栏定制 + 首页自定义合并为一个板块（lhj 2026-12-23）。

  /// 刷项目专属设置板块：侧边栏显示、操作栏左右、仅安卓
  /// APK、个性化入口归入此处（prism 组件）。
  Widget _swipeSection() {
    return SectionColumn(
      children: [
        generateSection(
          title: tr('刷项目', 'Swipe projects'),
          footer: tr(
            '上下滑一页一个项目；内容区避让侧边栏不互相遮挡。',
            'Swipe up/down, one project per page; content avoids the sidebar.',
          ),
          items: [
            _switchRow(
              glyph: AppGlyphs.compass,
              title: tr('刷项目显示在侧边栏', 'Swipe projects in the sidebar (Test)'),
              subtitle: tr(
                '默认关闭；开启后侧边栏可直接进入上下滑刷项目模式',
                'Off by default; when on, swipe through projects from the sidebar',
              ),
              value: settings.showSwipeTab,
              onChanged: (v) => _update((s) => s.showSwipeTab = v),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.compass),
              title: Text(tr('刷项目操作栏位置', 'Swipe actions side')),
              subtitle: Text(
                settings.recoActionSide == 'left'
                    ? tr('左侧（左撇子）', 'Left side')
                    : tr('右侧（右撇子）', 'Right side'),
              ),
              trailing: GlassChevron(
                label: settings.recoActionSide == 'left'
                    ? tr('左侧', 'Left')
                    : tr('右侧', 'Right'),
              ),
              onPressed: () async {
                final i = await showChoiceSheet(
                  context,
                  title: tr('刷项目操作栏位置', 'Swipe actions side'),
                  labels: [tr('右侧', 'Right'), tr('左侧', 'Left')],
                  current: settings.recoActionSide == 'left' ? 1 : 0,
                );
                if (i != null) {
                  _update((s) => s.recoActionSide = i == 1 ? 'left' : 'right');
                }
              },
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.person),
              title: Text(tr('个性化数据', 'Personalization data')),
              subtitle: Text(
                tr(
                  '画像、兴趣标签、暂停学习与清除',
                  'Profile, interest tags, pause learning and clear',
                ),
              ),
              trailing: const GlassChevron(),
              onPressed: () => pushPage(
                context,
                () => SettingsPage(state: state, category: 'personalization'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _tabsHomeSection() {
    return SectionColumn(
      children: [
        generateSection(
          title: tr('侧边栏定制', 'Sidebar customization'),
          footer: tr(
            '发现与设置不能取消；取消后改在设置主页进入。默认发现、应用库、收藏、设置，登录后收藏位换成「我的」不新增项，收藏页仍可在设置主页打开。侧边栏恒定显示，窄窗口自动折叠为图标栏。',
            'Discover and Settings cannot be removed; removed tabs are reached from the Settings home. By default: Discover, Library, Favorites, Settings; signed in, Favorites becomes "Me" in the same slot and Favorites opens from the Settings home. The sidebar is always shown and collapses to icons in narrow windows.',
          ),
          items: [
            _switchRow(
              glyph: Glyphs.search,
              title: tr('搜索显示在侧边栏', 'Searches appear in the sidebar'),
              subtitle: tr(
                '关掉后在设置主页进入搜索',
                'After turning it off, enter the search on the settings home page.',
              ),
              value: settings.showSearchTab,
              onChanged: (v) => _update((s) {
                s.showSearchTab = v;
                if (!v) s.separateSearchButton = false;
              }),
            ),
            _switchRow(
              glyph: AppGlyphs.phone,
              title: tr('应用库显示在侧边栏', 'The library is displayed in the sidebar'),
              subtitle: tr(
                '关掉后在设置主页进入应用库',
                'After turning it off, go to the settings homepage and enter the library.',
              ),
              value: settings.showLibraryTab,
              onChanged: (v) => _update((s) => s.showLibraryTab = v),
            ),
            _switchRow(
              glyph: state.isLoggedIn ? AppGlyphs.person : AppGlyphs.star,
              title: tr(
                '${state.favoritesTabLabel}显示在侧边栏',
                '${state.favoritesTabLabel} in the sidebar',
              ),
              subtitle: state.isLoggedIn
                  ? tr(
                      '与收藏同一位置；关掉后「我的」不在侧边栏，收藏页在设置主页进入',
                      'Same slot as Favorites; when off, "Me" leaves the sidebar and Favorites opens from the Settings home',
                    )
                  : tr(
                      '登录后同一位置换成「我的」；关掉后在设置主页进入收藏',
                      'Becomes "Me" in the same slot when signed in; when off, open Favorites from the Settings home',
                    ),
              value: settings.showFavoritesTab,
              onChanged: (v) => _update((s) => s.showFavoritesTab = v),
            ),
            _switchRow(
              glyph: AppGlyphs.info,
              title: tr('关于显示在侧边栏', 'About displaying in sidebar'),
              subtitle: tr(
                '关掉后在设置主页进入关于',
                'After turning it off, go to the Settings homepage and enter About',
              ),
              value: settings.showAboutTab,
              onChanged: (v) => _update((s) => s.showAboutTab = v),
            ),
            _switchRow(
              glyph: AppGlyphs.compass,
              title: tr('刷项目显示在侧边栏', 'Swipe projects in the sidebar (Test)'),
              subtitle: tr(
                '默认关闭；关掉后在设置主页快捷入口进入刷项目',
                'Off by default; when off, open Swipe projects from Settings shortcuts',
              ),
              value: settings.showSwipeTab,
              onChanged: (v) => _update((s) => s.showSwipeTab = v),
            ),
            _switchRow(
              glyph: Glyphs.search,
              title: tr(
                '独立搜索按钮样式（测试）',
                'Independent search button style (Test)',
              ),
              subtitle: tr(
                '开启后搜索单独列在侧边栏旁的圆形按钮；默认关，搜索在侧边栏内',
                'When turned on, search for the circular button listed separately next to the sidebar; the default is off, and the search is in the sidebar.',
              ),
              value: settings.separateSearchButton,
              onChanged: (v) => _update((s) {
                s.separateSearchButton = v;
                if (v) s.showSearchTab = true;
              }),
            ),
            DecorationListItem(
              leading: const GlyphIcon(Glyphs.search),
              title: Text(tr('独立搜索按钮位置', 'Standalone search button position')),
              subtitle: Text(
                settings.separateSearchSide == 'left'
                    ? tr(
                        '左侧（侧边栏左边）；开启独立搜索按钮后生效',
                        'Left of the sidebar; applies when the standalone search button is on',
                      )
                    : tr(
                        '右侧（侧边栏右边）；开启独立搜索按钮后生效',
                        'Right of the sidebar; applies when the standalone search button is on',
                      ),
              ),
              trailing: GlassChevron(
                label: settings.separateSearchSide == 'left'
                    ? tr('左侧', 'Left')
                    : tr('右侧', 'Right'),
              ),
              onPressed: () async {
                final chosen = await showChoiceSheet(
                  context,
                  title: tr('独立搜索按钮位置', 'Standalone search button position'),
                  labels: [tr('左侧', 'Left'), tr('右侧', 'Right')],
                  current: settings.separateSearchSide == 'left' ? 0 : 1,
                );
                if (chosen != null) {
                  _update(
                    (s) =>
                        s.separateSearchSide = chosen == 0 ? 'left' : 'right',
                  );
                }
              },
            ),
          ],
        ),
        generateSection(
          title: tr('首页自定义', 'Home page customization'),
          items: [
            _switchRow(
              glyph: Glyphs.search,
              title: tr('首页上方搜索框', 'Search box at the top of the homepage'),
              subtitle: tr(
                '关掉后首页不显示搜索框，仍可从搜索页搜索',
                'After turning it off, the search box will not be displayed on the homepage, but you can still search from the search page.',
              ),
              value: settings.showHomeSearchBox,
              onChanged: (v) => _update((s) => s.showHomeSearchBox = v),
            ),
            _switchRow(
              glyph: Glyphs.eyeOff,
              title: tr('首页隐藏已安装应用', 'Hide installed apps on home'),
              subtitle: tr(
                '开启后首页列表不显示已安装的应用，默认关',
                'When on, installed apps are hidden from the home list. Off by default.',
              ),
              value: settings.hideInstalledHome,
              onChanged: (v) => _update((s) => s.hideInstalledHome = v),
            ),
            _switchRow(
              glyph: Glyphs.search,
              title: tr('搜索页隐藏已安装应用', 'Hide installed apps in search'),
              subtitle: tr(
                '开启后搜索结果不显示已安装的应用，默认关，与首页单独开关',
                'When on, installed apps are hidden from search results. Off by default, separate from home.',
              ),
              value: settings.hideInstalledSearch,
              onChanged: (v) => _update((s) => s.hideInstalledSearch = v),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.compass),
              title: Text(tr('启动默认页', 'Start default page')),
              subtitle: Text(
                [
                  tr('发现', 'Discover'),
                  tr('搜索', 'Search'),
                  tr('应用库', 'Library'),
                  state.favoritesTabLabel,
                  tr('设置', 'Settings'),
                ][settings.defaultTab.clamp(0, 4)],
              ),
              trailing: const GlassChevron(),
              onPressed: () => _pickDefaultTab(context),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.star),
              title: Text(tr('发现默认分类', 'Discover default categories')),
              subtitle: Text(
                [
                  tr('推荐', 'Recommended'),
                  tr('热门趋势', 'Trending'),
                  tr('最新发布', 'Latest releases'),
                  tr('最受欢迎', 'Most popular'),
                  tr('开发者旗下产品', 'Developer\'s apps'),
                ][settings.defaultCategory.clamp(0, 4)],
              ),
              trailing: const GlassChevron(),
              onPressed: () => _pickDefaultCategory(context),
            ),
          ],
        ),
      ],
    );
  }

  Future<bool?> _confirm(BuildContext context, String title, String body) {
    return showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: title,
        destructive: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(tr('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(tr('确定', 'OK')),
          ),
        ],
        child: Text(body),
      ),
    );
  }

  Future<void> _pickDownloadPlatform(BuildContext context) async {
    final chosen = await showChoiceSheet(
      context,
      title: tr('下载包系统', 'Download package platform'),
      labels: [for (final p in DownloadPlatform.values) p.label],
      subtitles: [for (final p in DownloadPlatform.values) p.description],
      current: DownloadPlatform.values.indexOf(settings.downloadPlatform),
    );
    if (chosen != null) {
      final platform = DownloadPlatform.values[chosen];
      _update((s) => s.downloadPlatform = platform);
      if (context.mounted) {
        showBanner(
          context,
          tr(
            '下载包系统已改为 ${platform.shortLabel}，详情页与卡片下载按此挑包',
            'Download platform changed to ${platform.shortLabel}; detail and card downloads now follow it',
          ),
        );
      }
    }
  }

  Future<void> _pickArch(BuildContext context) async {
    final chosen = await showChoiceSheet(
      context,
      title: tr('目标架构', 'Target architecture'),
      labels: [for (final a in TargetArch.values) a.label],
      current: TargetArch.values.indexOf(settings.targetArch),
    );
    if (chosen != null) {
      final arch = TargetArch.values[chosen];
      _update((s) => s.targetArch = arch);
      state.invalidateUpdateCache();
      if (context.mounted) {
        showBanner(
          context,
          tr('目标架构已改为 ${arch.id}', 'Target architecture changed to ${arch.id}'),
        );
      }
    }
  }

  Future<void> _pickDefaultTab(BuildContext context) async {
    final labels = [
      tr('发现', 'Discover'),
      tr('搜索', 'Search'),
      tr('应用库', 'Library'),
      state.favoritesTabLabel,
      tr('设置', 'Settings'),
    ];
    final chosen = await _pickIndex(
      context,
      tr('启动默认页', 'Start default page'),
      labels,
      settings.defaultTab,
    );
    if (chosen != null) _update((s) => s.defaultTab = chosen);
  }

  Future<void> _pickDefaultCategory(BuildContext context) async {
    final labels = [
      tr('推荐', 'Recommended'),
      tr('热门趋势', 'Trending'),
      tr('最新发布', 'Latest releases'),
      tr('最受欢迎', 'Most popular'),
      tr('开发者旗下产品', 'Developer\'s apps'),
    ];
    final chosen = await _pickIndex(
      context,
      tr('发现默认分类', 'Discover default categories'),
      labels,
      settings.defaultCategory,
    );
    if (chosen != null) _update((s) => s.defaultCategory = chosen);
  }

  Future<int?> _pickIndex(
    BuildContext context,
    String title,
    List<String> labels,
    int current,
  ) => showChoiceSheet(
    context,
    title: title,
    labels: labels,
    current: labels.isEmpty ? 0 : current.clamp(0, labels.length - 1),
  );

  Future<void> _resetPersonalization(BuildContext context) async {
    final ok = await _confirm(
      context,
      tr('恢复个性化默认？', 'Restore personalized default?'),
      tr(
        '外观、玻璃、启动页等恢复默认；GitHub 加速配置、收藏、识别关联、安装记录不动。',
        'Appearance, glass and startup page are restored to defaults; GitHub acceleration settings, favorites, recognition associations, and installation records remain unchanged.',
      ),
    );
    if (ok == true) {
      _update((s) => s.resetPersonalization());
      hapticsEnabled = settings.haptics;
      if (context.mounted) {
        showBanner(
          context,
          tr('个性化已恢复默认', 'Personalization has been restored to default'),
        );
      }
    }
  }
}

class _ColorDot extends StatelessWidget {
  const _ColorDot(this.color);
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    width: 22,
    height: 22,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

class AboutPage extends StatelessWidget {
  const AboutPage({super.key, required this.state, this.fromTab = false});

  final AppState state;

  /// 侧边栏入口：无返回按钮、标题只出现一次（外层顶栏已有「关于」）；
  /// 设置入口（push）：有返回按钮。
  final bool fromTab;

  /// 点「版本」行检查更新（lhj 2026-12-24：删去下方重复的
  /// 「发现新版/检查 GitApps 更新」条目，只保留版本行一个入口）：
  /// 立即联网检查，最后通知
  /// 提示「当前已是最新版本」或「有新版可更新」并在通知上显示「更新」
  /// 按钮；点更新按钮自动跳往 GitApps 仓库页并自动下载安装新版。
  Future<void> _checkSelfUpdate(BuildContext context) async {
    showBanner(
      context,
      tr('正在检查 GitApps 更新…', 'Checking for GitApps updates…'),
    );
    try {
      final result = await state.checkSelfUpdateOnly();
      if (!context.mounted) return;
      if (!result.hasUpdate || result.release == null) {
        showBanner(context, result.message);
        return;
      }
      final release = result.release!;
      showBanner(
        context,
        result.message,
        actionLabel: tr('更新', 'Update'),
        onAction: () => _startSelfUpdate(context, release),
      );
    } on ApiException catch (e) {
      if (context.mounted) {
        showBanner(context, e.message, error: true);
      }
    }
  }

  /// 点通知「更新」按钮：先启动自动下载安装，再自动跳往仓库详情页，
  /// 下载进度与安装拉起走原有链路；完成后通知结果。
  Future<void> _startSelfUpdate(
    BuildContext context,
    Release release, {
    String line = 'auto',
  }) async {
    showBanner(
      context,
      state.settings.autoInstall
          ? tr(
              '正在下载新版 ${release.tag}，完成后自动安装…',
              'Downloading the new version ${release.tag}, it will be installed automatically after completion...',
            )
          : tr(
              '正在下载新版 ${release.tag}，自动安装已关，下载后手动安装',
              'Downloading new version ${release.tag}, automatic installation is turned off, manual installation after downloading',
            ),
    );
    // 不再自动跳仓库详情页：详情重载+翻译+全局玻璃与下载
    // 进度重绘叠加会假死（lhj 2026-12-25 仍报告卡死）；
    // 留在关于页，版本行下方实时显示下载/校验/安装进度。
    try {
      final message = await state.downloadSelfUpdate(release, line: line);
      if (context.mounted) showBanner(context, message);
    } on ApiException catch (e) {
      if (context.mounted) {
        // 直连连接类失败且未启用镜像：重试按钮直接改走镜像，
        // 不原地重复同一条已失败的直连线路。
        final mirrorRetry =
            e.connectionFailure &&
            line == 'auto' &&
            !state.settings.mirrorEnabled;
        showBanner(
          context,
          e.message,
          error: true,
          actionLabel: mirrorRetry
              ? tr('镜像重试', 'Retry via mirror')
              : tr('重试', 'Retry'),
          onAction: () => _startSelfUpdate(
            context,
            release,
            line: mirrorRetry ? 'mirror' : line,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        showBanner(
          context,
          tr('更新失败：${friendlyError(e)}', 'Update failed: ${friendlyError(e)}'),
          error: true,
          actionLabel: tr('重试', 'Retry'),
          onAction: () => _startSelfUpdate(context, release),
        );
      }
    }
  }

  /// 支持开发者半屏：先说明自愿/无权益，再外跳爱发电。
  /// 付款页走系统浏览器选择器，不用内置 WebView（防钓鱼观感
  /// 与 Cookie 混杂）；链接硬编码并经域名白名单校验。
  Future<void> _showSupportSheet(BuildContext context) async {
    await showSheet<void>(
      context: context,
      builder: (sheetContext) => PrismScaffold(
        bar: prismBar(
          sheetContext,
          AppBar(
            leading: IconButton(
              onPressed: () => Navigator.of(sheetContext).pop(),
              icon: const GlyphIcon(Glyphs.close),
              tooltip: tr('关闭', 'Close'),
            ),
            title: Text(tr('支持开发者', 'Support the developer')),
            centerTitle: true,
          ),
        ),
        body: SectionsView(
          children: [
            generateSection(
              title: tr('自愿赞助', 'Voluntary support'),
              footer: tr(
                'GitApps 免费使用，全部功能不因是否赞助而不同。'
                    '如果你愿意，可以自愿赞助开发者，用于服务器、'
                    '测试设备和持续维护。赞助不会解锁功能，'
                    '也不是购买服务；请量力而行，未成年人请勿赞助。'
                    '如误付请通过付款平台联系处理。',
                'GitApps is free to use and all features are the same '
                    'whether you support or not. If you wish, you can '
                    'voluntarily support the developer for servers, '
                    'test devices and ongoing maintenance. Support '
                    'unlocks nothing and is not a purchase of services; '
                    'please give within your means, and minors should '
                    'not support. For accidental payments, please '
                    'contact the payment platform.',
              ),
              items: [
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.external),
                  title: Text(tr('爱发电', 'Afdian')),
                  subtitle: Text(
                    tr(
                      '自愿赞助 · $afdianSupportUrl',
                      'Voluntary support · $afdianSupportUrl',
                    ),
                  ),
                  trailing: const GlassChevron(),
                  onPressed: () async {
                    final ok = await PlatformBridge.instance.openUrlChooser(
                      afdianSupportUrl,
                    );
                    if (!ok && sheetContext.mounted) {
                      showBanner(
                        sheetContext,
                        tr(
                          '打开爱发电失败，请检查浏览器后重试',
                          'Failed to open Afdian, please check your browser and try again',
                        ),
                        error: true,
                      );
                    }
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showLicense(
    BuildContext context,
    String title,
    String asset,
  ) async {
    String text;
    try {
      text = await rootBundle.loadString(asset);
    } catch (_) {
      text = tr(
        '许可文本加载失败，请到项目仓库查看。',
        'The license text failed to load, please check the project repository.',
      );
    }
    if (!context.mounted) return;
    await showSheet<void>(
      context: context,
      builder: (context) => PrismScaffold(
        bar: prismBar(
          context,
          AppBar(
            leading: IconButton(
              onPressed: () => Navigator.of(context).pop(),
              icon: const GlyphIcon(Glyphs.close),
              tooltip: tr('关闭', 'Close'),
            ),
            title: Text(title),
            centerTitle: true,
          ),
        ),
        body: ListView(
          padding: EdgeInsets.fromLTRB(
            20,
            context.contentTopPadding,
            20,
            24 + context.bottomInset,
          ),
          children: [
            SelectableText(
              text,
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: context.colorScheme.onSurface),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 侧边栏入口：外层顶栏已有「关于」，这里不再套一层顶栏，
    // 无返回按钮、标题不重复；设置入口 push 进来则带返回顶栏。
    if (fromTab) return _sections(context);
    return PrismScaffold(
      bar: prismBar(
        context,
        AppBar(
          leading: const GlassBackButton(),
          title: Text(tr('关于', 'About')),
        ),
      ),
      body: _sections(context),
    );
  }

  Widget _sections(BuildContext context) {
    // 监听登录态：关于文案与当前登录状态一致，登录/退出即时更新。
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => _sectionsContent(context),
    );
  }

  Widget _sectionsContent(BuildContext context) {
    // 关于页横屏分两页、两页同时滑动；竖屏单页原样。
    return SyncedTwoPaneSections(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            AppPageMetrics.horizontal,
            8,
            AppPageMetrics.horizontal,
            4,
          ),
          child: GlassSurface(
            radius: AppCorner.xl,
            padding: const EdgeInsets.all(12),
            color: context.colorScheme.surfaceContainerHighest,
            child: Column(
              children: [
                BrandMark(
                  size: 92,
                  foreground: context.colorScheme.onSurface,
                  detail: context.colorScheme.surfaceContainerHighest,
                ),
                const SizedBox(height: AppSpace.md),
                Text(
                  'GitApps',
                  style: AppTextStyle.title1
                      .of(context)
                      .copyWith(color: context.colorScheme.onSurface),
                ),
                Text(
                  tr(
                    '发现、更新 GitHub 开源应用',
                    'Discover and update GitHub open source applications',
                  ),
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: context.colorScheme.onSurfaceVariant),
                ),
                if (state.hasSelfUpdate && !state.settings.hideUpdateHints) ...[
                  const SizedBox(height: AppSpace.md),
                  GlassSurface(
                    layer: GlassLayer.decorative,
                    radius: AppCorner.full,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    color: context.colorScheme.error,
                    tint: context.colorScheme.error,
                    child: Text(
                      tr(
                        '有新版 ${state.selfUpdateTag}',
                        'There is a new version ${state.selfUpdateTag}',
                      ),
                      style: const TextStyle(
                        color: Color(0xFFFFFFFF),
                        fontSize: 12,
                        height: 1.2,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        // 支持开发者+赞助排行榜在软件图标品牌卡下方（lhj 2026-12-24 更正）：
        // 不在最顶上；爱发电链接填好且非商店版才显示，
        // 点按仍走半屏说明 + 系统浏览器外跳，不内嵌支付。
        if (supportEntryVisible)
          generateSection(
            items: [
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.star),
                title: Text(tr('支持开发者', 'Support the developer')),
                subtitle: Text(
                  tr(
                    '自愿赞助 · 爱发电，不解锁任何功能',
                    'Voluntary support via Afdian, unlocks nothing',
                  ),
                ),
                trailing: const GlassChevron(),
                onPressed: () => _showSupportSheet(context),
              ),
              // 赞助排行榜（lhj 2026-12-24）：爱发电 query-sponsor
              // 需创作者 user_id+API Token 签名，Token 不能内置进
              // APK（人人可提取冒用），公开主页也无赞助者名单接口，
              // 故不造假名单；入口外跳爱发电主页查看，待有服务端
              // 中转后再接真榜单。
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.star),
                title: Text(tr('赞助排行榜', 'Sponsor ranking')),
                subtitle: Text(
                  tr(
                    '在爱发电主页查看赞助者（榜单数据需创作者授权，暂不内置）',
                    'View supporters on the Afdian page (ranking data needs creator authorization)',
                  ),
                ),
                trailing: const GlassChevron(),
                onPressed: () async {
                  final ok = await PlatformBridge.instance.openUrlChooser(
                    afdianSupportUrl,
                  );
                  if (!ok && context.mounted) {
                    showBanner(
                      context,
                      tr(
                        '打开爱发电失败，请检查浏览器后重试',
                        'Failed to open Afdian, please check your browser and try again',
                      ),
                      error: true,
                    );
                  }
                },
              ),
            ],
          ),
        generateSection(
          title: 'GitApps',
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.info),
              title: Text(tr('版本', 'Version')),
              subtitle: Text(
                state.hasSelfUpdate && !state.settings.hideUpdateHints
                    ? tr(
                        'v${AppState.selfVersion} ${AppState.selfIsPreview ? '非正式版' : '正式版'}（内部版本号 ${AppState.selfVersionCode}）· 有新版 ${state.selfUpdateTag}，点按检查并更新',
                        '${AppState.selfIsPreview ? 'Pre-release' : 'Stable release'} ${AppState.selfVersion} (内部版本号 ${AppState.selfVersionCode}) · There is a new version ${state.selfUpdateTag}, tap to check and update',
                      )
                    : tr(
                        'v${AppState.selfVersion} ${AppState.selfIsPreview ? '非正式版' : '正式版'}（内部版本号 ${AppState.selfVersionCode}）· 点按检查更新',
                        '${AppState.selfIsPreview ? 'Pre-release' : 'Stable release'} ${AppState.selfVersion} (内部版本号 ${AppState.selfVersionCode}) · Tap to check for updates',
                      ),
              ),
              trailing: _dotChevron(
                context,
                state.hasSelfUpdate && !state.settings.hideUpdateHints,
              ),
              onPressed: () => _checkSelfUpdate(context),
            ),
            ValueListenableBuilder(
              valueListenable: state.download,
              builder: (context, download, _) {
                if (!download.running) return const SizedBox.shrink();
                final pct = download.total > 0
                    ? ' ${(download.downloaded * 100 ~/ download.total).clamp(0, 100)}%'
                    : '';
                return Padding(
                  padding: EdgeInsets.fromLTRB(
                    AppPageMetrics.horizontal,
                    4,
                    AppPageMetrics.horizontal,
                    8,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${download.status}$pct'),
                      const SizedBox(height: AppSpace.sm),
                      LinearProgressIndicator(
                        value: download.total > 0
                            ? (download.downloaded / download.total).clamp(
                                0.0,
                                1.0,
                              )
                            : null,
                      ),
                    ],
                  ),
                );
              },
            ),
            DecorationListItem(
              leading: GlyphIcon(AppGlyphs.info),
              title: Text(tr('开发者', 'Developer')),
              subtitle: Text(tr('lhjyxy / 雪鉴憬潜', 'Lhjyxy / Xue Jian Qian')),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.external),
              title: Text(tr('GitApps 仓库', 'GitApps repository')),
              subtitle: const Text(
                'lhjyxy/GitApps · github.com/lhjyxy/GitApps',
              ),
              trailing: const GlassChevron(),
              onPressed: () => openRepoLink(
                context,
                state,
                'https://github.com/lhjyxy/GitApps',
              ),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.external),
              title: const Text('GitHub'),
              subtitle: const Text('lhjyxy · github.com/lhjyxy'),
              trailing: const GlassChevron(),
              onPressed: () =>
                  openWeb(context, state, 'https://github.com/lhjyxy'),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.info),
              title: Text(tr('哔哩哔哩', 'Bilibili')),
              subtitle: Text(tr('雪鉴憬潜', 'Xuejian Jingqian')),
              trailing: const GlassChevron(),
              onPressed: () => openWeb(
                context,
                state,
                'https://m.bilibili.com/space/3546932943260107',
              ),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.info),
              title: Text(tr('酷安', 'Cool')),
              subtitle: Text(tr('雪鉴憬潜', 'Xuejian Jingqian')),
              trailing: const GlassChevron(),
              onPressed: () =>
                  openWeb(context, state, 'https://www.coolapk.com/u/42280439'),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.info),
              title: Text(tr('开发者反馈群', 'Developer feedback group')),
              subtitle: Text(
                tr(
                  'QQ 群 1047855665 · bug 反馈交流',
                  'QQ group 1047855665 · bug feedback exchange',
                ),
              ),
              trailing: const GlassChevron(),
              onPressed: () async {
                // 直接跳 QQ 加群，不进浏览器；未装 QQ 才回退群链接。
                final ok = await PlatformBridge.instance.openQqGroup(
                  '1047855665',
                );
                if (!ok && context.mounted) {
                  openWeb(
                    context,
                    state,
                    'https://qun.qq.com/universal-share/share?ac=1&authKey=%2BhU1hR9b859Q0T5AguoJOqis%2BTXc9bZyn%2FLc%2FEvq0i33dqRWwSnv93e9FCVLWuVm&busi_data=eyJncm91cENvZGUiOiIxMDQ3ODU1NjY1IiwidG9rZW4iOiJta1I2Y3AvY2Fxb3lXKytSMVN3T0tzUXA1MnMxT0pYaVJ1YTR5Q2ZFTkhsUmNtejNLb0JTSUtIVW9INFlBVWh2IiwidWluIjoiMjkwOTMwNDk2NyJ9&data=AMmw9sWUf9dK-6ZgLEkovjY-68nQTPOL3M4H3cxNbDQkqCoUQGO40tR9fJNh3yGqS0b69NX4pzgBUxqaKw8kxw&svctype=4&tempid=h5_group_info',
                  );
                }
              },
            ),
          ],
        ),
        generateSection(
          title: tr('开源出处', 'Open source provenance'),
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.file),
              title: Text(tr('prism_ui（界面库）', 'Prism_ui (interface library)')),
              subtitle: const Text('chen08209/prism_ui v0.2.0 · GPL-3.0'),
              trailing: const GlassChevron(),
              onPressed: () => _showLicense(
                context,
                tr('GPL-3.0 许可', 'GPL-3.0 License'),
                'assets/licenses/GPL-3.0.txt',
              ),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.file),
              title: Text(tr('本地识别库（数据来源）', 'Local recognition database')),
              subtitle: Text(
                tr(
                  '包名与仓库映射提炼自 F-Droid、IzzyOnDroid、Guardian Project、microG 与 Obtainium 配置库，仅保留事实字段',
                  'Package-to-repository mapping distilled from F-Droid, IzzyOnDroid, Guardian Project, microG and the Obtainium config library; factual fields only',
                ),
              ),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.file),
              title: Text(
                tr('komi-store（功能与后端）', 'Komi-store (functions and backend)'),
              ),
              subtitle: const Text('komi-store/komi-store · Apache-2.0'),
              trailing: const GlassChevron(),
              onPressed: () => _showLicense(
                context,
                tr('Apache-2.0 许可', 'Apache-2.0 License'),
                'assets/licenses/Apache-2.0.txt',
              ),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.external),
              title: Text(
                tr('Forui（排版规则参考）', 'Forui (typesetting rules reference)'),
              ),
              subtitle: const Text('duobaseio/forui · MIT'),
              trailing: const GlassChevron(),
              onPressed: () =>
                  openWeb(context, state, 'https://github.com/duobaseio/forui'),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.external),
              title: const Text('Flutter'),
              subtitle: const Text('flutter/flutter · BSD-3-Clause'),
              trailing: const GlassChevron(),
              onPressed: () =>
                  openWeb(context, state, 'https://github.com/flutter/flutter'),
            ),
          ],
        ),
      ],
    );
  }
}

/// 刷项目板块仪表盘编辑（15 块）：通用 PanelEditPage
/// （真实预览卡长按拖排序、右上减号移除、下方「可
/// 添加」加号加回、右上对勾完成、抖动）。预览用刷
/// 项目卡同款件与示例数据，所见形态与实际渲染一致；
/// 顺序/显隐即时落盘，增删只走这里（设置冗余开关
/// 已删）。刷项目顶部「修改」入口同此页。
Widget swipeBlockEditPage(AppState state) => _SwipeBlockEditPage(state: state);

class _SwipeBlockEditPage extends StatelessWidget {
  const _SwipeBlockEditPage({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final s = state.settings;
    Widget statPreview(List<(String, String)> cells, int columns) =>
        RepoStatGrid(cells: cells, columns: columns);
    int cols(BuildContext context) =>
        MediaQuery.sizeOf(context).width > 520 ? 4 : 2;
    TextStyle label(BuildContext context) => AppTextStyle.footnote
        .of(context)
        .copyWith(color: context.colorScheme.onSurfaceVariant);
    Widget chips(BuildContext context, List<String> labels) => Wrap(
      spacing: 10,
      runSpacing: 6,
      children: [
        for (final t in labels)
          GlassSurface(
            layer: GlassLayer.control,
            radius: 999,
            color: context.colorScheme.surfaceContainerHighest,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            child: Text(
              t,
              style: AppTextStyle.caption2
                  .of(context)
                  .copyWith(color: context.colorScheme.onSurfaceVariant),
            ),
          ),
      ],
    );
    Widget usersPreview(BuildContext context, String name) => Row(
      children: [
        Text(name, style: label(context)),
        const SizedBox(width: AppSpace.sm),
        for (var i = 0; i < 5; i++)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: GlassSurface(
              layer: GlassLayer.control,
              radius: AppCorner.sm,
              color: context.colorScheme.surfaceContainerHighest,
              padding: const EdgeInsets.all(4),
              child: const GlyphIcon(AppGlyphs.person, size: 16),
            ),
          ),
      ],
    );
    PanelEditItem item(
      String id,
      String zh,
      String en,
      WidgetBuilder preview,
    ) => PanelEditItem(
      id: id,
      name: tr(zh, en),
      glyph: AppGlyphs.compass,
      preview: preview,
    );
    return PanelEditPage(
      title: tr('刷项目板块编辑', 'Edit swipe panels'),
      reduceMotion: s.reduceMotion,
      order: s.swipeBlockOrder,
      shown: s.swipeShownBlocks,
      onChanged: (order, shown) {
        state.updateSettings((s) {
          s.swipeBlockOrder = order;
          s.swipeShownBlocks = shown;
        });
      },
      items: [
        item(
          'topics',
          '标签',
          'Topics',
          (context) =>
              chips(context, const ['flutter', 'android', 'open-source']),
        ),
        item(
          'stats',
          '关键数字',
          'Key stats',
          (context) => statPreview([
            (tr('下载', 'Downloads'), '12.3k'),
            ('★ ${tr('星标', 'Stars')}', '1,234'),
            (tr('最新', 'Latest'), 'v1.8.0'),
            (tr('更新', 'Updated'), '2027-01-01'),
          ], cols(context)),
        ),
        item(
          'activity',
          '活跃曲线',
          'Activity chart',
          (context) => SizedBox(
            height: 96,
            child: LineChart.monotone(
              values: const [12, 18, 16, 26, 34, 31, 45, 58, 72, 96],
              revision: 0,
              capacity: 5,
              minScale: 96,
              color: context.colorScheme.primary,
            ),
          ),
        ),
        item(
          'downloads',
          '各版本下载',
          'Downloads by version',
          (context) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('各版本下载量', 'Downloads by version'), style: label(context)),
              const SizedBox(height: AppSpace.xs),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (final h in const [14.0, 22.0, 30.0, 44.0])
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: GlassSurface(
                        layer: GlassLayer.control,
                        radius: 3,
                        color: context.colorScheme.primary,
                        padding: EdgeInsets.zero,
                        child: SizedBox(width: 18, height: h),
                      ),
                    ),
                ],
              ),
              Text(
                'v1.6 1.2k · v1.7 3.4k · v1.8 8.9k',
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: context.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        item(
          'languages',
          '语言占比',
          'Languages',
          (context) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ProportionBar(
                segments: [
                  (value: 720, color: context.colorScheme.primary),
                  (value: 180, color: context.colorScheme.tertiary),
                  (value: 100, color: context.colorScheme.secondary),
                ],
              ),
              const SizedBox(height: AppSpace.xs),
              Text(
                'Dart 72% · Kotlin 18% · ${tr('其他', 'Other')} 10%',
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: context.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        item(
          'contributors',
          '贡献者',
          'Contributors',
          (context) => usersPreview(context, tr('贡献者', 'Contributors')),
        ),
        item(
          'health',
          '资料完整度',
          'Profile completeness',
          (context) => Text(
            tr('资料完整度 86%', 'Profile completeness 86%'),
            style: label(context),
          ),
        ),
        item(
          'detail',
          '详细格',
          'Detail grid',
          (context) => statPreview([
            (tr('许可证', 'License'), 'GPL-3.0'),
            (tr('语言', 'Language'), 'Dart'),
            (tr('安装包大小', 'Package size'), '24 MB'),
            (tr('仓库类型', 'Type'), tr('主仓库', 'Original')),
          ], cols(context)),
        ),
        item(
          'notes',
          '更新公告',
          'Release notes',
          (context) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('最新更新公告 v1.8.0', 'Latest release notes v1.8.0'),
                style: label(context),
              ),
              const SizedBox(height: AppSpace.xs),
              Text(
                tr(
                  '本版修复与改进说明，公告按排版渲染显示……',
                  'Fixes and improvements, rendered with formatting…',
                ),
                style: AppTextStyle.footnote.of(context),
                maxLines: 3,
              ),
            ],
          ),
        ),
        item(
          'reason',
          '推荐理由',
          'Why recommended',
          (context) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('推荐理由', 'Why recommended'), style: label(context)),
              const SizedBox(height: AppSpace.xs),
              Text(
                tr('有安卓安装包，可直接下载安装；热门软件', 'Android package available; popular'),
                style: AppTextStyle.footnote.of(context),
                maxLines: 2,
              ),
            ],
          ),
        ),
        item(
          'author',
          '作者信息',
          'Author',
          (context) => Row(
            children: [
              GlassSurface(
                layer: GlassLayer.control,
                radius: AppCorner.md,
                color: context.colorScheme.surfaceContainerHighest,
                padding: const EdgeInsets.all(10),
                child: const GlyphIcon(AppGlyphs.person, size: 20),
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('lhjyxy', style: AppTextStyle.body.of(context)),
                    Text(
                      tr('仓库 12 · 关注者 345', '12 repos · 345 followers'),
                      style: label(context),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        item(
          'assets',
          '最新版资产',
          'Latest release assets',
          (context) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('最新版资产', 'Latest release assets'), style: label(context)),
              const SizedBox(height: AppSpace.xs),
              for (final name in const [
                'app-arm64-v8a-release.apk',
                'app-universal-release.apk',
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          name,
                          style: AppTextStyle.footnote.of(context),
                          maxLines: 2,
                          softWrap: true,
                        ),
                      ),
                      Text('24 MB · ↓1.2k', style: label(context)),
                    ],
                  ),
                ),
            ],
          ),
        ),
        item(
          'watchers',
          '关注者',
          'Watchers',
          (context) => usersPreview(context, tr('关注者', 'Watchers')),
        ),
        item(
          'webstats',
          '仓库统计',
          'Repository stats',
          (context) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('仓库统计', 'Repository stats'), style: label(context)),
              Text(
                tr(
                  '提交 1,234 · 分支 12 · 发布 30',
                  '1,234 commits · 12 branches · 30 releases',
                ),
                style: AppTextStyle.footnote.of(context),
                maxLines: 2,
                softWrap: true,
              ),
            ],
          ),
        ),
        item(
          'community',
          '合并请求与讨论',
          'Pull requests & discussions',
          (context) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('合并请求与讨论', 'Pull requests & discussions'),
                style: label(context),
              ),
              Text(
                'PR #12 Fix search recall',
                style: AppTextStyle.footnote.of(context),
                maxLines: 2,
                softWrap: true,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
