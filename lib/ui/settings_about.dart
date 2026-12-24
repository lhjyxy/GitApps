// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 设置页（功能→个性化→高级→其他）+ 关于页。全部做实、即时生效。
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/api.dart';
import '../engine/models.dart';
import '../engine/platform.dart';
import '../engine/settings.dart';
import '../engine/state.dart';
import '../engine/update_logic.dart';
import 'bar.dart';
import 'browser.dart';
import 'common.dart';
import 'glyphs.dart';
import 'installed.dart';
import 'pages.dart';
import 'profile.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.state, this.category});

  final AppState state;

  /// null=设置主页（只留分类入口）；非 null=二级页分类名。
  final String? category;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  int? _cacheBytes;

  AppState get state => widget.state;
  AppSettings get settings => state.settings;

  @override
  void initState() {
    super.initState();
    _refreshCache();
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

  Widget _switchRow({
    required Glyph glyph,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return DecorationListItem(
      leading: GlyphIcon(glyph),
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(subtitle),
      trailing: Switch(value: value, onChanged: onChanged),
      onPressed: () => onChanged(!value),
    );
  }

  Future<void> _pickMirror() async {
    List<Mirror> mirrors;
    try {
      mirrors = await Api.instance.mirrors();
    } on ApiException catch (e) {
      if (mounted) showBanner(context, e.message, error: true);
      return;
    }
    if (!mounted) return;
    final chosen = await showSheet<Mirror>(
      context: context,
      builder: (context) => PrismScaffold(
        bar: prismBar(
          context,
          AppBar(
            leading: IconButton(
              onPressed: () => Navigator.of(context).pop(),
              icon: const GlyphIcon(Glyphs.close),
              tooltip: '关闭',
            ),
            title: const Text('选择下载镜像'),
            centerTitle: true,
          ),
        ),
        body: SectionsView(
          children: [
            generateSection(
              items: [
                for (final mirror in mirrors)
                  DecorationListItem(
                    leading: const GlyphIcon(AppGlyphs.link),
                    title: Text(mirror.name),
                    subtitle: Text(
                      '${mirror.urlTemplate}'
                      '${mirror.status.isNotEmpty ? ' · ${mirror.status}' : ''}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    isSelected: settings.mirrorId == mirror.id,
                    trailing: SelectionCheck(
                      visible: settings.mirrorId == mirror.id,
                    ),
                    onPressed: () => Navigator.of(context).pop(mirror),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    if (chosen != null) {
      _update((s) {
        s.mirrorId = chosen.id;
        s.mirrorName = chosen.name;
        s.mirrorTemplate = chosen.urlTemplate;
      });
      if (mounted) showBanner(context, '已选镜像 ${chosen.name}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final category = widget.category;
    if (category == null) return _home(context);
    final title = switch (category) {
      'download' => '下载与更新',
      'library' => '应用库与识别',
      'advanced' => '高级与诊断',
      'tabs' => '标签栏与首页',
      _ => '外观与个性化',
    };
    return PrismScaffold(
      bar: prismBar(
        context,
        AppBar(leading: const GlassBackButton(), title: Text(title)),
      ),
      body: SectionsView(
        children: [
          switch (category) {
            'download' => _downloadSection(),
            'library' => _librarySection(),
            'advanced' => _advancedSection(),
            'tabs' => _tabsHomeSection(),
            _ => _appearanceSection(),
          },
        ],
      ),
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
      return DecorationListItem(
        leading: GlyphIcon(glyph),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
        onPressed: () =>
            pushPage(context, SettingsPage(state: state, category: category)),
      );
    }

    return SectionsView(
      children: [
        generateSection(
          title: '分类',
          items: [
            entry(
              AppGlyphs.star,
              '外观与个性化',
              '主题、种子色、玻璃、减动画、启动页',
              'appearance',
              GlyphTone.data,
            ),
            entry(
              AppGlyphs.download,
              '下载与更新',
              '目标架构、自动检查、自动安装、镜像',
              'download',
              GlyphTone.connection,
            ),
            entry(
              AppGlyphs.compass,
              '应用库与识别',
              '自动识别开关与识别结果',
              'library',
              GlyphTone.system,
            ),
            entry(
              AppGlyphs.phone,
              '标签栏与首页',
              '标签显示/独立搜索、启动默认页、发现默认分类',
              'tabs',
              GlyphTone.data,
            ),
            entry(
              AppGlyphs.log,
              '高级与诊断',
              '预加载、帧率诊断、备份、下载缓存',
              'advanced',
              GlyphTone.settings,
            ),
            if (!settings.showSearchTab)
              DecorationListItem(
                leading: const GlyphIcon(Glyphs.search),
                title: const Text('搜索'),
                subtitle: const Text('已从标签栏取消，在这里进入'),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => pushPage(
                  context,
                  PrismScaffold(
                    bar: prismBar(context, const AppBar(title: Text('搜索'))),
                    body: SearchPage(state: state),
                  ),
                ),
              ),
            if (!settings.showLibraryTab)
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.phone),
                title: const Text('应用库'),
                subtitle: const Text('已从标签栏取消，在这里进入'),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => pushPage(
                  context,
                  PrismScaffold(
                    bar: prismBar(context, const AppBar(title: Text('应用库'))),
                    body: InstalledPage(state: state),
                  ),
                ),
              ),
            if (!settings.showFavoritesTab)
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.star),
                title: const Text('收藏'),
                subtitle: const Text('已从标签栏取消，在这里进入'),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
                onPressed: () => pushPage(
                  context,
                  PrismScaffold(
                    bar: prismBar(context, const AppBar(title: Text('收藏'))),
                    body: FavoritesPage(
                      state: state,
                      onGoDiscover: () => Navigator.of(context).pop(),
                    ),
                  ),
                ),
              ),
            // GitHub 登录入口：未登录在这里登录（「我的」标签登录后才出现）；
            // 已登录显示账号，点进「我的」页。Token 只存本机不转发。
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.person),
              title: Text(
                state.isLoggedIn
                    ? 'GitHub：${state.githubUser?.login ?? ''}'
                    : '登录 GitHub',
              ),
              subtitle: Text(
                state.isLoggedIn ? '收藏即星标，点进「我的」' : '登录后收藏就是星标，未登录本地收藏',
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () => state.isLoggedIn
                  ? pushPage(
                      context,
                      PrismScaffold(
                        bar: prismBar(context, const AppBar(title: Text('我的'))),
                        body: ProfilePage(state: state),
                      ),
                    )
                  : showGithubLogin(context, state),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.info),
              title: const Text('关于 GitApps'),
              subtitle: const Text('版本、开源出处与许可'),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () => pushPage(context, AboutPage(state: state)),
            ),
          ],
        ),
      ],
    );
  }

  Widget _downloadSection() {
    return generateSection(
      title: '下载与更新',
      footer:
          '自动更新按目标架构挑包：优先该架构，其次通用包；'
          '只有其他架构时不乱下，会让你手动选。',
      items: [
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.phone),
          title: const Text('目标架构'),
          subtitle: Text('下载与更新优先 ${settings.targetArch.id} 包'),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () => _pickArch(context),
        ),
        _switchRow(
          glyph: AppGlyphs.update,
          title: '自动检查更新',
          subtitle: '进入应用库自动检查已关联应用的新版',
          value: settings.autoCheckUpdates,
          onChanged: (v) => _update((s) => s.autoCheckUpdates = v),
        ),
        _switchRow(
          glyph: AppGlyphs.download,
          title: '下载完成自动安装',
          subtitle: '关掉后只下载，手动安装',
          value: settings.autoInstall,
          onChanged: (v) => _update((s) => s.autoInstall = v),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: const Text('安装方式'),
          subtitle: Text(switch (settings.installMethod) {
            'auto' =>
              '自动：${settings.installPriority.map((m) => installMethodLabels[m] ?? m).join(' → ')}',
            'root' => 'Root 静默安装',
            'shizuku' => 'Shizuku 静默安装',
            'dhizuku' => 'Dhizuku 静默安装',
            'thirdParty' =>
              '第三方安装器：${settings.thirdPartyInstallerLabel.isEmpty ? '未选择' : settings.thirdPartyInstallerLabel}',
            _ => '系统安装器（默认）',
          }),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () => _pickInstallMethod(context),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: const Text('自动安装优先级'),
          subtitle: Text(
            settings.installPriority
                .map((m) => installMethodLabels[m] ?? m)
                .join(' → '),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () => _installPrioritySheet(context),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: const Text('自动申请安装权限'),
          subtitle: const Text('依次申请 Root / Shizuku / Dhizuku 授权，已授权的自动跳过'),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final msg = await state.requestInstallPermissions();
            if (mounted) showBanner(this.context, msg);
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: const Text('下载线程数'),
          subtitle: Text(
            '${settings.downloadThreads} 线程（默认 16）；小文件自动降连接，'
            '线程过高可能被服务器限流或更耗电',
          ),
          onPressed: () async {
            final v = await showAppNumberDialog(
              context,
              title: '下载线程数',
              value: settings.downloadThreads.toDouble(),
              min: 1,
              max: 32,
              integer: true,
              suffixText: '线程',
            );
            if (v != null) _update((s) => s.downloadThreads = v.round());
          },
          trailing: SizedBox(
            width: 140,
            child: Slider(
              value: settings.downloadThreads.toDouble(),
              min: 1,
              max: 32,
              divisions: 31,
              label: '${settings.downloadThreads}',
              onChanged: (v) => _update((s) => s.downloadThreads = v.round()),
            ),
          ),
        ),
        _switchRow(
          glyph: AppGlyphs.link,
          title: '下载镜像',
          subtitle: settings.mirrorEnabled
              ? '当前：${settings.mirrorName.isEmpty ? '未选择' : settings.mirrorName}（第三方镜像有完整性风险）'
              : '默认直连 GitHub；镜像由第三方运营，有完整性风险',
          value: settings.mirrorEnabled,
          onChanged: (v) async {
            if (v && settings.mirrorTemplate.isEmpty) {
              await _pickMirror();
              if (settings.mirrorTemplate.isEmpty) return;
            }
            _update((s) => s.mirrorEnabled = v);
          },
        ),
        if (settings.mirrorEnabled)
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.link),
            title: const Text('选择镜像'),
            subtitle: Text(
              settings.mirrorName.isEmpty ? '未选择' : settings.mirrorName,
            ),
            trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
            onPressed: _pickMirror,
          ),
        _switchRow(
          glyph: AppGlyphs.refresh,
          title: '镜像自动切换',
          subtitle: '下载失败或超时自动换下一个镜像，最终回退直连；第三方镜像有完整性风险',
          value: settings.mirrorAutoSwitch,
          onChanged: (v) => _update((s) => s.mirrorAutoSwitch = v),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: const Text('安装选择顺序（自动）'),
          subtitle: Text(
            settings.pickOrder.map((c) => pickCriteria[c] ?? c).join(' → '),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () => _pickOrderSheet(context),
        ),
        _switchRow(
          glyph: AppGlyphs.refresh,
          title: '后台自动下载安装',
          subtitle:
              '默认关；开后不打开应用也定时检查、后台下载并按安装方式安装'
              '（Root/Shizuku 静默，系统安装器只能通知点按确认）',
          value: settings.backgroundAutoUpdate,
          onChanged: (v) async {
            _update((s) => s.backgroundAutoUpdate = v);
            await PlatformBridge.instance.setBackgroundAutoUpdate(v);
            if (mounted) {
              showBanner(
                context,
                v ? '后台自动更新已开启，会立即检查一次' : '后台自动更新已关闭，后台任务已取消',
              );
            }
          },
        ),
        if (settings.backgroundAutoUpdate)
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.info),
            title: const Text('电池优化豁免（保活）'),
            subtitle: const Text('允许后台运行，避免系统杀掉定时任务'),
            trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
            onPressed: () async {
              final exempt = await PlatformBridge.instance.isBatteryExempt();
              if (exempt) {
                if (mounted) showBanner(context, '已豁免电池优化');
              } else {
                await PlatformBridge.instance.openBatterySettings();
              }
            },
          ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: const Text('清理已下载包'),
          subtitle: Text(
            state.downloadedPackages.isEmpty
                ? '暂无已下载包记录'
                : '已记录 ${state.downloadedPackages.length} 个，清理后需重新下载',
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () {
            final count = state.clearDownloadedPackages();
            showBanner(
              context,
              count < 0 ? '正在下载，不能清理已下载包' : '已清理 $count 个已下载包',
              error: count < 0,
            );
            setState(() {});
          },
        ),
      ],
    );
  }

  /// 安装方式选择：真检测 Root/Shizuku 可用性，未就绪明确标注；
  /// 第三方安装器从已装安装器应用里选。选择持久化即时生效。
  Future<void> _pickInstallMethod(BuildContext context) async {
    final status = await PlatformBridge.instance.installMethodStatus();
    if (!context.mounted) return;
    const methods = [
      'auto',
      'root',
      'shizuku',
      'dhizuku',
      'system',
      'thirdParty',
    ];
    final index = await showChoiceSheet(
      context,
      title: '安装方式',
      labels: const [
        '自动（按优先级）',
        'Root 静默',
        'Shizuku 静默',
        'Dhizuku 静默',
        '系统安装器',
        '第三方安装器',
      ],
      subtitles: [
        '',
        status.root ? '已检测到 Root，静默安装' : '未检测到 Root，未就绪',
        !status.shizukuInstalled
            ? '未安装 Shizuku，未就绪'
            : !status.shizukuRunning
            ? 'Shizuku 未运行，未就绪'
            : status.shizukuPermission
            ? 'Shizuku 已运行并授权，静默安装'
            : 'Shizuku 已运行，首次安装时会请求授权',
        status.dhizukuInstalled
            ? '已检测到 Dhizuku，需在 Dhizuku 中授权本应用'
            : '未安装 Dhizuku，未就绪',
        '系统确认安装',
        settings.thirdPartyInstallerLabel.isEmpty
            ? '选择已装的安装器应用'
            : '当前：${settings.thirdPartyInstallerLabel}',
      ],
      current: methods.indexOf(settings.installMethod).clamp(0, 5),
    );
    if (index == null || !context.mounted) return;
    final method = methods[index];
    if (method == 'thirdParty') {
      final apps = await PlatformBridge.instance.installerApps();
      if (!context.mounted) return;
      if (apps.isEmpty) {
        showBanner(context, '没找到可用的第三方安装器应用', error: true);
        return;
      }
      final chosen = await showChoiceSheet(
        context,
        title: '选择第三方安装器',
        labels: [for (final a in apps) a.label],
        subtitles: [for (final a in apps) a.packageName],
        // 名称重复（如多个「应用安装器」）靠图标+包名区分。
        leadings: [
          for (final a in apps) AppIcon(packageName: a.packageName, size: 40),
        ],
        current: apps
            .indexWhere(
              (a) => a.packageName == settings.thirdPartyInstallerPackage,
            )
            .clamp(0, apps.length - 1),
      );
      if (chosen == null) return;
      _update((s) {
        s.installMethod = 'thirdParty';
        s.thirdPartyInstallerPackage = apps[chosen].packageName;
        s.thirdPartyInstallerLabel = apps[chosen].label;
      });
    } else {
      _update((s) => s.installMethod = method);
    }
    if (mounted) setState(() {});
  }

  /// 自动安装优先级调整：点一项上移一位，真实生效并持久化。
  Future<void> _installPrioritySheet(BuildContext context) async {
    var order = List<String>.of(settings.installPriority);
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
                tooltip: '关闭',
              ),
              title: const Text('自动安装优先级'),
              centerTitle: true,
            ),
          ),
          body: SectionsView(
            children: [
              generateSection(
                title: '点一项上移（越靠前优先级越高）',
                footer:
                    '自动安装按此顺序真检测：识别到 Root/Shizuku/Dhizuku 权限就用，'
                    '未就绪或失败顺延下一个，系统安装器在三者之后。改动立即生效。',
                items: [
                  for (var i = 0; i < order.length; i++)
                    DecorationListItem(
                      title: Text(
                        '${i + 1}. ${installMethodLabels[order[i]] ?? order[i]}',
                      ),
                      subtitle: Text(i == 0 ? '最高优先级' : '点按上移一位'),
                      trailing: i == 0
                          ? null
                          : const GlyphIcon(AppGlyphs.arrowUp, size: 16),
                      onPressed: i == 0
                          ? null
                          : () {
                              setSheetState(() {
                                final item = order.removeAt(i);
                                order.insert(i - 1, item);
                              });
                              _update(
                                (s) => s.installPriority = List.of(order),
                              );
                            },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted) setState(() {});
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
                tooltip: '关闭',
              ),
              title: const Text('安装选择顺序'),
              centerTitle: true,
            ),
          ),
          body: SectionsView(
            children: [
              generateSection(
                title: '点一项上移（越靠前优先级越高）',
                footer:
                    '默认自动按此顺序挑包；改动立即生效，'
                    '应用库一键更新与详情下载都按新顺序。',
                items: [
                  for (var i = 0; i < order.length; i++)
                    DecorationListItem(
                      title: Text(
                        '${i + 1}. ${pickCriteria[order[i]] ?? order[i]}',
                      ),
                      subtitle: Text(i == 0 ? '最高优先级' : '点按上移一位'),
                      trailing: i == 0
                          ? null
                          : const GlyphIcon(AppGlyphs.arrowUp, size: 16),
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

  Widget _appearanceSection() {
    const themeModes = ['system', 'light', 'dark'];
    const themeLabels = ['跟随系统', '浅色', '深色'];
    const colorStyles = ['vivid', 'tinted', 'soft', 'monochrome'];
    const colorStyleLabels = ['鲜艳', '染色', '柔和', '单色'];
    const glassLabels = ['关闭', '标准（流畅优先）', '超强（折射明显，更吃性能）'];
    const frameLabels = ['关闭', '默认', '极其明显'];
    final seedName = seedColorPresets
        .where((preset) => preset.color == settings.seedColor)
        .map((preset) => preset.name)
        .firstOrNull;
    return generateSection(
      title: '外观与个性化',
      footer: '玻璃档位显式传参：标准档流畅优先，超强档折射更明显但更吃性能。',
      items: [
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.star),
          title: const Text('主题'),
          subtitle: Text(
            themeLabels[themeModes
                .indexOf(settings.themeMode)
                .clamp(0, themeLabels.length - 1)],
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: '主题',
              labels: themeLabels,
              current: themeModes
                  .indexOf(settings.themeMode)
                  .clamp(0, themeLabels.length - 1),
            );
            if (i != null) _update((s) => s.themeMode = themeModes[i]);
          },
        ),
        DecorationListItem(
          separated: false,
          title: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '种子色${seedName == null ? '' : '（$seedName）'}',
                  style: context.listTitleStyle,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final preset in seedColorPresets)
                      _SeedDot(
                        color: Color(preset.color),
                        name: preset.name,
                        selected: settings.seedColor == preset.color,
                        onPressed: () =>
                            _update((s) => s.seedColor = preset.color),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.star),
          title: const Text('配色风格'),
          subtitle: Text(
            colorStyleLabels[colorStyles
                .indexOf(settings.colorStyle)
                .clamp(0, colorStyleLabels.length - 1)],
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: '配色风格',
              labels: colorStyleLabels,
              current: colorStyles
                  .indexOf(settings.colorStyle)
                  .clamp(0, colorStyleLabels.length - 1),
            );
            if (i != null) _update((s) => s.colorStyle = colorStyles[i]);
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.star),
          title: const Text('液态玻璃'),
          subtitle: Text(glassLabels[settings.glass.clamp(0, 2)]),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: '液态玻璃',
              labels: glassLabels,
              current: settings.glass.clamp(0, 2),
            );
            if (i != null) _update((s) => s.glass = i);
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.phone),
          title: const Text('图标框'),
          subtitle: Text(
            '${frameLabels[settings.iconFrameMode.clamp(0, 2)]} · '
            '${settings.iconFrameColor == 0 ? '颜色跟随主题' : '自定义颜色'}',
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final i = await showChoiceSheet(
              context,
              title: '图标框',
              labels: frameLabels,
              subtitles: const ['头像与应用图标不描边', '默认描边', '加粗高对比描边'],
              current: settings.iconFrameMode.clamp(0, 2),
            );
            if (i != null) _update((s) => s.iconFrameMode = i);
          },
        ),
        DecorationListItem(
          separated: false,
          title: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('图标框颜色', style: context.listTitleStyle),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    _SeedDot(
                      color: context.colorScheme.primary,
                      name: '跟随主题',
                      selected: settings.iconFrameColor == 0,
                      onPressed: () => _update((s) => s.iconFrameColor = 0),
                    ),
                    for (final preset in seedColorPresets)
                      _SeedDot(
                        color: Color(preset.color),
                        name: preset.name,
                        selected: settings.iconFrameColor == preset.color,
                        onPressed: () =>
                            _update((s) => s.iconFrameColor = preset.color),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        _switchRow(
          glyph: AppGlyphs.refresh,
          title: '减动画',
          subtitle: '应用层拦截动画时长；标签栏果冻等库内漏网件仍会动',
          value: settings.reduceMotion,
          onChanged: (v) => _update((s) => s.reduceMotion = v),
        ),
        _switchRow(
          glyph: AppGlyphs.info,
          title: '触感反馈',
          subtitle: '点按标签与按钮时的轻震动',
          value: settings.haptics,
          onChanged: (v) {
            _update((s) => s.haptics = v);
            hapticsEnabled = v;
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.info),
          title: const Text('大字号封顶'),
          subtitle: Text(
            '系统字体放大时最多 ${settings.maxTextScale.toStringAsFixed(1)} 倍',
          ),
          onPressed: () async {
            final v = await showAppNumberDialog(
              context,
              title: '大字号封顶',
              value: settings.maxTextScale,
              min: 1.0,
              max: 2.0,
              suffixText: '倍',
            );
            if (v != null) _update((s) => s.maxTextScale = v);
          },
          trailing: SizedBox(
            width: 140,
            child: Slider(
              value: settings.maxTextScale,
              min: 1.0,
              max: 2.0,
              divisions: 10,
              label: settings.maxTextScale.toStringAsFixed(1),
              onChanged: (v) => _update((s) => s.maxTextScale = v),
            ),
          ),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.refresh),
          title: const Text('恢复个性化默认'),
          subtitle: const Text('只重置外观与启动项，不动收藏/识别/记录'),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () => _resetPersonalization(context),
        ),
      ],
    );
  }

  Widget _librarySection() {
    return generateSection(
      title: '应用库与识别',
      footer: '识别结果保存在本机；清除后下次进应用库重新识别。',
      items: [
        _switchRow(
          glyph: AppGlyphs.compass,
          title: '应用库自动识别',
          subtitle: '把包名、名称、签名指纹发给后端匹配仓库（匿名）',
          value: settings.autoRecognize,
          onChanged: (v) => _update((s) => s.autoRecognize = v),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.trash),
          title: const Text('清除识别结果'),
          subtitle: Text('已缓存 ${state.matches.length} 条识别记录'),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final ok = await _confirm(
              context,
              '清除识别结果？',
              '已关联关系会被清掉，下次进应用库重新识别。收藏与安装记录不动。',
            );
            if (ok == true) {
              state.clearRecognition();
              if (mounted) {
                setState(() {});
                showBanner(context, '识别结果已清除');
              }
            }
          },
        ),
      ],
    );
  }

  Widget _advancedSection() {
    return generateSection(
      title: '高级与诊断',
      footer:
          '预加载提前拉下一页、其他分类与头像，切换和翻页先填缓存不闪空；'
          '页数越大越流畅，也越费流量。关掉后只在滚动到底时加载。',
      items: [
        _switchRow(
          glyph: AppGlyphs.external,
          title: '内置浏览器',
          subtitle: settings.useBuiltInBrowser
              ? '已开启：仓库主页与开发者链接在应用内打开，下载链接走下载引擎'
              : '已关闭：网页跳系统浏览器打开',
          value: settings.useBuiltInBrowser,
          onChanged: (v) => _update((s) => s.useBuiltInBrowser = v),
        ),
        _switchRow(
          glyph: AppGlyphs.refresh,
          title: '预加载',
          subtitle: settings.preloadEnabled
              ? '已开启：提前加载后续页、其他分类与头像'
              : '已关闭：滚动到底才加载下一页',
          value: settings.preloadEnabled,
          onChanged: (v) => _update((s) => s.preloadEnabled = v),
        ),
        DecorationListItem(
          separated: false,
          title: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '预加载页数（当前 ${settings.preloadPages} 页）',
                  style: context.listTitleStyle,
                ),
                const SizedBox(height: 8),
                SegmentedControl<int>(
                  segments: const [(1, '1 页'), (2, '2 页'), (3, '3 页')],
                  value: settings.preloadPages.clamp(1, 3),
                  onChanged: (v) => _update((s) => s.preloadPages = v),
                ),
              ],
            ),
          ),
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.log),
          title: const Text('帧率诊断'),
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
                  showBanner(context, '帧率统计已清零，滑动列表后再回来查看');
                }
              : null,
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.download),
          title: const Text('备份导出'),
          subtitle: const Text('设置/收藏/关联/安装记录存为一个备份文件，不含密码令牌'),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final ok = await PlatformBridge.instance.exportBackupFile(
              'gitapps-backup.json',
              state.exportBackup(),
            );
            if (mounted) {
              showBanner(context, ok ? '备份已导出' : '已取消导出');
            }
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.refresh),
          title: const Text('备份恢复'),
          subtitle: const Text('从备份文件导入，校验通过才替换现有数据'),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final text = await PlatformBridge.instance.importBackupFile();
            if (text == null || !mounted) return;
            final ok = await _confirm(
              context,
              '恢复备份？',
              '当前设置、收藏、关联与安装记录会被备份内容替换。',
            );
            if (ok != true || !mounted) return;
            try {
              state.importBackup(text);
              // 恢复副作用全同步：帧诊断/触感/图标框/后台任务/缓存大小，
              // 外壳主题等经 state 通知即时重建，不留旧状态。
              FrameStats.instance.setEnabled(state.settings.frameDiagnostics);
              hapticsEnabled = state.settings.haptics;
              iconFrameMode = state.settings.iconFrameMode;
              iconFrameColor = state.settings.iconFrameColor;
              await PlatformBridge.instance.setBackgroundAutoUpdate(
                state.settings.backgroundAutoUpdate,
              );
              await _refreshCache();
              if (!mounted) return;
              setState(() {});
              showBanner(context, '备份恢复完成');
            } catch (e) {
              showBanner(
                context,
                '恢复失败，现有数据未改动：${e is FormatException ? e.message : e}',
                error: true,
              );
            }
          },
        ),
        DecorationListItem(
          leading: const GlyphIcon(AppGlyphs.folder),
          title: const Text('下载缓存'),
          subtitle: Text(
            _cacheBytes == null
                ? state.downloadDir
                : '${formatBytes(_cacheBytes ?? 0)} · ${state.downloadDir}',
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () async {
            final ok = await _confirm(
              context,
              '清空下载缓存？',
              '下载目录里的 APK 文件会被删除，已安装的应用不受影响。',
            );
            if (ok == true) {
              final cleared = await state.clearCache();
              await _refreshCache();
              if (mounted) {
                showBanner(
                  context,
                  cleared ? '下载缓存已清空' : '正在下载，不能清空缓存',
                  error: !cleared,
                );
              }
            }
          },
        ),
      ],
    );
  }

  /// 标签栏定制 + 首页自定义合并为一个板块（lhj 2026-12-23）。
  Widget _tabsHomeSection() {
    return Column(
      children: [
        generateSection(
          title: '标签栏定制',
          footer: '发现与设置不能取消；取消后改在设置主页进入。',
          items: [
            _switchRow(
              glyph: Glyphs.search,
              title: '搜索显示在标签栏',
              subtitle: '关掉后在设置主页进入搜索',
              value: settings.showSearchTab,
              onChanged: (v) => _update((s) {
                s.showSearchTab = v;
                if (!v) s.separateSearchButton = false;
              }),
            ),
            _switchRow(
              glyph: AppGlyphs.phone,
              title: '应用库显示在标签栏',
              subtitle: '关掉后在设置主页进入应用库',
              value: settings.showLibraryTab,
              onChanged: (v) => _update((s) => s.showLibraryTab = v),
            ),
            _switchRow(
              glyph: AppGlyphs.star,
              title: '收藏显示在标签栏',
              subtitle: '关掉后在设置主页进入收藏',
              value: settings.showFavoritesTab,
              onChanged: (v) => _update((s) => s.showFavoritesTab = v),
            ),
            _switchRow(
              glyph: AppGlyphs.info,
              title: '关于显示在标签栏',
              subtitle: '关掉后在设置主页进入关于',
              value: settings.showAboutTab,
              onChanged: (v) => _update((s) => s.showAboutTab = v),
            ),
            _switchRow(
              glyph: Glyphs.search,
              title: '独立搜索按钮样式',
              subtitle: '开启后搜索单独列在标签栏旁的圆形按钮；默认关，搜索在标签栏内',
              value: settings.separateSearchButton,
              onChanged: (v) => _update((s) {
                s.separateSearchButton = v;
                if (v) s.showSearchTab = true;
              }),
            ),
          ],
        ),
        generateSection(
          title: '首页自定义',
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.compass),
              title: const Text('启动默认页'),
              subtitle: Text(
                const ['发现', '搜索', '应用库', '收藏', '设置'][settings.defaultTab.clamp(
                  0,
                  4,
                )],
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () => _pickDefaultTab(context),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.star),
              title: const Text('发现默认分类'),
              subtitle: Text(
                const ['推荐', '热门趋势', '最新发布', '最受欢迎', '开发者旗下产品'][settings
                    .defaultCategory
                    .clamp(0, 4)],
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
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
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('确定'),
          ),
        ],
        child: Text(body),
      ),
    );
  }

  Future<void> _pickArch(BuildContext context) async {
    final chosen = await showChoiceSheet(
      context,
      title: '目标架构',
      labels: [for (final a in TargetArch.values) a.label],
      current: TargetArch.values.indexOf(settings.targetArch),
    );
    if (chosen != null) {
      final arch = TargetArch.values[chosen];
      _update((s) => s.targetArch = arch);
      state.invalidateUpdateCache();
      if (context.mounted) showBanner(context, '目标架构已改为 ${arch.id}');
    }
  }

  Future<void> _pickDefaultTab(BuildContext context) async {
    const labels = ['发现', '搜索', '应用库', '收藏', '设置'];
    final chosen = await _pickIndex(
      context,
      '启动默认页',
      labels,
      settings.defaultTab,
    );
    if (chosen != null) _update((s) => s.defaultTab = chosen);
  }

  Future<void> _pickDefaultCategory(BuildContext context) async {
    const labels = ['推荐', '热门趋势', '最新发布', '最受欢迎', '开发者旗下产品'];
    final chosen = await _pickIndex(
      context,
      '发现默认分类',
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
      '恢复个性化默认？',
      '外观、玻璃、启动页等恢复默认；收藏、识别关联、安装记录不动。',
    );
    if (ok == true) {
      _update((s) => s.resetPersonalization());
      hapticsEnabled = settings.haptics;
      if (context.mounted) showBanner(context, '个性化已恢复默认');
    }
  }
}

class _SeedDot extends StatelessWidget {
  const _SeedDot({
    required this.color,
    required this.name,
    required this.selected,
    required this.onPressed,
  });

  final Color color;
  final String name;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: name,
      onTap: () {
        tapHaptic();
        onPressed();
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          tapHaptic();
          onPressed();
        },
        child: Container(
          width: 44,
          height: 44,
          alignment: Alignment.center,
          child: Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: selected
                  ? Border.all(color: context.colorScheme.onSurface, width: 2)
                  : null,
            ),
            child: selected
                ? const Center(
                    child: GlyphIcon(
                      Glyphs.check,
                      size: 14,
                      color: Color(0xFFFFFFFF),
                    ),
                  )
                : null,
          ),
        ),
      ),
    );
  }
}

class AboutPage extends StatelessWidget {
  const AboutPage({super.key, required this.state, this.fromTab = false});

  final AppState state;

  /// 标签栏入口：无返回按钮、标题只出现一次（外层顶栏已有「关于」）；
  /// 设置入口（push）：有返回按钮。
  final bool fromTab;

  Future<void> _showLicense(
    BuildContext context,
    String title,
    String asset,
  ) async {
    String text;
    try {
      text = await rootBundle.loadString(asset);
    } catch (_) {
      text = '许可文本加载失败，请到项目仓库查看。';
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
              tooltip: '关闭',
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
    // 标签栏入口：外层顶栏已有「关于」，这里不再套一层顶栏，
    // 无返回按钮、标题不重复；设置入口 push 进来则带返回顶栏。
    if (fromTab) return _sections(context);
    return PrismScaffold(
      bar: prismBar(
        context,
        AppBar(leading: const GlassBackButton(), title: const Text('关于')),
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
    return SectionsView(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: context.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Column(
              children: [
                BrandMark(
                  size: 92,
                  foreground: context.colorScheme.onSurface,
                  detail: context.colorScheme.surfaceContainerHighest,
                ),
                const SizedBox(height: 12),
                Text(
                  'GitApps',
                  style: AppTextStyle.title1
                      .of(context)
                      .copyWith(color: context.colorScheme.onSurface),
                ),
                Text(
                  '发现、更新 GitHub 开源应用',
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: context.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
        generateSection(
          title: 'GitApps',
          footer: state.isLoggedIn
              ? '开发者预览版3.2.7 · UI 完全重新设计（Flutter + prism_ui）。'
                    '已登录 GitHub（${state.githubUser?.login ?? ''}），收藏即星标；'
                    'Token 只存本机，不转发任何服务器。'
              : '开发者预览版3.2.7 · UI 完全重新设计（Flutter + prism_ui）。'
                    '未登录时匿名只读、本地收藏；登录 GitHub 后收藏即星标，'
                    'Token 只存本机，不转发任何服务器。',
          items: [
            const DecorationListItem(
              leading: GlyphIcon(AppGlyphs.info),
              title: Text('版本'),
              subtitle: Text('开发者预览版3.2.7（versionCode 17）'),
            ),
            const DecorationListItem(
              leading: GlyphIcon(AppGlyphs.info),
              title: Text('开发者'),
              subtitle: Text('lhjyxy99 / 雪鉴憬潜'),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.external),
              title: const Text('GitApps 仓库'),
              subtitle: const Text(
                'lhjyxy/GitApps · github.com/lhjyxy/GitApps',
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () =>
                  openWeb(context, state, 'https://github.com/lhjyxy/GitApps'),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.update),
              title: const Text('检查 GitApps 更新'),
              subtitle: const Text('查 lhjyxy/GitApps 最新 Release，有新版自动下载安装'),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () async {
                showBanner(context, '正在检查 GitApps 更新…');
                try {
                  final message = await state.checkSelfUpdate();
                  if (context.mounted) showBanner(context, message);
                } on ApiException catch (e) {
                  if (context.mounted) {
                    showBanner(context, e.message, error: true);
                  }
                }
              },
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.external),
              title: const Text('GitHub'),
              subtitle: const Text('lhjyxy · github.com/lhjyxy'),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () =>
                  openWeb(context, state, 'https://github.com/lhjyxy'),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.info),
              title: const Text('哔哩哔哩'),
              subtitle: const Text('雪鉴憬潜'),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () => openWeb(
                context,
                state,
                'https://m.bilibili.com/space/3546932943260107',
              ),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.info),
              title: const Text('酷安'),
              subtitle: const Text('雪鉴憬潜'),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () =>
                  openWeb(context, state, 'https://www.coolapk.com/u/42280439'),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.info),
              title: const Text('开发者反馈群'),
              subtitle: const Text('QQ 群 1047855665 · bug 反馈交流'),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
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
          title: '开源出处',
          footer:
              '本软件以 GPL-3.0 发布。排版与图标搭配规则借鉴 Forui（MIT）'
              '深学结论，只借规则不抄代码。',
          items: [
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.file),
              title: const Text('prism_ui（界面库）'),
              subtitle: const Text('chen08209/prism_ui v0.2.0 · GPL-3.0'),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () => _showLicense(
                context,
                'GPL-3.0 许可',
                'assets/licenses/GPL-3.0.txt',
              ),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.file),
              title: const Text('komi-store（功能与后端）'),
              subtitle: const Text('komi-store/komi-store · Apache-2.0'),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () => _showLicense(
                context,
                'Apache-2.0 许可',
                'assets/licenses/Apache-2.0.txt',
              ),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.external),
              title: const Text('Forui（排版规则参考）'),
              subtitle: const Text('duobaseio/forui · MIT'),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () =>
                  openWeb(context, state, 'https://github.com/duobaseio/forui'),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.external),
              title: const Text('Flutter'),
              subtitle: const Text('flutter/flutter · BSD-3-Clause'),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () =>
                  openWeb(context, state, 'https://github.com/flutter/flutter'),
            ),
          ],
        ),
      ],
    );
  }
}
