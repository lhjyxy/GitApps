// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 启动配置页两种（lhj 2026-12-24 定版，晚间重新设计）：
/// 首次版（首次安装/重装/设置里重新打开）：欢迎导入 / 本版本亮点 /
/// 外观 / 发现搜索 / 下载安装更新 / 账号 / 星标 / 赞助名单，
/// 全套配置；
/// 更新版（更新软件后首次启动）：第 1 页拿现在的版本和之前的
/// 正式版对比（版本对照卡 + 分组汇总，只讲最终状态，中间的
/// 过渡版本不介绍、不提版本号），随后星标、赞助名单（第 3 页），
/// 不再整套重配。已有设置保留，可跳过；完成/跳过记录当前版本，
/// 同版本不再弹。
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/api.dart';
import '../engine/platform.dart';
import '../engine/settings.dart';
import '../engine/state.dart';
import '../engine/support_developer.dart';
import '../engine/translate.dart';
import '../engine/update_logic.dart';
import 'bar.dart';
import 'changelog.dart';
import 'common.dart';
import 'glyphs.dart';
import 'l10n.dart';
import 'link_open.dart';
import 'profile.dart';

/// 帮忙宣传文案（lhj 2026-12-25 定稿原文）：引导页最后一页
/// 二级菜单里可直接复制，首次版与更新版都有。
const promoCopyText = '''给大家推荐一个我自己在用的软件 GitApps，GitHub 开源软件商店。

GitHub 是全球最大的开源软件宝库，软件多、质量高、免费无广告，但普通人用起来太难：国内直连经常打不开、全是英文看不懂、下载入口藏在 Release 里一层层翻、装完还不知道哪个更新了。

GitApps 把这些都解决了：不用开 VPN、不用魔法，打开就能直连 GitHub；自带翻译，项目介绍、更新日志一键变中文；中文搜英文项目、一键下载安装、自动识别已装软件提醒更新，还有多种安装方式。界面是液态玻璃风格，颜值在线，深色浅色纯黑都能换。

免费开源、无广告、无内购，支持 Windows 10/11 与 Android 9 及以上。

下载方法：打开 GitHub，搜索 GitApps，找到作者 lhjyxy 的仓库，点进 Releases，下载最新版安装包，装上就能用。

欢迎下载体验，觉得不错点个关注、给仓库点个星标。帮忙宣传的朋友评论区留个名字，下个版本软件引导页的宣传贡献里会把大家展示出来，感谢支持！''';

/// 宣传二级菜单页：文案可长按选择，按钮一键复制全文。
class PromoCopyPage extends StatelessWidget {
  const PromoCopyPage({super.key});

  @override
  Widget build(BuildContext context) {
    return PrismScaffold(
      bar: prismBar(
        context,
        AppBar(
          leading: const GlassBackButton(),
          title: Text(tr('帮忙宣传', 'Help spread the word')),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 16, 24),
        children: [
          Text(
            tr(
              '下面这段可以直接复制，帮忙发到你常逛的平台，感谢支持！'
                  '如果宣传效果好，在「关于」页加群艾特我，'
                  '我会在新版本引导页的宣传贡献里增加你的名字。',
              'Copy the text below and share it wherever you like. '
                  'Thank you! If it spreads well, join the group from '
                  'the About page and mention me, and I will add your '
                  'name to the promotion credits in the next version.',
            ),
            style: AppTextStyle.body.of(context),
          ),
          const SizedBox(height: AppSpace.lg),
          GlassSurface(
            radius: AppCorner.lg,
            padding: const EdgeInsets.all(12),
            color: context.colorScheme.surfaceContainer,
            child: SelectableText(
              promoCopyText,
              style: AppTextStyle.body.of(context),
            ),
          ),
          const SizedBox(height: AppSpace.lg),
          FilledButton(
            onPressed: () async {
              await Clipboard.setData(const ClipboardData(text: promoCopyText));
              if (context.mounted) {
                showBanner(context, tr('宣传文案已复制', 'Promo text copied'));
              }
            },
            child: Text(tr('复制宣传文案', 'Copy promo text')),
          ),
        ],
      ),
    );
  }
}

class OnboardingPage extends StatefulWidget {
  const OnboardingPage({super.key, required this.state, required this.onDone});
  final AppState state;
  final VoidCallback onDone;
  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  final _controller = PageController();
  int _page = 0;

  /// 两种配置页的页序：更新版 [已更新, 星标, 赞助名单]，
  /// 赞助与名单在第 3 页（lhj 2026-12-24 定版，不与星标同页）；
  /// 首次版全套 8 页，星标与赞助名单为最后两页。
  /// 商店版/爱发电链接无效时赞助页整页不出现，不留空页。
  /// _page 是可见页下标，映射到逻辑页号。
  List<int> get _visiblePages => [
    if (widget.state.onboardingForUpdate) ...[
      1,
      6,
    ] else ...[
      0,
      1,
      2,
      3,
      4,
      5,
      6,
    ],
    if (supportEntryVisible) 7,
  ];

  /// 防连点竞态：完成/跳过只执行一次，导入导出与点星标
  /// 进行中不重复触发（点星标连点会把刚加的星标翻掉）。
  bool _finished = false;
  bool _configBusy = false;
  bool _starring = false;
  List<String> get _titles => [
    tr('欢迎使用 GitApps', 'Welcome to GitApps'),
    widget.state.onboardingForUpdate
        ? tr('已更新', "What's new")
        : tr('本版本亮点', 'Highlights'),
    tr('外观', 'Appearance'),
    tr('发现与搜索', 'Discover & Search'),
    tr('下载、安装与更新', 'Download, Install & Update'),
    tr('账号', 'Account'),
    tr('给 GitApps 点个星标', 'Star GitApps'),
    tr('支持开发者', 'Support the developer'),
  ];
  List<String> get _subs => [
    // 更新后重弹时先说明原因与设置保留，避免用户以为设置被重置。
    widget.state.onboardingForUpdate
        ? tr(
            '软件已更新到 v${AppState.selfVersion}，已有设置已保留；'
                '确认一遍启动配置，或直接跳过。',
            'Updated to Version ${AppState.selfVersion}. '
                'Your existing settings are kept; review the startup '
                'configuration or skip.',
          )
        : tr(
            '先导入已有配置，或直接在后面几页把常用设置一次配好。',
            'Import the existing configuration first, or directly configure the commonly used settings in the following pages.',
          ),
    // 「已更新」页：更新版拿现在的版本和之前的正式版对比，
    // 只讲最终状态，中间过渡版本不介绍；首次版讲本版本亮点。
    widget.state.onboardingForUpdate
        ? tr(
            '和之前的正式版相比，现在多了这些：',
            'Compared with the previous stable release, '
                'here is what is new:',
          )
        : tr('先看看这个版本都有哪些好用的：', 'A quick look at what this version can do:'),
    tr(
      '主题、种子色、玻璃与图标框，改完立即生效。',
      'The theme, seed color, glass and icon frame will take effect immediately after being changed.',
    ),
    tr(
      '启动页、默认分类、翻译搜索与预加载。',
      'Startup page, default categories, translation search and preloading.',
    ),
    tr(
      '下载线程、安装方式、自动更新与浏览器。',
      'Download threads, installation methods, automatic updates and browsers.',
    ),
    tr(
      '不登录也能用全部基础功能；登录后收藏即星标同步。',
      'All basic functions can be used without logging in; after logging in, favorites will be synchronized with stars.',
    ),
    tr(
      '如果 GitApps 对你有帮助，欢迎点个星标，完全自愿。',
      'If GitApps helps you, a star is welcome and entirely optional.',
    ),
    tr(
      '自愿赞助支持开发者，赞助不解锁任何功能，完全自愿；'
          '下方是赞助名单。',
      'Voluntarily support the developer; support unlocks nothing '
          'and is entirely optional. Sponsors are listed below.',
    ),
  ];

  AppSettings get s => widget.state.settings;

  @override
  void initState() {
    super.initState();
    // 识别库后台加载完成后刷新副标题收录数。
    widget.state.addListener(_onStateChanged);
  }

  void _onStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    _controller.dispose();
    super.dispose();
  }

  void _update(void Function(AppSettings) change) {
    final beforeBackground = s.backgroundAutoUpdate;
    widget.state.updateSettings(change);
    iconFrameMode = s.iconFrameMode;
    iconFrameColor = s.iconFrameColor;
    hapticsEnabled = s.haptics;
    if (s.backgroundAutoUpdate != beforeBackground) {
      final target = s.backgroundAutoUpdate;
      PlatformBridge.instance
          .setBackgroundAutoUpdate(
            target && s.autoCheckUpdates,
            immediateCheck: target && s.autoCheckUpdates,
          )
          .then((ok) {
            if (!ok && mounted && s.backgroundAutoUpdate == target) {
              // 原生登记失败回滚开关并明示，不假装后台任务已开。
              widget.state.updateSettings(
                (x) => x.backgroundAutoUpdate = beforeBackground,
              );
              setState(() {});
              showBanner(
                context,
                tr(
                  '后台自动更新登记失败，开关已恢复',
                  'Background auto-update registration failed; switch restored',
                ),
                error: true,
              );
            }
          });
    }
    if (mounted) setState(() {});
  }

  void _finish() {
    if (_finished) return;
    _finished = true;
    // 迁移重开明示已在本页展示（更新引导第一页）：完成/跳过
    // 时才落已看标记并持久化，一次性不重复打扰；中途杀进程
    // 未走到这里则下次更新引导仍明示（P1-4）。
    if (shouldShowAccelReopenNotice(
      s,
      onboardingForUpdate: widget.state.onboardingForUpdate,
    )) {
      _update((x) => x.accelReopenNoticeShown = true);
    }
    // 完成与跳过共用：记录当前版本为 lastSeen，同版本不再重弹，
    // 下次更新后再弹；已有设置不动。
    widget.state.completeOnboarding();
    widget.onDone();
  }

  /// beta9 扩池迁移重开线路的一次性明示（找茬 P1-4）：真实
  /// 界面条目，不靠无调用方的 changelog 死代码。明说曾被
  /// 迁移重开、无法自动还原、请到加速线路页复查手动关闭；
  /// 只对更新引导且未看过的用户出现一次（见 settings.dart
  /// shouldShowAccelReopenNotice）。
  Widget _accelReopenNotice() => DecorationListItem(
    leading: const GlyphIcon(AppGlyphs.info),
    title: Text(
      tr(
        '请复查加速线路：此前迁移曾重开你手动关闭的线路',
        'Please re-check acceleration routes: an earlier migration re-enabled routes you had turned off',
      ),
    ),
    subtitle: Text(
      tr(
        '此前一个版本的加速扩池迁移清掉了关闭名单，你手动关闭的加速线路与下载/搜索镜像可能已被重新开启，软件无法知道你原来关的是哪几条、不能自动还原。请到「设置 → 下载与更新 → 加速线路与优先级」逐条复查，不信任的线路请手动重新关闭（下载/搜索镜像在同页「镜像优先级」复查）。今后更新不会再重开你手动关闭的线路。此提示只出现一次。',
        'An earlier acceleration-pool migration cleared the disabled list, so acceleration routes and download/search mirrors you had turned off yourself may have been re-enabled; the app cannot know which ones or restore them automatically. Please re-check each route in Settings → Downloads & updates → Acceleration routes & priority and turn off any you do not trust again (download/search mirrors under Mirror priority on the same page). Future updates will not re-enable routes you turn off. This notice appears only once.',
      ),
    ),
  );

  Future<void> _export() async {
    if (_configBusy) return;
    setState(() => _configBusy = true);
    try {
      final ok = await PlatformBridge.instance.exportBackupFile(
        'gitapps-backup.json',
        widget.state.exportBackup(),
      );
      if (mounted) {
        showBanner(
          context,
          ok
              ? tr('全备份已导出', 'Full backup exported')
              // 平台只回 bool，分不清取消与失败，不假报已取消。
              : tr('未导出（已取消或导出失败）', 'Not exported (canceled or failed)'),
          error: !ok,
        );
      }
    } finally {
      if (mounted) setState(() => _configBusy = false);
    }
  }

  Future<void> _import() async {
    if (_configBusy) return;
    setState(() => _configBusy = true);
    try {
      final text = await PlatformBridge.instance.importBackupFile();
      if (text == null || !mounted) return;
      widget.state.importBackup(text);
      L10n.setting = s.language;
      hapticsEnabled = s.haptics;
      iconFrameMode = s.iconFrameMode;
      iconFrameColor = s.iconFrameColor;
      PlatformBridge.instance.setBackgroundAutoUpdate(
        s.backgroundAutoUpdate && s.autoCheckUpdates,
      );
      if (mounted) {
        setState(() {});
        showBanner(
          context,
          [
            tr(
              '配置导入完成，可继续检查后面几页',
              'The configuration import is complete, you can continue to check the following pages.',
            ),
            // 静默安装降级明示（审计），同设置页口径。
            if (widget.state.backupImportNotice != null)
              widget.state.backupImportNotice!,
          ].join('；'),
        );
      }
    } catch (e) {
      if (mounted) {
        showBanner(
          context,
          tr(
            '导入失败，现有数据未改动：${e is FormatException ? e.message : e}',
            'Import failed, existing data has not been changed: ${e is FormatException ? e.message : e}',
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _configBusy = false);
    }
  }

  /// 设置里存了未知值时的真标签：不拿第一个选项（默认）冒充当前值。
  String get _unknownValue => tr('未知值，点选重置', 'Unknown value; tap to reset');

  /// 自动识别开关：首次打开先披露外发字段/用途（审计
  /// P1，与设置/应用库同一弹窗），取消保持关闭不记同意。
  Future<void> _setAppRecognition(bool v) async {
    var consent = s.autoRecognizeConsent;
    if (v && !consent) {
      consent = await ensureAutoRecognizeConsent(
        context,
        alreadyConsented: false,
      );
    }
    if (!mounted) return;
    await widget.state.setAppRecognition(v, consentGranted: consent);
    if (mounted) setState(() {});
  }

  Widget _switch(String title, String sub, bool value, ValueChanged<bool> f) {
    return DecorationListItem(
      title: Text(title, maxLines: 3, softWrap: true),
      subtitle: Text(sub),
      trailing: AbsorbPointer(
        child: Switch(value: value, onChanged: f),
      ),
      onPressed: () => f(!value),
    );
  }

  /// GitHub 加速开关（用户定版默认安全档）：开=安全档只加速
  /// 公开搜索/下载，登录不加速全直连；全部加速（全局模式，
  /// 含登录界面加速）须到设置里经弹窗警告确认后才开，
  /// 引导页绝不替用户确认。关=不走加速。
  Widget _accelSwitch(AppSettings s) => _switch(
    tr('GitHub 加速（默认安全档）', 'GitHub acceleration (Safe by default)'),
    tr(
      '默认安全档：只加速公开搜索与下载，登录不加速、申请码与令牌全直连 GitHub，不占 VPN。'
          '连不上登录时可到设置切「全部加速」，会先弹窗警告，确认后登录界面也走加速线路。'
          '授权页（输密码与二次验证码）永远直连 GitHub 官方地址。'
          '今后你手动关闭的线路不会被更新自动重开',
      'Safe by default: only public search and downloads are accelerated; '
          'sign-in is not accelerated and the code/token go fully direct, no VPN. '
          'If sign-in cannot connect, switch to Full acceleration in Settings — '
          'a warning dialog confirms first, then the sign-in flow also uses routes. '
          'The authorization page always opens official GitHub directly.',
    ),
    s.accelEnabled,
    (v) => _update((x) {
      x.accelEnabled = v;
      x.accelDefaultApplied = true;
    }),
  );

  Widget _choice(
    String title,
    String current,
    List<String> labels,
    int index,
    ValueChanged<int> f, {
    List<Widget?>? leadings,
  }) {
    return DecorationListItem(
      title: Text(title, maxLines: 3, softWrap: true),
      subtitle: Text(current),
      trailing: const GlyphIcon(Glyphs.chevronForward),
      onPressed: () async {
        final i = await showChoiceSheet(
          context,
          title: title,
          labels: labels,
          leadings: leadings,
          current: index,
        );
        if (i != null) f(i);
      },
    );
  }

  /// 预加载六档选择（均衡默认一句话说明，弱网可用）。
  Widget _preloadChoice(AppSettings s) => _choice(
    tr('预加载', 'Preloading'),
    [
      tr('关闭', 'Off'),
      tr('省流', 'Data saver'),
      tr('均衡（默认，弱网可用）', 'Balanced (default, weak-network ready)'),
      tr('极速（费流量）', 'Turbo (uses more data)'),
      tr('超速（更费流量）', 'Ultra (uses much more data)'),
      tr('全速（最费流量）', 'Max (uses the most data)'),
    ][s.preloadTier.clamp(0, 5)],
    [
      tr('关闭', 'Off'),
      tr('省流', 'Data saver'),
      tr('均衡（默认，弱网可用）', 'Balanced (default, weak-network ready)'),
      tr('极速（费流量）', 'Turbo (uses more data)'),
      tr('超速（更费流量）', 'Ultra (uses much more data)'),
      tr('全速（最费流量）', 'Max (uses the most data)'),
    ],
    s.preloadTier.clamp(0, 5),
    (v) => _update((x) => x.preloadTier = v),
  );

  static Widget _colorDot(int color) => Container(
    width: 22,
    height: 22,
    decoration: BoxDecoration(color: Color(color), shape: BoxShape.circle),
  );

  /// 分组小标题（汇总分组用）：左对齐、次要色，不占卡片背景。
  Widget _sectionLabel(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
    child: Text(
      text,
      style: AppTextStyle.subheadline.of(context, emphasized: true),
    ),
  );

  /// 版本对照卡：之前的正式版 → 现在的版本，一眼看清对比基准。
  Widget _versionCompareCard() {
    Widget versionCol(String label, String version, bool current) => Expanded(
      child: Column(
        children: [
          Text(label, style: AppTextStyle.footnote.of(context)),
          const SizedBox(height: AppSpace.xs),
          Text(
            'v$version',
            style: current
                ? AppTextStyle.headline.of(context, emphasized: true)
                : AppTextStyle.headline.of(context),
          ),
        ],
      ),
    );
    return GlassSurface(
      radius: AppCorner.lg,
      color: context.colorScheme.surfaceContainer,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      child: Row(
        children: [
          versionCol(tr('之前的正式版', 'Previous stable'), lastFormalVersion, false),
          const GlyphIcon(Glyphs.chevronForward, size: AppIconSize.md),
          versionCol(
            tr('现在的版本', 'Current version'),
            AppState.selfVersion,
            true,
          ),
        ],
      ),
    );
  }

  /// 每页页眉图标：欢迎/星标/赞助用品牌标，其余页用玻璃圆底
  /// 线性图标，一页一个主题，不再每页重复同一张品牌图。
  Widget _pageHeader(int i) {
    if (i == 0) return const BrandMark(size: 96);
    if (i == 6 || i == 7) return const BrandMark(size: 72);
    final glyph = switch (i) {
      1 => AppGlyphs.update,
      2 => AppGlyphs.settings,
      3 => AppGlyphs.compass,
      4 => AppGlyphs.download,
      _ => AppGlyphs.person,
    };
    return GlassSurface(
      layer: GlassLayer.decorative,
      width: 64,
      height: 64,
      radius: AppCorner.full,
      color: context.colorScheme.surfaceContainer,
      alignment: Alignment.center,
      child: GlyphIcon(glyph, size: AppIconSize.hero),
    );
  }

  List<Widget> _pageItems(int i) {
    switch (i) {
      case 0:
        return [
          _choice(
            tr('语言', 'Language'),
            L10n.pickerLabelOf(s.language),
            L10n.pickerLabels,
            L10n.pickerIndexOf(s.language),
            (v) => _update((x) {
              x.language = uiLanguageSettingValues[v];
              L10n.setting = x.language;
              // 界面语言变了、翻译目标跟随 auto 时，引擎链随语种特调。
              if (x.translateTarget == 'auto' &&
                  isDefaultTranslateOrder(x.translateEngineOrder)) {
                final locale = L10n.systemLocale;
                x.translateEngineOrder = recommendedTranslateEngineOrder(
                  resolveTranslateTarget(
                    x.translateTarget,
                    x.language,
                    locale.languageCode,
                    locale.countryCode ?? '',
                  ),
                );
              }
            }),
          ),
          _choice(
            tr('翻译目标语言', 'Translate to'),
            translateTargetOptions[s.translateTarget] ?? s.translateTarget,
            [
              for (final k in translateTargetOptions.keys)
                translateTargetOptions[k]!,
            ],
            translateTargetOptions.keys.toList().indexOf(s.translateTarget),
            (v) => _update((x) {
              x.translateTarget = translateTargetOptions.keys.elementAt(v);
              if (isDefaultTranslateOrder(x.translateEngineOrder)) {
                x.translateEngineOrder = recommendedTranslateEngineOrder(
                  resolveTranslateTarget(
                    x.translateTarget,
                    x.language,
                    L10n.systemLocale.languageCode,
                    L10n.systemLocale.countryCode ?? '',
                  ),
                );
              }
            }),
          ),
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.download),
            title: Text(tr('导入全备份', 'Import full backup')),
            subtitle: Text(
              tr(
                '从配置文件恢复设置、收藏与关联（不含密码令牌）',
                'Restore settings, favorites and associations from profile (without password token)',
              ),
            ),
            onPressed: _configBusy ? null : _import,
          ),
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.share),
            title: Text(tr('导出全备份', 'Export full backup')),
            subtitle: Text(
              tr(
                '把设置/收藏/关联导出为全备份文件，不含密码令牌',
                'Export settings, favorites and links as a full backup file, no password or token',
              ),
            ),
            onPressed: _configBusy ? null : _export,
          ),
        ];
      case 1:
        // 已更新：先版本对照与对比上个正式版的增量公告，
        // 相关设置开关放公告之后，不占首屏冒充新功能。
        return [
          if (widget.state.onboardingForUpdate) ...[
            if (shouldShowAccelReopenNotice(
              s,
              onboardingForUpdate: widget.state.onboardingForUpdate,
            ))
              _accelReopenNotice(),
            _versionCompareCard(),
          ],
          for (final group
              in widget.state.onboardingForUpdate
                  ? formalComparisonSummary
                  : firstInstallHighlights) ...[
            _sectionLabel(tr(group.$1.$1, group.$1.$2)),
            for (final item in group.$2)
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.star),
                title: Text(tr(item.$1, item.$2)),
              ),
          ],
          if (widget.state.onboardingForUpdate) ...[
            _sectionLabel(tr('相关设置（已有设置保留）', 'Related settings (kept)')),
            _accelSwitch(s),
            _switch(
              tr('自动翻译', 'Auto-translate'),
              tr(
                '列表/详情/网页自动译成设置语言',
                'Auto-translate lists, details and web pages',
              ),
              s.autoTranslate,
              (v) => _update((x) => x.autoTranslate = v),
            ),
            _switch(
              tr('顶栏翻译按钮', 'Top bar translation button'),
              tr(
                '默认关闭；开启后标签页卡片简介才翻译，关闭恢复原文',
                'Off by default; when on, tab page card descriptions are translated',
              ),
              s.tabBarTranslate,
              (v) => _update((x) {
                x.tabBarTranslate = v;
                if (v) {
                  x.autoTranslate = true;
                  x.autoTranslateCards = true;
                }
              }),
            ),
            _switch(
              tr('关闭所有更新提示', 'Hide all update hints'),
              tr(
                '只在应用库里显示可更新，顶栏/角标/关于页不提示',
                'Updates show only in the Library, no top bar/badge/About hints',
              ),
              s.hideUpdateHints,
              (v) => _update((x) => x.hideUpdateHints = v),
            ),
            _preloadChoice(s),
            _switch(
              tr('下载镜像', 'Download mirror'),
              tr(
                '默认打开：下载停滞自动换镜像线路继续下，可关闭',
                'On by default: stalled downloads switch to a mirror line and continue; can be turned off',
              ),
              s.mirrorEnabled,
              (v) => _update((x) => x.mirrorEnabled = v),
            ),
            _switch(
              tr('镜像自动切换', 'Mirror auto-switch'),
              tr(
                '下载停滞（无新数据/速度过低）或线路失败自动换新线路',
                'Switch to a new line when a download stalls (no new data or too slow) or a line fails',
              ),
              s.mirrorAutoSwitch,
              (v) => _update((x) => x.mirrorAutoSwitch = v),
            ),
            _choice(
              tr('主题', 'Theme'),
              const [
                    'system',
                    'light',
                    'dark',
                    'pureBlack',
                  ].contains(s.themeMode)
                  ? [
                      tr('跟随系统', 'System'),
                      tr('浅色', 'Light'),
                      tr('深色', 'Dark'),
                      tr('纯黑', 'Pure black'),
                    ][const [
                      'system',
                      'light',
                      'dark',
                      'pureBlack',
                    ].indexOf(s.themeMode)]
                  : _unknownValue,
              [
                tr('跟随系统', 'System'),
                tr('浅色', 'Light'),
                tr('深色', 'Dark'),
                tr('纯黑', 'Pure black'),
              ],
              const [
                'system',
                'light',
                'dark',
                'pureBlack',
              ].indexOf(s.themeMode),
              (v) => _update(
                (x) => x.themeMode = const [
                  'system',
                  'light',
                  'dark',
                  'pureBlack',
                ][v],
              ),
            ),
          ],
        ];
      case 2:
        const themes = ['system', 'light', 'dark', 'pureBlack'];
        const styles = ['vivid', 'tinted', 'soft', 'monochrome'];
        return [
          _choice(
            tr('主题', 'Theme'),
            themes.contains(s.themeMode)
                ? [
                    tr('跟随系统', 'System'),
                    tr('浅色', 'Light'),
                    tr('深色', 'Dark'),
                    tr('纯黑', 'Pure black'),
                  ][themes.indexOf(s.themeMode)]
                : _unknownValue,
            [
              tr('跟随系统', 'System'),
              tr('浅色', 'Light'),
              tr('深色', 'Dark'),
              tr('纯黑', 'Pure black'),
            ],
            themes.indexOf(s.themeMode),
            (v) => _update((x) => x.themeMode = themes[v]),
          ),
          _choice(
            tr('种子色', 'Seed color'),
            seedColorPresets
                    .where((p) => p.color == s.seedColor)
                    .map((p) => p.name)
                    .firstOrNull ??
                tr('自定义颜色', 'Custom color'),
            [for (final p in seedColorPresets) p.name],
            seedColorPresets.indexWhere((p) => p.color == s.seedColor),
            (v) => _update((x) => x.seedColor = seedColorPresets[v].color),
            leadings: [for (final p in seedColorPresets) _colorDot(p.color)],
          ),
          _choice(
            tr('配色算法', 'Color matching algorithm'),
            styles.contains(s.colorStyle)
                ? [
                    tr('鲜明', 'Distinct'),
                    tr('染色', 'Tinted'),
                    tr('柔和', 'Soft'),
                    tr('单色', 'Monochrome'),
                  ][styles.indexOf(s.colorStyle)]
                : _unknownValue,
            [
              tr('鲜明', 'Distinct'),
              tr('染色', 'Tinted'),
              tr('柔和', 'Soft'),
              tr('单色', 'Monochrome'),
            ],
            styles.indexOf(s.colorStyle),
            (v) => _update((x) => x.colorStyle = styles[v]),
          ),
          _choice(
            tr('液态玻璃', 'Liquid glass'),
            s.glass >= 0 && s.glass <= 3
                ? [
                    tr('关闭', 'Off'),
                    tr('轻盈（默认）', 'Light (default)'),
                    tr('浓郁', 'Rich'),
                    tr('全局（实验）', 'Global (experimental)'),
                  ][s.glass]
                : _unknownValue,
            [
              tr('关闭', 'Off'),
              tr('轻盈（默认）', 'Light (default)'),
              tr('浓郁', 'Rich'),
              tr('全局（实验）', 'Global (experimental)'),
            ],
            s.glass >= 0 && s.glass <= 3 ? s.glass : -1,
            (v) => _update((x) => x.glass = v),
          ),
          _choice(
            tr('图标框', 'Icon box'),
            s.iconFrameMode >= 0 && s.iconFrameMode <= 2
                ? [
                    tr('关闭', 'Close'),
                    tr('默认', 'Default'),
                    tr('极其明显', 'Very prominent'),
                  ][s.iconFrameMode]
                : _unknownValue,
            [
              tr('关闭', 'Close'),
              tr('默认', 'Default'),
              tr('极其明显', 'Very prominent'),
            ],
            s.iconFrameMode >= 0 && s.iconFrameMode <= 2 ? s.iconFrameMode : -1,
            (v) => _update((x) => x.iconFrameMode = v),
          ),
          _choice(
            tr('图标框颜色', 'Icon box color'),
            s.iconFrameColor == 0
                ? tr('跟随主题', 'Follow theme')
                : seedColorPresets
                          .where((p) => p.color == s.iconFrameColor)
                          .map((p) => p.name)
                          .firstOrNull ??
                      tr('自定义颜色', 'Custom color'),
            [
              tr('跟随主题', 'Follow theme'),
              for (final p in seedColorPresets) p.name,
            ],
            s.iconFrameColor == 0
                ? 0
                : () {
                    final idx = seedColorPresets.indexWhere(
                      (p) => p.color == s.iconFrameColor,
                    );
                    return idx < 0 ? -1 : idx + 1;
                  }(),
            (v) => _update(
              (x) =>
                  x.iconFrameColor = v == 0 ? 0 : seedColorPresets[v - 1].color,
            ),
            leadings: [
              _colorDot(s.seedColor),
              for (final p in seedColorPresets) _colorDot(p.color),
            ],
          ),
          _switch(
            tr('减动画', 'Subtract animation'),
            tr('减少界面动画', 'Reduce interface animation'),
            s.reduceMotion,
            (v) => _update((x) => x.reduceMotion = v),
          ),
          _switch(
            tr('触感反馈', 'Tactile feedback'),
            tr('点按振动反馈', 'Click vibration feedback'),
            s.haptics,
            (v) => _update((x) => x.haptics = v),
          ),
        ];
      case 3:
        return [
          _choice(
            tr('启动默认页', 'Start default page'),
            s.defaultTab >= 0 && s.defaultTab <= 4
                ? [
                    tr('发现', 'Discover'),
                    tr('搜索', 'Search'),
                    tr('应用库', 'Library'),
                    widget.state.favoritesTabLabel,
                    tr('设置', 'Settings'),
                  ][s.defaultTab]
                : _unknownValue,
            [
              tr('发现', 'Discover'),
              tr('搜索', 'Search'),
              tr('应用库', 'Library'),
              widget.state.favoritesTabLabel,
              tr('设置', 'Settings'),
            ],
            s.defaultTab >= 0 && s.defaultTab <= 4 ? s.defaultTab : -1,
            (v) => _update((x) => x.defaultTab = v),
          ),
          _choice(
            tr('发现默认分类', 'Discover default categories'),
            [
              tr('推荐', 'Recommended'),
              tr('趋势', 'Trend'),
              tr('最新', 'Latest'),
              tr('最受欢迎', 'Most popular'),
              tr('开发者旗下产品', 'Developer\'s apps'),
            ][s.defaultCategory.clamp(0, 4)],
            [
              tr('推荐', 'Recommended'),
              tr('趋势', 'Trend'),
              tr('最新', 'Latest'),
              tr('最受欢迎', 'Most popular'),
              tr('开发者旗下产品', 'Developer\'s apps'),
            ],
            s.defaultCategory.clamp(0, 4),
            (v) => _update((x) => x.defaultCategory = v),
          ),
          _switch(
            tr('搜索显示在侧边栏', 'Search appears in the sidebar'),
            tr(
              '关掉后从设置进入搜索',
              'After turning it off, enter the search from settings',
            ),
            s.showSearchTab,
            (v) {
              _update((x) {
                x.showSearchTab = v;
                if (!v) x.separateSearchButton = false;
              });
            },
          ),
          _switch(
            tr('独立搜索按钮', 'Standalone search button'),
            tr('侧边栏旁单独圆形按钮', 'Separate round button next to sidebar'),
            s.separateSearchButton,
            (v) {
              _update((x) {
                x.separateSearchButton = v;
                if (v) x.showSearchTab = true;
              });
            },
          ),
          _choice(
            tr('独立搜索按钮位置', 'Standalone search button position'),
            s.separateSearchSide == 'left'
                ? tr('左侧', 'Left')
                : tr('右侧', 'Right'),
            [tr('左侧', 'Left'), tr('右侧', 'Right')],
            s.separateSearchSide == 'left' ? 0 : 1,
            (v) => _update(
              (x) => x.separateSearchSide = v == 0 ? 'left' : 'right',
            ),
          ),
          _switch(
            tr('翻译搜索', 'Translation search'),
            tr('母语词扩展英文搜仓库', 'Native word expansion English search repository'),
            s.translationSearch,
            (v) => _update((x) {
              x.translationSearch = v;
              if (v) x.autoTranslate = true; // 分项依赖总开关，联动开
            }),
          ),
          _preloadChoice(s),
          _switch(
            tr('应用识别', 'App recognition'),
            appRecognitionSubtitle(
              consented: s.autoRecognizeConsent,
              openCount: widget.state.recognitionOpenCount,
              closedCount: widget.state.recognitionClosedCount,
            ),
            s.appRecognition,
            _setAppRecognition,
          ),
          _switch(
            tr('不检测系统软件', 'Skip system apps'),
            tr(
              '默认开启：系统预装应用不进入应用库识别，设置中可关闭',
              'On by default: preinstalled system apps stay out of library recognition; can be turned off in Settings',
            ),
            s.skipSystemApps,
            (v) => _update((x) => x.skipSystemApps = v),
          ),
          _switch(
            tr(
              '版本与下载名称相同自动关联',
              'Auto-link when version and download name match',
            ),
            tr(
              '默认开启：版本与下载名称都相同时自动关联',
              'On by default: matching version and download name links automatically',
            ),
            s.versionNameAutoAssociate,
            (v) => _update((x) => x.versionNameAutoAssociate = v),
          ),
        ];
      case 4:
        const methods = [
          'auto',
          'system',
          'root',
          'shizuku',
          'dhizuku',
          'thirdParty',
        ];
        return [
          _accelSwitch(s),
          _switch(
            tr('下载镜像', 'Download mirror'),
            tr(
              '默认打开：下载停滞自动换镜像线路继续下，可关闭',
              'On by default: stalled downloads switch to a mirror line and continue; can be turned off',
            ),
            s.mirrorEnabled,
            (v) => _update((x) => x.mirrorEnabled = v),
          ),
          // 精确调节（lhj 2026-12-25）：步进 ±1 + 点数值输入，
          // 不再档位单选/滑动，任意 1–128 都能调出。
          DecorationListItem(
            title: Text(tr('下载线程', 'Download thread'), maxLines: 3),
            subtitle: Text(
              tr(
                '${s.downloadThreads} 线程（默认 16，上限 128）',
                '${s.downloadThreads} threads (default 16, max 128)',
              ),
            ),
            trailing: NumberStepperTrailing(
              value: s.downloadThreads.toDouble(),
              valueLabel: '${s.downloadThreads}',
              min: 1,
              max: 128,
              onChanged: (v) => _update((x) => x.downloadThreads = v.round()),
              onTapValue: () async {
                final v = await showAppNumberDialog(
                  context,
                  title: tr('下载线程数', 'Download threads'),
                  value: s.downloadThreads.toDouble(),
                  min: 1,
                  max: 128,
                  integer: true,
                  suffixText: tr('线程', 'Thread'),
                );
                if (v != null) {
                  _update((x) => x.downloadThreads = v.round());
                }
              },
            ),
            onPressed: () async {
              final v = await showAppNumberDialog(
                context,
                title: tr('下载线程数', 'Download threads'),
                value: s.downloadThreads.toDouble(),
                min: 1,
                max: 128,
                integer: true,
                suffixText: tr('线程', 'Thread'),
              );
              if (v != null) _update((x) => x.downloadThreads = v.round());
            },
          ),
          _choice(
            tr('安装方式', 'Installation method'),
            s.installMethod == 'thirdParty' &&
                    s.thirdPartyInstallerLabel.isNotEmpty
                ? '${installMethodLabels[s.installMethod]}：${s.thirdPartyInstallerLabel}'
                : installMethodLabels[s.installMethod] ?? _unknownValue,
            [for (final m in methods) installMethodLabels[m]!],
            methods.indexOf(s.installMethod),
            (v) async {
              if (methods[v] != 'thirdParty') {
                _update((x) => x.installMethod = methods[v]);
                return;
              }
              // 选第三方必须就地选安装器，未选不把方式改成第三方
              // （旧逻辑选完每次安装都报还没选择安装器）。
              final apps = await PlatformBridge.instance.installerApps();
              if (!mounted) return;
              if (apps == null || apps.isEmpty) {
                showBanner(
                  context,
                  apps == null
                      ? tr(
                          '读取第三方安装器列表失败，请重试',
                          'Failed to read third-party installers, please retry',
                        )
                      : tr(
                          '没找到可用的第三方安装器应用',
                          'No available third-party installer application found',
                        ),
                  error: true,
                );
                return;
              }
              final chosen = await showChoiceSheet(
                context,
                title: tr('选择第三方安装器', 'Choose a third-party installer'),
                labels: [for (final a in apps) a.label],
                subtitles: [for (final a in apps) a.packageName],
                leadings: [
                  for (final a in apps)
                    AppIcon(packageName: a.packageName, size: 40),
                ],
                current: apps.indexWhere(
                  (a) => a.packageName == s.thirdPartyInstallerPackage,
                ),
              );
              if (chosen == null) return;
              _update((x) {
                x.installMethod = 'thirdParty';
                x.thirdPartyInstallerPackage = apps[chosen].packageName;
                x.thirdPartyInstallerLabel = apps[chosen].label;
                x.thirdPartyInstallerActivity = apps[chosen].activityName;
              });
            },
          ),
          _choice(
            tr('目标架构', 'Target architecture'),
            s.targetArch.label,
            [for (final a in TargetArch.values) a.label],
            TargetArch.values.indexOf(s.targetArch),
            (v) => _update((x) => x.targetArch = TargetArch.values[v]),
          ),
          _switch(
            tr('下载完成自动安装', 'Automatic installation after download is complete'),
            tr(
              '下载完直接拉起安装',
              'After downloading, directly launch the installation',
            ),
            s.autoInstall,
            (v) => _update((x) => x.autoInstall = v),
          ),
          _switch(
            tr('自动检查更新', 'Auto-check for updates'),
            tr(
              '含 GitApps 自身新版红点提示',
              'Contains GitApps’ own new version of red dot prompts',
            ),
            s.autoCheckUpdates,
            (v) => _update((x) => x.autoCheckUpdates = v),
          ),
          _switch(
            tr(
              '后台自动下载安装更新',
              'Automatically download and install updates in the background',
            ),
            tr(
              '默认关；Windows 安装走系统安装器，系统可能弹 UAC 确认',
              'Off by default; Windows installs use the system installer with a possible UAC prompt',
            ),
            s.backgroundAutoUpdate,
            (v) => _update((x) => x.backgroundAutoUpdate = v),
          ),
          _switch(
            tr('镜像自动切换', 'Mirror automatic switching'),
            tr(
              '下载停滞（无新数据/速度过低）或失败自动换新线路继续下',
              'Switch to a new line and continue when a download stalls (no new data or too slow) or fails',
            ),
            s.mirrorAutoSwitch,
            (v) => _update((x) => x.mirrorAutoSwitch = v),
          ),
          _switch(
            tr('内置浏览器', 'Built-in browser'),
            tr(
              '关掉后链接跳系统浏览器',
              'Turn off the link and jump to the system browser',
            ),
            s.useBuiltInBrowser,
            (v) => _update((x) => x.useBuiltInBrowser = v),
          ),
          _switch(
            tr('浏览器网页翻译', 'Browser web translation'),
            tr(
              '默认开，译为目标语言，也可在浏览器菜单开关',
              'It is enabled by default and can be translated into the target language. It can also be turned on and off in the browser menu.',
            ),
            s.browserTranslate,
            (v) => _update((x) {
              x.browserTranslate = v;
              if (v) x.autoTranslate = true;
            }),
          ),
        ];
      case 5:
        // 只有缓存资料、没有 Token 不算已登录。
        final user = widget.state.isLoggedIn ? widget.state.githubUser : null;
        return [
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.person),
            title: Text(
              user == null
                  ? tr('登录 GitHub', 'Sign in to GitHub')
                  : tr('已登录 @${user.login}', 'Login @${user.login}'),
            ),
            subtitle: Text(
              user == null
                  ? tr(
                      '收藏即星标并同步；令牌只存本机绝不转发',
                      'Favorites are stars and synchronized; tokens are only saved locally and never forwarded.',
                    )
                  : widget.state.authError != null
                  ? tr(
                      '星标同步失败，可在「我的」页下拉重试',
                      'Star sync failed; pull to retry on the My page',
                    )
                  : tr(
                      '资料在「我的」页查看，下拉可同步星标',
                      'View your profile on the My page; pull to sync stars',
                    ),
            ),
            trailing: user == null
                ? const GlyphIcon(Glyphs.chevronForward)
                : null,
            onPressed: user == null
                ? () async {
                    await showGithubLogin(context, widget.state);
                    if (mounted) setState(() {});
                  }
                : null,
          ),
          _switch(
            tr('应用库显示在侧边栏', 'The library is displayed in the sidebar'),
            tr('关掉后从设置进入', 'After turning it off, go to settings.'),
            s.showLibraryTab,
            (v) => _update((x) => x.showLibraryTab = v),
          ),
          _switch(
            tr(
              '${widget.state.favoritesTabLabel}显示在标签栏',
              '${widget.state.favoritesTabLabel} in the tab bar',
            ),
            tr(
              '登录后同一位置换成「我的」，收藏页从设置主页进入；关掉后从设置进入',
              'Becomes "Me" in the same slot when signed in; Favorites opens from the Settings home. When off, open it from Settings.',
            ),
            s.showFavoritesTab,
            (v) => _update((x) => x.showFavoritesTab = v),
          ),
          _switch(
            tr('关于显示在侧边栏', 'About displaying in sidebar'),
            tr(
              '关掉后新版红点落到设置',
              'After turning it off, the red dot of the new version falls into the settings',
            ),
            s.showAboutTab,
            (v) => _update((x) => x.showAboutTab = v),
          ),
        ];

      case 6:
        final loggedIn = widget.state.isLoggedIn;
        // 本地收藏不是 GitHub 星标：未登录时收藏了也只能说已收藏，
        // 不能显示「已星标」并禁用入口（假星标）。
        final localFavorite = widget.state.isFavorite('lhjyxy/GitApps');
        final starred = widget.state.isStarred('lhjyxy/GitApps');
        return [
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.star),
            title: Text(
              starred
                  ? tr('已星标 lhjyxy/GitApps', 'Starred lhjyxy/GitApps')
                  : tr('给 GitApps 点星标', 'Star GitApps'),
            ),
            subtitle: Text(
              starred
                  ? tr('感谢支持！', 'Thanks for the support!')
                  : localFavorite
                  ? tr(
                      '已本地收藏；登录 GitHub 后点按确认星标',
                      'Saved locally; sign in to GitHub and tap to confirm the star',
                    )
                  : loggedIn
                  ? tr(
                      '点按真调用 GitHub 星标，可在仓库详情取消',
                      'Tap to actually call the GitHub star, which can be canceled in the repository details.',
                    )
                  : tr(
                      '需先登录 GitHub；未登录点按先登录',
                      'You need to log in to GitHub first; if you are not logged in, click Log in first',
                    ),
            ),
            trailing: starred ? null : const GlyphIcon(Glyphs.chevronForward),
            onPressed: starred || _starring
                ? null
                : () async {
                    if (_starring) return;
                    setState(() => _starring = true);
                    try {
                      final wasLocalFavorite = widget.state.isFavorite(
                        'lhjyxy/GitApps',
                      );
                      if (!widget.state.isLoggedIn) {
                        await showGithubLogin(
                          context,
                          widget.state,
                          starPrompt: false,
                        );
                        if (!mounted || !widget.state.isLoggedIn) return;
                      }
                      final repo = await Api.instance.repo('lhjyxy', 'GitApps');
                      var pushedStar = false;
                      if (!widget.state.isFavorite(repo.fullName)) {
                        widget.state.authError = null;
                        await widget.state.toggleFavorite(repo);
                        pushedStar = true;
                      }
                      if (!mounted) return;
                      setState(() {});
                      final nowFavorite = widget.state.isFavorite(
                        repo.fullName,
                      );
                      final err = widget.state.authError;
                      showBanner(
                        context,
                        // 登录前就是本地收藏时，同步合并分不清是否
                        // 已在 GitHub 星标，不假报已星标。
                        wasLocalFavorite && !pushedStar && nowFavorite
                            ? tr(
                                '已登录；该仓库原为本地收藏，星标状态请在仓库详情确认',
                                'Signed in; this repo was a local favorite, confirm its star state in repository details',
                              )
                            : nowFavorite && err == null
                            ? tr(
                                '已星标，感谢支持！',
                                'Starred, thank you for your support!',
                              )
                            : tr(
                                '星标失败，请稍后在仓库详情重试${err == null ? '' : '：$err'}',
                                'Star failed, please retry in repository details${err == null ? '' : ': $err'}',
                              ),
                        error:
                            !(nowFavorite && err == null) &&
                            !(wasLocalFavorite && !pushedStar && nowFavorite),
                      );
                    } catch (e) {
                      if (mounted) {
                        showBanner(
                          context,
                          tr(
                            '星标失败：${friendlyError(e)}',
                            'Star failure: ${friendlyError(e)}',
                          ),
                          error: true,
                        );
                      }
                    } finally {
                      if (mounted) setState(() => _starring = false);
                    }
                  },
          ),
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.info),
            title: Text(tr('查看 GitApps 仓库', 'View the GitApps repository')),
            subtitle: Text(
              tr('在软件内打开仓库详情', 'Open the repository details in the software'),
            ),
            trailing: const GlyphIcon(Glyphs.chevronForward),
            onPressed: () => openRepoLink(
              context,
              widget.state,
              'https://github.com/lhjyxy/GitApps',
            ),
          ),
        ];

      case 7:
        // 赞助与名单单独成页（lhj 2026-12-24 定版：更新版第 3 页，
        // 不与星标同页）：赞助入口在上，其下是赞助名单
        // （按金额从高到低）；无人赞助时显示空状态，不造假名单。
        // 本页只在 supportEntryVisible 时进入页序，商店版/链接
        // 无效时整页不出现；付款走系统浏览器外跳爱发电，
        // 不内嵌支付、不解锁功能。
        return [
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.star),
            title: Text(tr('支持开发者', 'Support the developer')),
            subtitle: Text(
              tr(
                '自愿赞助 · 爱发电，不解锁任何功能，请量力而行',
                'Voluntary support via Afdian, unlocks nothing; '
                    'please give within your means',
              ),
            ),
            trailing: const GlyphIcon(Glyphs.chevronForward),
            onPressed: () async {
              final ok = await PlatformBridge.instance.openUrlChooser(
                afdianSupportUrl,
              );
              if (!ok && mounted) {
                showBanner(
                  context,
                  tr(
                    '打开爱发电失败，请检查浏览器后重试',
                    'Failed to open Afdian, please check your browser '
                        'and try again',
                  ),
                  error: true,
                );
              }
            },
          ),
          // 帮忙宣传（lhj 2026-12-25）：最后一页二级菜单，
          // 首次版与更新版都有；文案可直接复制，宣传效果好
          // 加群艾特作者，下个版本引导页宣传贡献加名字。
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.star),
            title: Text(tr('帮忙宣传', 'Help spread the word')),
            subtitle: Text(
              tr(
                '点开复制现成文案；宣传效果好，在「关于」页加群艾特我，'
                    '新版本引导页宣传贡献里会增加你的名字',
                'Open to copy ready-made text; if it spreads well, '
                    'join the group from About and mention me to be '
                    'named in the next version',
              ),
            ),
            trailing: const GlyphIcon(Glyphs.chevronForward),
            onPressed: () => pushPage(context, () => const PromoCopyPage()),
          ),
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.info),
            title: Text(tr('赞助名单', 'Sponsors')),
            subtitle: Text(
              tr(
                '按赞助金额从高到低；仅列出同意公开昵称的赞助者',
                'Sorted by amount, highest first; only sponsors who '
                    'agreed to be named are listed',
              ),
            ),
          ),
          if (sortedSponsors().isEmpty)
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.person),
              title: Text(tr('暂无赞助者', 'No sponsors yet')),
              subtitle: Text(
                tr(
                  '还没有人赞助，名单为空；愿意的话可以成为第一位，'
                      '不赞助也不影响任何功能',
                  'Nobody has sponsored yet, so this list is empty. '
                      'You could be the first, and not sponsoring '
                      'affects no features',
                ),
              ),
            )
          else
            for (var i = 0; i < sortedSponsors().length; i++)
              DecorationListItem(
                leading: Text(
                  '#${i + 1}',
                  style: AppTextStyle.body.of(context),
                ),
                title: Text(sortedSponsors()[i].name),
                subtitle: Text(
                  tr(
                    '赞助 ${formatSponsorAmount(sortedSponsors()[i].amountYuan)}',
                    'Supported ${formatSponsorAmount(sortedSponsors()[i].amountYuan)}',
                  ),
                ),
              ),
        ];

      default:
        return const [];
    }
  }

  @override
  Widget build(BuildContext context) {
    // 自监听语言 revision：无论从首次启动、更新重弹还是设置里重新
    // 打开进入，切语言/运行时译文到达都整页即时换字（内容在
    // builder 内现建，不返回缓存的同一 widget 实例挡住重建）。
    return ValueListenableBuilder<int>(
      valueListenable: L10n.revision,
      builder: (context, _, _) => _buildPage(context),
    );
  }

  Widget _buildPage(BuildContext context) {
    final pages = _visiblePages;
    final last = _page == pages.length - 1;
    // 引导页可关闭（lhj 2026-12-25 定版）：顶栏「跳过」
    // 与系统返回都直接关闭并记录当前版本，同版本不再重弹；
    // 已改设置保留。系统返回不退出软件。
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _finish();
      },
      child: PrismScaffold(
        bar: prismBar(
          context,
          AppBar(
            title: const Text('GitApps'),
            actions: [
              // 跳过放最上面原关闭按钮位置，不再另设 X。
              AppTonalButton(label: tr('跳过', 'Skip'), onPressed: _finish),
            ],
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: PageView.builder(
                  controller: _controller,
                  itemCount: pages.length,
                  onPageChanged: (i) => setState(() => _page = i),
                  itemBuilder: (context, vi) {
                    final i = pages[vi];
                    return ListView(
                      padding: const EdgeInsets.fromLTRB(12, 8, 16, 12),
                      children: [
                        Center(child: _pageHeader(i)),
                        const SizedBox(height: AppSpace.lg),
                        Text(
                          _titles[i],
                          textAlign: TextAlign.center,
                          style: AppTextStyle.headline.of(context),
                        ),
                        const SizedBox(height: AppSpace.sm),
                        Text(
                          _subs[i],
                          textAlign: TextAlign.center,
                          style: AppTextStyle.body.of(context),
                        ),
                        const SizedBox(height: AppSpace.xl),
                        ..._pageItems(i),
                      ],
                    );
                  },
                ),
              ),
              Text(
                tr(
                  '第 ${_page + 1} / ${pages.length} 页',
                  'Page ${_page + 1} of ${pages.length}',
                ),
                style: AppTextStyle.footnote.of(context),
              ),
              const SizedBox(height: AppSpace.sm),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < pages.length; i++)
                    Container(
                      width: i == _page ? 20 : 8,
                      height: 8,
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: ShapeDecoration(
                        shape: AppShape.xs,
                        color: i == _page
                            ? const Color(0xFF0A84FF)
                            : const Color(0xFF8E8E93),
                      ),
                    ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.all(24),
                child: Row(
                  children: [
                    // 上一页：第 1 页时禁用（保留占位，按钮不跳动），
                    // 其余页点按回到上一页，已改的设置不丢失。
                    SizedBox(
                      width: 112,
                      child: AppTonalButton(
                        label: tr('上一页', 'Back'),
                        onPressed: _page == 0
                            ? null
                            : () => _controller.previousPage(
                                duration: const Duration(milliseconds: 280),
                                curve: Curves.easeOut,
                              ),
                      ),
                    ),
                    const SizedBox(width: AppSpace.md),
                    Expanded(
                      child: FilledButton(
                        onPressed: last
                            ? _finish
                            : () => _controller.nextPage(
                                duration: const Duration(milliseconds: 280),
                                curve: Curves.easeOut,
                              ),
                        child: Text(
                          last ? tr('开始使用', 'Get started') : tr('下一步', 'Next'),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
