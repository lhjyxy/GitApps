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
import 'package:cupertino_native_better/cupertino_native_better.dart';

import '../engine/accelerator.dart';
import '../engine/api.dart';
import '../engine/platform.dart';
import '../engine/settings.dart';
import '../engine/state.dart';
import '../engine/support_developer.dart';
import '../engine/translate.dart';
import 'bar.dart';
import 'changelog.dart';
import 'common.dart';
import 'glyphs.dart';
import 'l10n.dart';
import 'link_open.dart';
import 'profile.dart';

/// 帮忙宣传文案（lhj 2026-12-25 定稿原文）：引导页最后一页
/// 二级菜单里可直接复制，首次版与更新版都有。
const promoCopyText = '''给大家推荐一个我自己在用的软件 GitApps，iOS 端的 GitHub 开源软件商店。

GitHub 是全球最大的开源软件宝库，软件多、质量高、免费无广告，但普通人用起来太难：国内直连经常打不开、全是英文看不懂、下载入口藏在 Release 里一层层翻、装完还不知道哪个更新了。

GitApps 把这些都解决了：不用开 VPN、不用魔法，打开就能直连 GitHub；自带翻译，项目介绍、更新日志一键变中文；中文搜英文项目、一键下载 iOS 安装包、安装/续签记录提醒更新，还有五种侧载安装方式。界面是液态玻璃风格，颜值在线，深色浅色纯黑都能换。

免费开源、无广告、无内购，支持 iOS 15 及以上。

下载方法：打开 GitHub，搜索 GitApps，找到作者 lhjyxy 的仓库，点进 Releases，下载最新版的 IPA 安装包，装上就能用。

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
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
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
          const SizedBox(height: 16),
          GlassSurface(
            radius: 20,
            padding: const EdgeInsets.all(16),
            child: SelectableText(
              promoCopyText,
              style: AppTextStyle.body.of(context),
            ),
          ),
          const SizedBox(height: 16),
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
  void dispose() {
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
      PlatformBridge.instance.setBackgroundAutoUpdate(target).then((ok) {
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
    // 迁移重开明示已在本页展示（更新引导页首）：完成/跳过
    // 时才落已看标记并持久化，一次性不重复打扰；中途杀进程
    // 未走到这里则下次更新引导仍明示。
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

  Future<void> _export() async {
    if (_configBusy) return;
    setState(() => _configBusy = true);
    try {
      final ok = await PlatformBridge.instance.exportBackupFile(
        'gitapps-config.json',
        widget.state.exportBackup(),
      );
      if (mounted)
        showBanner(
          context,
          ok
              ? tr('配置已导出', 'Configuration exported')
              // 平台只回 bool，分不清取消与失败，不假报已取消。
              : tr('未导出（已取消或导出失败）', 'Not exported (canceled or failed)'),
          error: !ok,
        );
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
      PlatformBridge.instance.setBackgroundAutoUpdate(s.backgroundAutoUpdate);
      if (mounted) {
        setState(() {});
        showBanner(
          context,
          tr(
            '配置导入完成，可继续检查后面几页',
            'The configuration import is complete, you can continue to check the following pages.',
          ),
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

  Widget _switch(String title, String sub, bool value, ValueChanged<bool> f) {
    return DecorationListItem(
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(sub),
      trailing: CNSwitch(value: value, onChanged: f),
      onPressed: () => f(!value),
    );
  }

  /// 加速扩池迁移重开线路的一次性明示（与安卓同文案）：
  /// 明说曾被迁移重开、无法自动还原、请到加速线路页复查
  /// 手动关闭；只对更新引导且未看过的用户出现一次。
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

  /// GitHub 加速开关（v1.5.1.1 定版默认开+全部加速/全局模式，
  /// 引导页可关闭）：开=全部加速含登录走线路，关=不走加速；
  /// 安全档在设置里改。改动即时持久化，关了不被默认值顶回。
  Widget _accelSwitch(AppSettings s) => _switch(
    tr('GitHub 加速（全局模式）', 'GitHub acceleration (full mode)'),
    tr(
      '默认开启：搜索、下载、申请登录码与轮询都走加速线路，不占 VPN；'
          '登录码与 Token 会经胜出线路运营方，运营方理论上可见；'
          '授权页（输密码与二次验证码）永远直连 GitHub 官方地址。'
          '不想用可在这里关闭，或到设置改安全档（登录全直连）。'
          '今后你手动关闭的线路不会被更新自动重开，新增默认开启'
          '的线路可在设置里逐条开启或恢复默认优先级',
      'On by default: search, downloads, sign-in code and polling '
          'use acceleration routes, no VPN; the device code and '
          'token pass through the winning route operator, who could '
          'theoretically see them; the authorization page (password '
          'and two-factor code) always opens official GitHub '
          'directly. Turn it off here or switch to Safe mode (fully '
          'direct sign-in) in Settings. From now on, routes you '
          'turn off manually are never re-enabled by updates; '
          'newly default-on routes can be enabled in Settings',
    ),
    s.accelEnabled,
    (v) => _update((x) {
      x.accelEnabled = v;
      if (v) {
        x.accelMode = accelModeFull;
        x.accelFullAck = true;
      }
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
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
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

  static Widget _colorDot(int color) => Container(
    width: 22,
    height: 22,
    decoration: BoxDecoration(color: Color(color), shape: BoxShape.circle),
  );

  /// 分组小标题（汇总分组用）：左对齐、次要色，不占卡片背景。
  Widget _sectionLabel(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 18, 4, 6),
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
          const SizedBox(height: 4),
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
      radius: 20,
      color: context.colorScheme.surfaceContainer,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: Row(
        children: [
          versionCol(tr('之前的正式版', 'Previous stable'), lastFormalVersion, false),
          const GlyphIcon(Glyphs.chevronForward, size: 22),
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
      width: 64,
      height: 64,
      radius: 32,
      color: context.colorScheme.surfaceContainer,
      alignment: Alignment.center,
      child: GlyphIcon(glyph, size: 30),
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
                final locale =
                    WidgetsBinding.instance.platformDispatcher.locale;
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
                    WidgetsBinding
                        .instance
                        .platformDispatcher
                        .locale
                        .languageCode,
                    WidgetsBinding
                            .instance
                            .platformDispatcher
                            .locale
                            .countryCode ??
                        '',
                  ),
                );
              }
            }),
          ),
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.download),
            title: Text(tr('导入配置', 'Import configuration')),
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
            title: Text(tr('导出配置', 'Export configuration')),
            subtitle: Text(
              tr(
                '把当前设置导出为配置文件',
                'Export current settings as configuration file',
              ),
            ),
            onPressed: _configBusy ? null : _export,
          ),
        ];
      case 1:
        // 已更新：更新版对比上次正式版列全部新功能，并在上方给
        // 更新相关选项（真设置即时生效）；首次版只列当前版本。
        return [
          if (widget.state.onboardingForUpdate) ...[
            // 迁移重开一次性明示放更新页首位，看过完成/跳过
            // 后落标记不再出现。
            if (shouldShowAccelReopenNotice(
              s,
              onboardingForUpdate: widget.state.onboardingForUpdate,
            ))
              _accelReopenNotice(),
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
                '只在记录页显示可更新，顶栏/角标/关于页不提示',
                'Updates show only in Records, no top bar/badge/About hints',
              ),
              s.hideUpdateHints,
              (v) => _update((x) => x.hideUpdateHints = v),
            ),
            _switch(
              tr('预加载', 'Preloading'),
              tr(
                '翻译会话与 GitHub 常用页面提前加载',
                'Preload translation sessions and common GitHub pages',
              ),
              s.preloadEnabled,
              (v) => _update((x) => x.preloadEnabled = v),
            ),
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
          // 版本对照卡：只对照之前的正式版与现在的版本，
          // 中间的过渡版本不出现、不介绍（lhj 定版）。
          if (widget.state.onboardingForUpdate) _versionCompareCard(),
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
                    tr('关', 'Close'),
                    tr('标准', 'Standard'),
                    tr('极致', 'Extreme'),
                    tr('全局液态玻璃', 'Global liquid glass'),
                  ][s.glass]
                : _unknownValue,
            [
              tr('关', 'Close'),
              tr('标准', 'Standard'),
              tr('极致', 'Extreme'),
              tr('全局液态玻璃', 'Global liquid glass'),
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
                    tr('记录', 'Records'),
                    widget.state.favoriteLabel,
                    tr('设置', 'Settings'),
                  ][s.defaultTab]
                : _unknownValue,
            [
              tr('发现', 'Discover'),
              tr('搜索', 'Search'),
              tr('记录', 'Records'),
              widget.state.favoriteLabel,
              tr('设置', 'Settings'),
            ],
            s.defaultTab >= 0 && s.defaultTab <= 4 ? s.defaultTab : -1,
            (v) => _update((x) => x.defaultTab = v),
          ),
          _choice(
            tr('发现默认分类', 'Discover default categories'),
            s.defaultCategory >= 0 && s.defaultCategory <= 3
                ? [
                    tr('推荐', 'Recommended'),
                    tr('趋势', 'Trend'),
                    tr('最新', 'Latest'),
                    tr('最受欢迎', 'Most popular'),
                  ][s.defaultCategory]
                : _unknownValue,
            [
              tr('推荐', 'Recommended'),
              tr('趋势', 'Trend'),
              tr('最新', 'Latest'),
              tr('最受欢迎', 'Most popular'),
            ],
            s.defaultCategory >= 0 && s.defaultCategory <= 3
                ? s.defaultCategory
                : -1,
            (v) => _update((x) => x.defaultCategory = v),
          ),
          _switch(
            tr('搜索显示在标签栏', 'Searches appear in the tab bar'),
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
            tr('标签栏旁单独圆形按钮', 'Separate round button next to tab bar'),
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
          _switch(
            tr('预加载', 'Preload'),
            tr('提前加载下一页更流畅', 'Loading the next page in advance is smoother'),
            s.preloadEnabled,
            (v) => _update((x) => x.preloadEnabled = v),
          ),
          _switch(
            tr('续签到期提醒', 'Renewal expiry reminders'),
            tr(
              '签名快到期时本地通知提醒；免费账号 7 天到期',
              'Local notification before signing expires; free accounts expire in 7 days',
            ),
            s.expiryReminder,
            (v) => _update((x) => x.expiryReminder = v),
          ),
        ];
      case 4:
        const methods = [
          'auto',
          'inApp',
          'certificate',
          'trollStore',
          'container',
          'share',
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
          // 精确调节：原生步进 ±1 + 点数值输入，不再档位
          // 单选，任意 1–128 都能调出。
          DecorationListItem(
            title: Text(
              tr('下载线程', 'Download thread'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              tr(
                '${s.downloadThreads} 线程（默认 32，上限 128）',
                '${s.downloadThreads} threads (default 32, max 128)',
              ),
            ),
            trailing: NumberStepperTrailing(
              value: s.downloadThreads.toDouble(),
              valueLabel: '${s.downloadThreads}',
              min: 1,
              max: 128,
              semanticLabel: tr('下载线程', 'Download thread'),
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
            installMethodLabels[s.installMethod] ?? _unknownValue,
            [for (final m in methods) installMethodLabels[m]!],
            methods.indexOf(s.installMethod),
            (v) => _update((x) => x.installMethod = methods[v]),
          ),
          _switch(
            tr('已安装巨魔', 'TrollStore installed'),
            tr(
              '仅 iOS 14.0–17.0 特定版本；系统检测不了，请如实选择，自动安装会优先巨魔',
              'iOS 14.0-17.0 only; cannot be detected, please declare honestly',
            ),
            s.hasTrollStore,
            (v) => _update((x) => x.hasTrollStore = v),
          ),
          _switch(
            tr('灵动岛下载进度', 'Live Activities on Dynamic Island'),
            tr(
              '默认关闭；开启后下载/续签进度显示在灵动岛与锁屏，可随时关闭',
              'Off by default; when on, download/renewal progress shows on Dynamic Island',
            ),
            s.liveActivities,
            (v) => _update((x) => x.liveActivities = v),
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
              '默认关；iOS 后台受限，系统择机唤醒检查并通知',
              'Off by default; iOS wakes the app to check and notify',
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
              if (v) x.autoTranslate = true; // 分项依赖总开关，联动开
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
            tr('记录显示在标签栏', 'Records are shown in the tab bar'),
            tr('关掉后从设置进入', 'After turning it off, go to settings.'),
            s.showLibraryTab,
            (v) => _update((x) => x.showLibraryTab = v),
          ),
          _switch(
            tr(
              '${widget.state.favoriteLabel}显示在标签栏',
              '${widget.state.favoriteLabel}Displayed in the tab bar',
            ),
            tr('关掉后从设置进入', 'After turning it off, go to settings.'),
            s.showFavoritesTab,
            (v) => _update((x) => x.showFavoritesTab = v),
          ),
          _switch(
            tr('关于显示在标签栏', 'About displaying in tab bar'),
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
                      if (mounted)
                        showBanner(
                          context,
                          tr('星标失败：$e', 'Star failure: $e'),
                          error: true,
                        );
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
    // 引导页可关闭（lhj 2026-12-25 定版）：顶栏关闭按钮、「跳过」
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
              IconButton(
                onPressed: _finish,
                icon: const GlyphIcon(Glyphs.close),
                tooltip: tr('关闭引导页', 'Close guide'),
              ),
            ],
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              Align(
                alignment: Alignment.centerRight,
                child: AppTonalButton(
                  label: tr('跳过', 'Skip'),
                  onPressed: _finish,
                ),
              ),
              Expanded(
                child: PageView.builder(
                  controller: _controller,
                  itemCount: pages.length,
                  onPageChanged: (i) => setState(() => _page = i),
                  itemBuilder: (context, vi) {
                    final i = pages[vi];
                    return ListView(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                      children: [
                        Center(child: _pageHeader(i)),
                        const SizedBox(height: 16),
                        Text(
                          _titles[i],
                          textAlign: TextAlign.center,
                          style: AppTextStyle.headline.of(context),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _subs[i],
                          textAlign: TextAlign.center,
                          style: AppTextStyle.body.of(context),
                        ),
                        const SizedBox(height: 20),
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
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < pages.length; i++)
                    Container(
                      width: i == _page ? 20 : 8,
                      height: 8,
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(4),
                        color: i == _page
                            ? context.colorScheme.primary
                            : context.colorScheme.onSurfaceVariant.withValues(
                                alpha: 0.4,
                              ),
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
                    const SizedBox(width: 12),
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
