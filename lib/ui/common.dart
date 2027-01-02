// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 公共组件（3.2 完全重新设计：卡片流）：无左滑返回路由、仓库卡片、
/// 头像（下采样+固定占位，流畅优先）、元信息小标签、分区标题。
library;

import 'dart:async';

import 'windows_breakpoints.dart';

import 'dart:io' show Platform;
import 'dart:ui' show FrameTiming;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/api.dart';
import '../engine/haptics.dart';
import '../engine/avatar_cache.dart';
import '../engine/models.dart';
import '../engine/recommendation_v2.dart'
    show RecoEventType, RecoNotInterestedReason;
import '../engine/share_text.dart';
import '../engine/update_logic.dart';
import '../engine/windows_install.dart';
import '../engine/perf.dart';
import '../engine/platform.dart';
import '../engine/progressive_loading.dart';
import '../engine/downloader.dart';
import '../engine/state.dart';
import '../engine/tiers.dart';

export '../engine/tiers.dart' show GlassLayer;
import '../engine/translate.dart';
import 'bar.dart';
import 'glyphs.dart';
import 'l10n.dart';
import 'link_open.dart';
import 'metrics.dart';
import 'motion.dart';
export 'motion.dart';

export 'metrics.dart';

/// 横屏两页判定（全界面统一口径）：宽>高且宽≥700 才分
/// 两页；竖屏/窄横屏保持单页原样，不挤压内容。
/// 版本号显示精简（仅显示层，判定逻辑不变）：只留数字
/// 点分段，如 v2.5.5-beta+abc123 → 2.5.5；无数字段原样。
String displayVersion(String raw) {
  final m = RegExp(r'\d+(?:\.\d+)+|\d+').firstMatch(raw);
  return m?.group(0) ?? raw;
}

bool landscapeTwoPane(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return WindowsBreakpoints.twoPaneFor(size.width, size.height);
}

/// 滚动控制器组（组装厂模式：框架现成 ScrollController
/// 组装，不引新依赖、不改组件库）。只有首页两页同时拖动
/// （用户定版：首页一次性拖动两个，别的界面都不是），
/// 故联动默认关、首页显式 sync: true；其余界面两页
/// 各自独立滑动。联动时滑任意一页另一页同步相同偏移
/// （按各自可滚范围钳制，短页到底停住不锁死长页）。
/// 长标题统一机制（用户定版：缩字体保证显示完全、不省略）：
/// 单行放不下先等比缩字号，缩到可读下限（基准的 62%、且
/// 不低于 11）仍放不下才换行多行完整显示。根因：顶栏等
/// 定高容器里 maxLines 多行 Text 会被 ClipRect 纵向裁掉
/// （JMComic3-APK-NO-Ads 多行溢出被裁），缩字单行/下限
/// 换行从源头消除裁切。全界面长名（顶栏/卡片/应用库/
/// 刷项目）统一走此件，不再各处 maxLines 硬扛。
class ShrinkingTitle extends StatelessWidget {
  const ShrinkingTitle(
    this.text, {
    super.key,
    this.style,
    this.maxWrapLines = 3,
    this.textAlign,
  });

  final String text;
  final TextStyle? style;

  /// 缩到下限换行时的最大行数（仍不省略：超长名按词/连
  /// 字符断行，行数给足；定高顶栏传 2 并靠缩字先行）。
  final int maxWrapLines;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) {
    final base = style ?? DefaultTextStyle.of(context).style;
    final baseSize = base.fontSize ?? 17;
    final minSize = (baseSize * 0.62).clamp(11.0, baseSize);
    return LayoutBuilder(
      builder: (context, constraints) {
        final avail = constraints.maxWidth;
        if (!avail.isFinite || avail <= 0) {
          return Text(text, style: base, softWrap: true, textAlign: textAlign);
        }
        final scaler = MediaQuery.textScalerOf(context);
        final painter = TextPainter(
          text: TextSpan(text: text, style: base),
          textDirection: Directionality.of(context),
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        final widthAtBase = painter.width;
        painter.dispose();
        final size = fittedTitleFontSize(
          textWidthAtBase: widthAtBase,
          availableWidth: avail,
          baseFontSize: baseSize,
          minFontSize: minSize,
        );
        final wrap = titleNeedsWrap(
          textWidthAtBase: widthAtBase,
          availableWidth: avail,
          baseFontSize: baseSize,
          minFontSize: minSize,
        );
        // 换行时按行数反推继续缩字（浏览器超长标题）：保证
        // maxWrapLines 行内完整显示，定高顶栏不裁中间行。
        final effectiveSize = wrap
            ? wrappedTitleFontSize(
                textWidthAtBase: widthAtBase,
                availableWidth: avail,
                baseFontSize: baseSize,
                minFontSize: minSize,
                maxLines: maxWrapLines,
              )
            : size;
        return Text(
          text,
          style: base.copyWith(fontSize: effectiveSize, height: 1.1),
          softWrap: wrap,
          maxLines: wrap ? maxWrapLines : 1,
          textAlign: textAlign,
        );
      },
    );
  }
}

class LinkedScrollGroup {
  LinkedScrollGroup({this.sync = false});

  final bool sync;
  final _controllers = <ScrollController>{};
  bool _syncing = false;

  ScrollController addAndGet() {
    final controller = ScrollController();
    _controllers.add(controller);
    if (sync) controller.addListener(() => _syncFrom(controller));
    return controller;
  }

  void _syncFrom(ScrollController source) {
    if (_syncing || !source.hasClients) return;
    _syncing = true;
    try {
      final offset = source.offset;
      for (final other in _controllers) {
        if (identical(other, source) || !other.hasClients) continue;
        final position = other.position;
        final target = offset.clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((other.offset - target).abs() > 0.5) other.jumpTo(target);
      }
    } finally {
      _syncing = false;
    }
  }

  void dispose() {
    for (final controller in _controllers) {
      controller.dispose();
    }
    _controllers.clear();
  }
}

/// 横屏两页行：左页选择 4、右页内容 6（与顶栏左页 0.4、
/// 半屏整块右页 0.6 同一比例），两页各自滚动、联动同步。
class TwoPaneSyncRow extends StatelessWidget {
  const TwoPaneSyncRow({super.key, required this.left, required this.right});

  final Widget left;
  final Widget right;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(flex: 4, child: left),
      Expanded(flex: 6, child: right),
    ],
  );
}

/// 分组列表横屏两页（关于页等）：children 前半左页、
/// 后半右页，各自独立滑动（只有首页两页同时拖动）；
/// 竖屏单页原样 SectionsView。
class SyncedTwoPaneSections extends StatefulWidget {
  const SyncedTwoPaneSections({super.key, required this.children});

  final List<Widget> children;

  @override
  State<SyncedTwoPaneSections> createState() => _SyncedTwoPaneSectionsState();
}

class _SyncedTwoPaneSectionsState extends State<SyncedTwoPaneSections> {
  final _scrollGroup = LinkedScrollGroup();
  late final _leftScroll = _scrollGroup.addAndGet();
  late final _rightScroll = _scrollGroup.addAndGet();

  @override
  void dispose() {
    _scrollGroup.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!landscapeTwoPane(context)) {
      return SectionsView(children: widget.children);
    }
    final split = (widget.children.length / 2).ceil();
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
    return TwoPaneSyncRow(
      left: pane(widget.children.sublist(0, split), _leftScroll),
      right: pane(widget.children.sublist(split), _rightScroll),
    );
  }
}

/// 无左滑返回的卡片路由：只混 CardRouteMixin，不混 DragBackRouteMixin。
/// 系统返回键与顶栏返回保留（UI2 参考预览版2 真关法）。
class NoDragCardRoute<T> extends PageRoute<T> with CardRouteMixin<T> {
  NoDragCardRoute({required this.builder, super.settings});

  final WidgetBuilder builder;

  @override
  set offstage(bool value) {}

  @override
  Widget buildCardPage(BuildContext context) {
    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      child: KeyboardInsetHold(child: scopePageRoute(this, builder(context))),
    );
  }
}

/// 防连点记录：只拦「同类页面 450ms 内重复推」（双击同一卡片），
/// 不同页面/正常连续跳转不被全局锁吞掉。
final _recentPushes = <String, int>{};

/// 页面转场：slide 滑入（默认）/ fade 淡入，设置可调，main 同步。
String pageTransitionMode = 'slide';

/// 全局页面跳转（无左滑返回 + 防连点重复推页）。
Future<T?> pushPage<T>(BuildContext context, Widget Function() builder) async {
  final now = DateTime.now().millisecondsSinceEpoch;
  _recentPushes.removeWhere((_, at) => now - at > 450);
  // 探一次类型做防连点签名（页面构造无副作用）；真正建页在路由
  // builder 与语言 revision 重建时现建新实例——返回同一 widget
  // 实例会被 Flutter 短路，已推入页面切语言不换字（实测 bug）。
  final probe = builder();
  final signature = '${probe.runtimeType}|${probe.key}';
  if (_recentPushes.containsKey(signature)) return null;
  _recentPushes[signature] = now;
  // 首次打开无动画根因：点击帧与重页面首帧构建同帧抢主线程，
  // 300ms 弹簧被首帧卡顿吃掉；先等当前帧结束再推页，
  // 动画从干净帧开始，首次/重开一致。
  await WidgetsBinding.instance.endOfFrame;
  if (!context.mounted) return null;
  Widget page(BuildContext _) => ValueListenableBuilder<int>(
    valueListenable: L10n.revision,
    builder: (_, _, _) => builder(),
  );
  if (pageTransitionMode == 'fade') {
    return Navigator.of(context).push<T>(
      PageRouteBuilder<T>(
        transitionDuration: const Duration(milliseconds: 260),
        reverseTransitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (ctx, _, _) => page(ctx),
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
  }
  return Navigator.of(context).push<T>(NoDragCardRoute<T>(builder: page));
}

/// 统一确认弹窗（prism_ui AlertDialog 真接法，与设置页确认同款）：
/// 返回 true=确认，false/null=取消或划掉。
Future<bool?> showConfirmDialog(
  BuildContext context, {
  required String title,
  required String body,
  String? confirmLabel,
  String? cancelLabel,
  bool destructive = false,
}) {
  return showFloatingDialog<bool>(
    context: context,
    // 监听语言 revision：弹窗打开期间切语言/译文到达即时换字。
    child: ValueListenableBuilder<int>(
      valueListenable: L10n.revision,
      builder: (context, _, _) => AlertDialog(
        title: title,
        destructive: destructive,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(cancelLabel ?? tr('取消', 'Cancel')),
          ),
          if (destructive &&
              motionConfig.enabled &&
              motionConfig.longPressConfirm)
            LongPressConfirm(
              onConfirmed: () => Navigator.of(context).pop(true),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: Text(
                  tr(
                    '长按${confirmLabel ?? '确定'}',
                    'Hold to ${confirmLabel ?? 'confirm'}',
                  ),
                ),
              ),
            )
          else
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(confirmLabel ?? tr('确定', 'OK')),
            ),
        ],
        // 长文规范：正文换行、可选中复制，弹窗膨胀到屏幕
        // 80% 后正文区内部滚动（prism AlertDialog），关键
        // 文案不省略号截断，标题/按钮固定可见。
        child: SelectableText(body),
      ),
    ),
  );
}

/// 签名风险确认弹窗（prism AlertDialog）：所有校验失败
/// （首装无法验证/签名不一致含可能是误判/digest 不符或
/// 畸形/自更新不一致）都给安装选项，按钮「无视风险继续
/// 安装」与取消，正文区分原因与风险等级、展示来源仓库/
/// 版本/包名。返回 true 才放行；取消/划掉不安装。
Future<SignatureRiskChoice> showSignatureRiskDialog(
  BuildContext context,
  SignatureRiskPrompt prompt, {
  AppState? state,
}) async {
  final choice = await showFloatingDialog<SignatureRiskChoice>(
    context: context,
    child: ValueListenableBuilder<int>(
      valueListenable: L10n.revision,
      builder: (context, _, _) => AlertDialog(
        title: signatureRiskTitle(prompt),
        destructive: true,
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.of(context).pop(SignatureRiskChoice.cancel),
            child: Text(tr('取消', 'Cancel')),
          ),
          if (prompt.canReassociate && state != null)
            TextButton(
              onPressed: () =>
                  Navigator.of(context).pop(SignatureRiskChoice.reassociate),
              child: Text(tr('重新关联', 'Re-link')),
            ),
          if (prompt.canUninstallReinstall)
            TextButton(
              onPressed: () =>
                  Navigator.of(context)
                      .pop(SignatureRiskChoice.uninstallReinstall),
              child: Text(tr('卸载原应用后重新安装', 'Uninstall original and reinstall')),
            ),
          TextButton(
            onPressed: () =>
                Navigator.of(context).pop(SignatureRiskChoice.installAtRisk),
            child: Text(tr('无视风险继续安装', 'Install at my own risk')),
          ),
        ],
        child: SelectableText(signatureRiskBody(prompt)),
      ),
    ),
  );
  if (choice == SignatureRiskChoice.reassociate && state != null) {
    // 重新关联：先解除旧关联，再走现有手动关联流程
    // （粘贴仓库链接验证后关联），本次安装停装。
    if (!context.mounted) return SignatureRiskChoice.cancel;
    state.unlinkMatch(prompt.packageName);
    InstalledApp? app;
    for (final a in state.installedApps) {
      if (a.packageName == prompt.packageName) app = a;
    }
    await showManualLinkDialog(
      context,
      state,
      app ??
          InstalledApp(
            label: prompt.packageName,
            packageName: prompt.packageName,
          ),
    );
    return SignatureRiskChoice.reassociate;
  }
  if (choice != SignatureRiskChoice.uninstallReinstall) {
    return choice ?? SignatureRiskChoice.cancel;
  }
  // 卸载确认：明示清数据与系统界面确认，确认后才走卸载。
  if (!context.mounted) return SignatureRiskChoice.cancel;
  final ok = await showConfirmDialog(
    context,
    title: tr('卸载原应用后重新安装？', 'Uninstall original and reinstall?'),
    body: tr(
      '将先卸载已安装的 ${prompt.packageName}，原应用的全部数据会被清除且无法恢复。卸载需你在系统界面再次确认；卸载完成后自动继续安装新包。卸载取消或失败时保留安装包，可重试。',
      'The installed ${prompt.packageName} will be uninstalled first and all its data will be erased permanently. You confirm the uninstall again in the system UI; installation of the new package continues automatically afterwards. If uninstall is cancelled or fails, the package is kept for retry.',
    ),
    confirmLabel: tr('卸载并重新安装', 'Uninstall and reinstall'),
    destructive: true,
  );
  return ok == true
      ? SignatureRiskChoice.uninstallReinstall
      : SignatureRiskChoice.cancel;
}

/// 下载完成保存路径文案（纯构造可单测）：明确到
/// Download/GitApps/文件名，不只说「已保存到下载目录」。
String downloadSavedPathText(String downloadDir, String fileName) =>
    '$downloadDir/$fileName';

/// 不自动安装时下载完成弹窗：明确保存路径（可选中复制），
/// 按钮打开下载目录/安装/分享/关闭；打开目录失败给
/// 路径复制。自动安装完成由调用方横幅提示删包/保留。
Future<void> showDownloadSavedDialog(
  BuildContext context, {
  required AppState state,
  required String fileName,
  required String path,
  bool canInstall = true,
}) async {
  final action = await showFloatingDialog<String>(
    context: context,
    child: ValueListenableBuilder<int>(
      valueListenable: L10n.revision,
      builder: (context, _, _) => AlertDialog(
        title: tr('下载完成', 'Download completed'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(tr('关闭', 'Close')),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop('share'),
            child: Text(tr('分享', 'Share')),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop('openDir'),
            child: Text(tr('打开下载目录', 'Open download folder')),
          ),
          if (canInstall)
            TextButton(
              onPressed: () => Navigator.of(context).pop('install'),
              child: Text(tr('安装', 'Install')),
            ),
        ],
        child: SelectableText(
          tr(
            '$fileName 已保存到：\n$path\n自动安装已关，可点「安装」手动安装，或在下载目录里找这个文件。',
            '$fileName saved to:\n$path\nAutomatic installation is off; tap Install to install manually, or find the file in the download folder.',
          ),
        ),
      ),
    ),
  );
  if (!context.mounted || action == null) return;
  switch (action) {
    case 'openDir':
      final ok = await PlatformBridge.instance.openDownloadDir();
      if (!ok && context.mounted) {
        await Clipboard.setData(ClipboardData(text: path));
        if (context.mounted) {
          showBanner(
            context,
            tr(
              '打不开下载目录，路径已复制：$path',
              'Could not open the download folder; path copied: $path',
            ),
          );
        }
      }
    case 'share':
      final ok = await PlatformBridge.instance.shareFile(path);
      if (!ok && context.mounted) {
        showBanner(context, tr('分享失败', 'Share failed'), error: true);
      }
    case 'install':
      try {
        state.installNotice = null;
        await state.installLocalApk(path);
        if (context.mounted && state.installNotice != null) {
          showBanner(context, state.installNotice!);
        }
      } on ApiException catch (e) {
        if (context.mounted) showBanner(context, e.message, error: true);
      }
  }
}

/// 自动识别首次同意披露（审计 P1）：默认关，任何入口
/// （设置/引导/应用库）首次打开前必须先明示外发字段与
/// 用途，用户确认后调用方才可置 autoRecognize=true
/// （state.updateSettings 随之记 autoRecognizeConsent）；
/// 取消/划掉保持关闭、不记同意。已同意过直接放行，
/// 关掉再打开不重复弹。字段口径以 api.dart
/// buildExternalMatchBody 实际请求体为准：platform +
/// 每批 ≤25 个候选的 packageName/appLabel，及有值时
/// signingFingerprint/installerKind/manifestHint
/// （owner/repo）；不含版本号。后端没认出时 state 还会
/// 用应用名/包名片段作搜索词二轮召回，一并披露。
Future<bool> ensureAutoRecognizeConsent(
  BuildContext context, {
  required bool alreadyConsented,
}) async {
  if (alreadyConsented) return true;
  final ok = await showConfirmDialog(
    context,
    title: tr('开启自动识别？', 'Enable automatic recognition?'),
    body: tr(
      '开启后，GitApps 会把尚未关联仓库的已装应用清单分批（每批最多 25 个）发送给识别后端（api.github-store.org，不带你的 GitHub 账号令牌），用于匹配对应的 GitHub 仓库、关联后检查更新。每条包含：包名、应用名称；有值时还包含签名证书指纹、安装来源类别（如系统/F-Droid/侧载），以及应用清单里声明的仓库提示（作者/仓库名）。不发送版本号。后端没认出的应用，还会用应用名称或包名片段作为搜索词，通过后端索引/GitHub/镜像搜索再匹配一次。识别结果只保存在本机。随时可在设置或应用库关掉此开关，关掉后立即停止发送新的识别请求（已发出的那一批无法撤回）。',
      'When enabled, GitApps sends your installed apps that are not yet linked to a repository, in batches of up to 25, to the recognition backend (api.github-store.org, without your GitHub account token) to match them to GitHub repositories for update checks. Each entry contains the package name and app name, plus, when available, the signing-certificate fingerprint, installer category (e.g. system/F-Droid/sideload), and any repository hint (owner/repo) declared in the app manifest. Version numbers are not sent. Apps the backend cannot identify are searched once more using the app name or package-name segments via the backend index/GitHub/mirrors. Results are stored only on this device. You can turn this off anytime in Settings or the library; turning it off immediately stops new recognition requests (a batch already sent cannot be recalled).',
    ),
    confirmLabel: tr('我已了解，开启自动识别', 'I understand, enable'),
  );
  return ok == true;
}

/// 应用识别单开关副标题（设置/引导/应用库共用）：
/// 本地离线随开关默认开，外发逐包查询另需同意；
/// 收录数从内置库实际条数生成，不写死。
String appRecognitionSubtitle({
  required bool consented,
  required int openCount,
  required int closedCount,
}) {
  final counts = tr(
    '已收录开源 $openCount 个 · 闭源 $closedCount 个。',
    'Catalogued: $openCount open-source · $closedCount closed-source. ',
  );
  return consented
      ? tr(
          '默认开启：本地识别库在本机按包名匹配（不外发清单），未认出的再把包名、名称及有值时的签名指纹、安装来源、仓库提示发给识别后端匹配（不带账号令牌、不发版本号）。$counts关掉停新识别，已关联保留',
          'On by default: the local database matches by package name on-device (no list sent); unidentified apps then send package name, app name and, when available, signing fingerprint, installer category and repository hint to the recognition backend (no account token, no version numbers). ${counts}Turning it off stops new recognition and keeps existing links',
        )
      : tr(
          '默认开启（本地识别）：在本机按包名匹配已装应用，不外发已装清单。外发后端识别需首次同意后才启用。$counts关掉停新识别，已关联保留',
          'On by default (local recognition): matches installed apps by package name on-device without sending your app list. Backend recognition only starts after your first consent. ${counts}Turning it off stops new recognition and keeps existing links',
        );
}

String autoRecognizeSubtitle({
  required int openCount,
  required int closedCount,
}) => appRecognitionSubtitle(
  consented: true,
  openCount: openCount,
  closedCount: closedCount,
);

/// 触感（设置开关真控制；关时不发任何触感）。
bool hapticsEnabled = false; // Windows 无振动

/// 图标框设置（全局同步，设置页/main 写入）：0关闭 1默认 2极其明显；
/// 颜色 0 跟随主题，其余 ARGB。真实生效于头像虚线框与应用图标实线框。
int iconFrameMode = 1;
int iconFrameColor = 0;

/// 默认档克制（截图反馈橙色虚线过重）：1.8 不抢头像内容；
/// 极其明显档仍保留强标识。颜色仍由用户设置决定。
double get iconFrameWidth => iconFrameMode == 2 ? 3.6 : 1.8;

void tapHaptic() {
  if (hapticsEnabled) HapticsService.instance.play(HapticKind.tap);
}

/// 切换振动（开关/标签/分段切换）。
void switchHaptic() {
  if (hapticsEnabled) HapticsService.instance.play(HapticKind.switchToggle);
}

/// 成功振动（安装成功等）。
void successHaptic() {
  if (hapticsEnabled) HapticsService.instance.play(HapticKind.installSuccess);
}

/// 失败振动。
void failureHaptic() {
  if (hapticsEnabled) HapticsService.instance.play(HapticKind.failure);
}

/// 液态玻璃重新分级（beta26）：根部注入档位，表面按层判定。
/// G0 关闭真关（含恒玻璃件退实色）/ G1 轻盈默认仅悬浮层 /
/// G2 浓郁加独立控件 / G3 全局实验加卡片面（standard 质量，
/// 一屏 pane 上限 + 滚动冻结 + 嵌套抑制三护栏）。
/// 判定口诀：浮在内容上的才玻璃；内容本身不玻璃；
/// 一面一 pane；重复出现的件不玻璃。
class GlassTierScope extends StatefulWidget {
  const GlassTierScope({super.key, required this.tier, required this.child});

  final int tier;
  final Widget child;

  @override
  State<GlassTierScope> createState() => _GlassTierScopeState();
}

class _GlassTierScopeState extends State<GlassTierScope> {
  /// 列表滚动中（G3 护栏：内容层 pane 冻结为静态实色，
  /// 停稳恢复，守「缓存守静止不守滚动」）。
  final ValueNotifier<bool> scrolling = ValueNotifier<bool>(false);

  int _contentPanesThisFrame = 0;
  bool _resetScheduled = false;

  /// G3 一屏内容层 pane 上限：同帧按构建序认领，超限退实色。
  /// 计数每帧重置（列表只构建可见+缓存区，近似一屏口径；
  /// 重建多认领只会更保守，不会超限放行）。
  bool claimContentPane() {
    if (_contentPanesThisFrame >= glassContentPaneCap) return false;
    _contentPanesThisFrame++;
    if (!_resetScheduled) {
      _resetScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _contentPanesThisFrame = 0;
        _resetScheduled = false;
      });
    }
    return true;
  }

  @override
  void dispose() {
    scrolling.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _GlassTierData(
      tier: widget.tier.clamp(0, 3),
      scope: this,
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n is ScrollStartNotification) {
            scrolling.value = true;
            appScrolling.value = true;
          } else if (n is ScrollEndNotification) {
            scrolling.value = false;
            appScrolling.value = false;
          }
          return false;
        },
        child: widget.child,
      ),
    );
  }
}

class _GlassTierData extends InheritedWidget {
  const _GlassTierData({
    required this.tier,
    required this.scope,
    required super.child,
  });

  final int tier;
  final _GlassTierScopeState scope;

  @override
  bool updateShouldNotify(_GlassTierData oldWidget) => tier != oldWidget.tier;
}

/// 嵌套抑制：一面一 pane。任一玻璃面内 depth+1，内件
/// 一律实色，替代旧双层套娃（浏览器底栏+每钮、卡+chip）。
class GlassDepthScope extends InheritedWidget {
  const GlassDepthScope({super.key, required this.depth, required super.child});

  final int depth;

  static int of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassDepthScope>()?.depth ?? 0;

  @override
  bool updateShouldNotify(GlassDepthScope oldWidget) =>
      depth != oldWidget.depth;
}

extension GlassContext on BuildContext {
  /// 当前玻璃档位；无 scope（测试/预览子树）按 G0 真关，
  /// 不借库内「无 scope 缺省 ultra」漏玻璃。
  int get glassTier =>
      dependOnInheritedWidgetOfExactType<_GlassTierData>()?.tier ??
      glassTierOff;

  /// 该层表面当前是否玻璃：档位资格 + 嵌套抑制。
  /// 内容层的一屏上限/滚动冻结由 GlassSurface 叠加判定。
  bool glassEnabled(GlassLayer layer) =>
      GlassDepthScope.of(this) == 0 && glassLayerEnabled(glassTier, layer);
}

/// 自绘容器面：按 [layer] 分层判定玻璃，满足才换 LiquidGlass
/// pane，不满足原样渲染 color/gradient/border（修旧全局档
/// 丢色/凭空长框：无表面编码的面永不凭空变玻璃框）。
/// 玻璃时原色/渐变/描边以低 alpha 叠在 pane 上保留强调编码。
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    this.child,
    this.layer = GlassLayer.content,
    this.radius = AppCorner.md,
    this.padding,
    this.color,
    this.gradient,
    this.border,
    this.tint,
    this.width,
    this.height,
    this.constraints,
    this.alignment,
    this.clip = false,
  });

  final Widget? child;

  /// 表面分层（默认内容层：仅 G3 玻璃）。悬浮/控件/装饰
  /// 调用点须显式标注，装饰层永不玻璃。
  final GlassLayer layer;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final Color? color;
  final Gradient? gradient;
  final BoxBorder? border;
  final Color? tint;
  final double? width;
  final double? height;
  final BoxConstraints? constraints;
  final AlignmentGeometry? alignment;
  final bool clip;

  bool get _hasSurface =>
      color != null || gradient != null || border != null || tint != null;

  /// 描边统一 Border.all 传入，superellipse shape 只取均匀 side。
  BorderSide get _borderSide {
    final b = border;
    return b is Border ? b.top : BorderSide.none;
  }

  Widget _solid(BuildContext context, Widget? inner) {
    // 删夹层：装饰层在玻璃档下不再实色面板夹在玻璃与文字
    // 之间（费性能又丑），改半透明，文字直接在玻璃上。
    final effectiveColor =
        layer == GlassLayer.decorative &&
            context.glassTier > glassTierOff &&
            color != null
        ? color!.withValues(alpha: 0.22)
        : color;
    // G3 内容面即使退实色（上限/滚动），内件也不再套 pane，
    // 防逐行按钮把 pane 数顶回去。
    final suppressInner =
        layer == GlassLayer.content && context.glassTier >= glassTierGlobal;
    return Container(
      width: width,
      height: height,
      constraints: constraints,
      alignment: alignment,
      padding: padding,
      decoration: ShapeDecoration(
        color: gradient == null ? effectiveColor : null,
        gradient: gradient,
        shape: AppShape.all(radius).copyWith(side: _borderSide),
      ),
      clipBehavior: clip ? Clip.antiAlias : Clip.none,
      child: suppressInner && inner != null
          ? GlassDepthScope(
              depth: GlassDepthScope.of(context) + 1,
              child: inner,
            )
          : inner,
    );
  }

  Widget _glass(BuildContext context) {
    Widget content = child ?? const SizedBox.shrink();
    if (padding != null) content = Padding(padding: padding!, child: content);
    if (alignment != null) {
      content = Align(alignment: alignment!, child: content);
    }
    // 原表面编码低 alpha 叠加：渐变大卡/描边卡/强调色不被
    // 清玻璃抹平，玻璃质感仍在。叠色层必须铺满整个 pane
    // （含 padding 区）：旧顺序先叠色后 padding，叠色只包
    // 文字形成内层椭圆（搜索历史 flclash 胶囊真机圈出）。
    if (color != null || gradient != null || border != null) {
      content = DecoratedBox(
        decoration: ShapeDecoration(
          color: gradient == null
              ? color!.withValues(alpha: color!.a * 0.4)
              : null,
          gradient: gradient,
          shape: AppShape.all(radius).copyWith(side: _borderSide),
        ),
        child: content,
      );
    }
    if (clip) {
      content = ClipPath(
        clipper: ShapeBorderClipper(shape: AppShape.all(radius)),
        child: content,
      );
    }
    final t = tint;
    return SizedBox(
      width: width,
      height: height,
      child: ConstrainedBox(
        constraints: constraints ?? const BoxConstraints(),
        child: LiquidGlass(
          style: t != null && t.a >= 0.5
              ? LiquidGlassStyle.tinted(context.colorScheme, t)
              : LiquidGlassStyle.regular(context.colorScheme),
          borderRadius: AppRadius.all(radius),
          child: GlassDepthScope(
            depth: GlassDepthScope.of(context) + 1,
            child: content,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasSurface || !context.glassEnabled(layer)) {
      return _solid(context, child);
    }
    if (layer == GlassLayer.content) {
      // 全局玻璃方案：内容层恒定同一棵树，不随滚动在
      // 玻璃/实色间切换重挂子树（点击就返回/状态丢失根因：
      // 切换 remount 使手势与路由状态被重置）。pane 上限
      // 在首次构建判定，滚动只靠快照护栏不换结构。
      final data = context.dependOnInheritedWidgetOfExactType<_GlassTierData>();
      if (data == null || !data.scope.claimContentPane()) {
        return _solid(context, child);
      }
      return _glass(context);
    }
    return _glass(context);
  }
}

/// Tonal 胶囊按钮：独立控件层（顶栏传 floating），G2 起
/// 玻璃胶囊，G0/G1 实色 TonalButton 与原来一致。
class AppTonalButton extends StatelessWidget {
  const AppTonalButton({
    super.key,
    this.size = TonalButtonSize.section,
    this.glyph,
    required this.label,
    required this.onPressed,
    this.layer = GlassLayer.control,
    this.filled,
    this.iconOnly = false,
    this.expand = false,
  });

  final TonalButtonSize size;
  final Glyph? glyph;

  /// 名称：iconOnly 时不显示文字（按钮太宽就是因为
  /// 显示了名称，用户定版只显示图标），只留作无障碍
  /// 语义标签，读屏仍能念出。
  final String label;
  final VoidCallback? onPressed;
  final GlassLayer layer;
  final bool iconOnly;
  final bool expand;

  /// 图标实心状态（点赞/收藏选中实心、未选描边）；
  /// null 保持原口径恒实心。用组件库 AnimatedGlyph
  /// 现成填充动画，不自绘。
  final bool? filled;

  @override
  Widget build(BuildContext context) {
    if (!context.glassEnabled(layer) && filled == null && !iconOnly) {
      return TonalButton(
        size: size,
        glyph: glyph,
        label: label,
        onPressed: onPressed,
      );
    }
    final scheme = context.colorScheme;
    final g = glyph;
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: label,
      onTap: onPressed,
      child: PressRegion(
        onTap: onPressed,
        child: _pane(
          context,
          Container(
            constraints: BoxConstraints(
              minHeight: size.button,
              // 纯图标方形紧凑：宽等于高，不再被名称撑宽。
              minWidth: iconOnly ? size.button : 0,
            ),
            // 横向内边距随档收窄：compact 按钮不再和 bar
            // 一样宽（横屏点赞等按钮太宽，用户定版）。
            padding: EdgeInsets.symmetric(
              horizontal: iconOnly
                  ? 6
                  : switch (size) {
                      TonalButtonSize.compact => 10,
                      TonalButtonSize.section => 12,
                      _ => 16,
                    },
            ),
            child: Row(
              mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (g != null) ...[
                  IconTheme(
                    data: IconThemeData(
                      color: onPressed == null
                          ? scheme.onSurface.withValues(alpha: 0.38)
                          : scheme.onSurface,
                    ),
                    child: AnimatedGlyph(glyph: g, filled: filled ?? true),
                  ),
                  if (!iconOnly) const SizedBox(width: AppSpace.sm),
                ],
                if (!iconOnly)
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        maxLines: 1,
                        softWrap: false,
                        style: AppTextStyle.subheadline
                            .of(context)
                            .copyWith(
                              color: onPressed == null
                                  ? scheme.onSurface.withValues(alpha: 0.38)
                                  : scheme.onSurface,
                            ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _pane(BuildContext context, Widget child) {
    if (context.glassEnabled(layer)) {
      return LiquidGlass(
        style: LiquidGlassStyle.regular(context.colorScheme),
        child: child,
      );
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: context.colorScheme.surfaceContainerHighest,
        shape: AppShape.full,
      ),
      child: child,
    );
  }
}

/// 可点 Chip：独立控件层，G2 起玻璃胶囊，G0/G1 库内 Chip 实色。
class AppGlassChip extends StatelessWidget {
  const AppGlassChip({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    if (!context.glassEnabled(GlassLayer.control)) {
      return Chip(label: label, onPressed: onPressed);
    }
    return SizedBox(
      height: TonalButtonSize.section.button,
      child: PressRegion(
        onTap: onPressed,
        child: LiquidGlass(
          style: LiquidGlassStyle.regular(context.colorScheme),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Center(
              widthFactor: 1,
              child: Text(
                label,
                maxLines: 3,
                style: AppTextStyle.subheadline.of(context, emphasized: true),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 最小热区 48×48（鼠标/触控都好点，视觉件不变）。
const double kMinTouchTarget = 48;

class MinTouchTarget extends StatelessWidget {
  const MinTouchTarget({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(
      minWidth: kMinTouchTarget,
      minHeight: kMinTouchTarget,
    ),
    child: Center(widthFactor: 1, heightFactor: 1, child: child),
  );
}

/// Windows 行动作：禁用左滑，右键菜单承载动作（类名保留兼容调用方）。
class SwipeRevealAction {
  const SwipeRevealAction({
    required this.label,
    required this.glyph,
    required this.onPressed,
    this.danger = false,
  });
  final String label;
  final Glyph glyph;
  final VoidCallback onPressed;
  final bool danger;
}

class SwipeRevealActions extends StatelessWidget {
  const SwipeRevealActions({
    super.key,
    required this.actions,
    required this.child,
    this.radius = AppCorner.listGroup,
  });
  final List<SwipeRevealAction> actions;
  final Widget child;
  final double radius;
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapDown: (d) => Navigator.of(context).push<void>(
        AnchoredPopupRoute<void>(
          barrierLabel: 'actions',
          placement: PopupPlacement.belowPoint,
          anchorOf: () => d.globalPosition & Size.zero,
          builder: (_) => PopupMenu(
            items: [
              for (final a in actions)
                PopupMenuItem(label: a.label, onPressed: a.onPressed),
            ],
          ),
        ),
      ),
      child: child,
    ),
  );
}

/// 列表顶部一行小字提示（左滑露出菜单）。
class SwipeHintText extends StatelessWidget {
  const SwipeHintText({super.key});
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      AppPageMetrics.horizontal,
      0,
      AppPageMetrics.horizontal,
      6,
    ),
    child: Text(
      tr('右键打开菜单', 'Right-click for actions'),
      style: AppTextStyle.footnote
          .of(context)
          .copyWith(color: context.colorScheme.onSurfaceVariant),
    ),
  );
}

/// 小列表胶囊按钮（全软件统一）：悬浮层，G1 起玻璃胶囊，
/// G0 真关退实色胶囊（修旧 0 档霜面漏网）。小列表走
/// PopupAnchor：菜单从胶囊形变长出、滑动松手选中。
class GlassMenuButton extends StatelessWidget {
  const GlassMenuButton({
    super.key,
    required this.label,
    required this.semanticLabel,
    required this.items,
  });

  final String label;
  final String semanticLabel;
  final List<PopupMenuItem> Function() items;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      child: PopupAnchor(
        placement: PopupPlacement.overAnchorStart,
        popupBuilder: (_) => PopupMenu(items: items()),
        targetBuilder: (open) => PressRegion(
          onTap: () {
            tapHaptic();
            open();
          },
          child: _GlassPill(label: label),
        ),
      ),
    );
  }
}

/// 同款胶囊（非小列表点按入口，如搜索页「筛选」）。
class GlassPillButton extends StatelessWidget {
  const GlassPillButton({
    super.key,
    required this.label,
    required this.semanticLabel,
    required this.onTap,
  });

  final String label;
  final String semanticLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      onTap: onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: _GlassPill(label: label),
      ),
    );
  }
}

/// 设置行尾：二次页普通右箭头；弹出式菜单纯文字显示现在
/// 选择 + 下箭头，不用按钮胶囊（用户定版；按钮胶囊只留
/// 小菜单 GlassMenuButton/GlassPillButton）。
class GlassChevron extends StatelessWidget {
  const GlassChevron({super.key, this.label});
  final String? label;
  @override
  Widget build(BuildContext context) {
    if (label == null) {
      return const GlyphIcon(Glyphs.chevronForward, size: AppIconSize.sm);
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 200),
          child: Text(
            label!,
            maxLines: 6,
            style: AppTextStyle.subheadline
                .of(context)
                .copyWith(color: context.colorScheme.onSurfaceVariant),
          ),
        ),
        const SizedBox(width: AppSpace.xs),
        const GlyphIcon(Glyphs.chevronDown, size: AppIconSize.sm),
      ],
    );
  }
}

class _GlassPill extends StatelessWidget {
  const _GlassPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 200),
            child: Text(
              label,
              maxLines: 3,
              style: AppTextStyle.subheadline.of(context),
            ),
          ),
          const SizedBox(width: AppSpace.xs),
          const GlyphIcon(Glyphs.chevronForward, size: AppIconSize.sm),
        ],
      ),
    );
    if (!context.glassEnabled(GlassLayer.floating)) {
      return DecoratedBox(
        decoration: ShapeDecoration(
          color: scheme.surfaceContainerHighest,
          shape: AppShape.full,
        ),
        child: content,
      );
    }
    return LiquidGlass(style: LiquidGlassStyle.regular(scheme), child: content);
  }
}

/// 图标加载占位：库内 SkeletonPill 脉冲微光（减动画时自动静止），
/// 固定尺寸，图标到达不重排列表。
Widget _iconSkeleton(double size) => SkeletonPill(width: size, height: size);

/// 图标淡入：加载完成 220ms 淡入，只换图标位不整行刷新；
/// 缓存命中时首帧即图片，AnimatedSwitcher 不播动画不闪烁。
/// 滚动中到达的头像不播淡入：逐卡 220ms 动画层是滚动
/// 掉帧源之一，停稳/静止到达才淡入，观感保留。
Widget _maybeFade(Widget child) =>
    appScrolling.value ? child : _iconFade(child);

Widget _iconFade(Widget child) => AnimatedSwitcher(
  duration: const Duration(milliseconds: 220),
  switchInCurve: Curves.easeOut,
  switchOutCurve: Curves.easeIn,
  transitionBuilder: (child, animation) =>
      FadeTransition(opacity: animation, child: child),
  child: child,
);

/// 头像：固定尺寸占位 + 下采样解码，滚动不抖。
/// 主要界面（cacheable）头像落盘缓存：先显示旧头像，联网后台刷新；
/// 次要界面不写入缓存，只读已有旧图。加载中骨架微光，完成后淡入。
class Avatar extends StatefulWidget {
  const Avatar({
    super.key,
    required this.url,
    this.size = AppAvatarSize.list,
    this.radius = AppCorner.md,
    this.fallbackGlyph = AppGlyphs.compass,
    this.cacheable = false,
    this.showFrame = true,
  });

  final String url;
  final double size;
  final double radius;

  /// 空头像/加载失败占位图标（个人头像传 person，仓库头像默认 compass）。
  final Glyph fallbackGlyph;

  /// 主要界面传 true：头像进磁盘缓存，慢网/断网先显示旧的。
  final bool cacheable;
  final bool showFrame;

  @override
  State<Avatar> createState() => _AvatarState();
}

class _AvatarState extends State<Avatar> {
  Uint8List? _bytes;
  bool _failed = false;

  /// 真图字节解码失败（截断等）：落 glyph 占位，
  /// 与加载失败同口径；errorBuilder 内不能 setState，
  /// 经 post-frame 回写。
  bool _decodeFailed = false;

  /// 加载代次：url/尺寸变化即递增，旧尺寸/旧 url 的
  /// 迟到结果据此丢弃，不覆盖新尺寸请求的结果
  /// （尺寸竞态：小图迟到盖大图、旧失败误标新图）。
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    // 同步内存命中首帧即真图，跨页面/滚动重建不闪占位。
    _bytes = AvatarDiskCache.instance.memoryHit(
      widget.url,
      displaySize: widget.size,
    );
    _load();
  }

  @override
  void didUpdateWidget(Avatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _bytes = null;
      _failed = false;
      _decodeFailed = false;
      _load();
    } else if (oldWidget.size != widget.size) {
      // 尺寸变：先作废旧尺寸在途加载；尚无图时按新
      // 显示尺寸请求，不拉错档。已有图保留显示，旧
      // 尺寸刷新迟到也不再覆盖。
      _loadGeneration++;
      if (_bytes == null) {
        _failed = false;
        _load();
      }
    }
  }

  Future<void> _load() async {
    final url = widget.url;
    final size = widget.size;
    final generation = ++_loadGeneration;
    bool stale() =>
        !mounted ||
        generation != _loadGeneration ||
        widget.url != url ||
        widget.size != size;
    if (url.isEmpty) return;
    try {
      final cache = AvatarDiskCache.instance;
      // 内存/磁盘旧头像先上屏，不等网络。
      final memory = cache.memoryHit(url, displaySize: size);
      if (memory != null) {
        _bytes = memory;
      } else {
        final disk = await cache.readDisk(url, displaySize: size);
        if (stale()) return;
        if (disk != null) setState(() => _bytes = disk);
      }
      // 已有图（内存/磁盘命中）不再联网刷新：跨页面与
      // 滚动重建零请求，头像变更靠缓存淘汰/清缓存更新。
      if (_bytes != null) return;
      // 滚动中短暂 defer 新头像联网（上限 600ms 不饿死
      // 加载，用户反馈头像不加载后收紧）；缓存首帧即图。
      if (appScrolling.value) {
        await waitScrollSettled(
          maxWait: const Duration(milliseconds: 600),
          settle: Duration.zero,
        );
        if (stale() || _bytes != null) return;
      }
      final fresh = await cache.fetch(
        url,
        store: widget.cacheable || _bytes != null,
        displaySize: size,
      );
      if (stale()) return;
      if (fresh != null) {
        if (!identical(fresh, _bytes)) setState(() => _bytes = fresh);
      } else if (_bytes == null) {
        setState(() => _failed = true);
      }
    } catch (_) {
      // 读盘/联网任意异常都结束等待：无旧图落 glyph 占位（_failed），有旧图保留旧图，不永久 loading。
      if (!stale() && _bytes == null) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final size = widget.size;
    // 假头像占位已去掉（用户定版）：加载中骨架、失败/空
    // 地址 glyph，真头像正常联网加载显示。
    final fallback = GlassSurface(
      key: const ValueKey('fallback'),
      layer: GlassLayer.decorative,
      width: size,
      height: size,
      radius: widget.radius,
      color: scheme.surfaceContainerHighest,
      child: Center(
        child: GlyphIcon(
          widget.fallbackGlyph,
          size: size > AppAvatarSize.list ? AppIconSize.hero : AppIconSize.md,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
    final frameColor = iconFrameColor == 0
        ? scheme.primary
        : Color(iconFrameColor);
    final bytes = _bytes;
    // 原生 RSuperellipse 裁剪替代 ClipPath+ShapeBorderClipper：
    // 逐头像少一层路径裁剪开销，圆角口径不变。
    final inner = ClipRSuperellipse(
      borderRadius: BorderRadius.circular(widget.radius),
      child: SizedBox(
        width: size,
        height: size,
        child: widget.url.isEmpty || _failed || _decodeFailed
            ? fallback
            : bytes == null
            ? KeyedSubtree(
                key: const ValueKey('loading'),
                child: _iconSkeleton(size),
              )
            : _maybeFade(
                Image.memory(
                  key: const ValueKey('image'),
                  bytes,
                  width: size,
                  height: size,
                  fit: BoxFit.cover,
                  // 解码尺寸按显示尺寸×像素比（封顶 2 与取图档位同口径，
                  // 低分屏不白解码、高分屏不糊）；宽高同封顶，
                  // 非正方原图也不整幅解码。
                  cacheWidth:
                      (size *
                              MediaQuery.devicePixelRatioOf(context)
                                  .clamp(1.0, unifiedDecodeDprCap))
                          .round(),
                  cacheHeight:
                      (size *
                              MediaQuery.devicePixelRatioOf(context)
                                  .clamp(1.0, unifiedDecodeDprCap))
                          .round(),
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) {
                    if (!_decodeFailed) {
                      final failedUrl = widget.url;
                      final failedBytes = bytes;
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        // 旧图回调不误伤已换的新头像。
                        if (mounted &&
                            !_decodeFailed &&
                            widget.url == failedUrl &&
                            identical(_bytes, failedBytes)) {
                          setState(() => _decodeFailed = true);
                        }
                      });
                    }
                    return fallback;
                  },
                ),
              ),
      ),
    );
    if (iconFrameMode == 0 || !widget.showFrame) return inner;
    return CustomPaint(
      foregroundPainter: _DashedBorderPainter(
        color: frameColor,
        radius: widget.radius,
        width: iconFrameWidth,
      ),
      child: inner,
    );
  }
}

/// 虚线边框（开发者头像标识，与应用图标实线框区分）。
class _DashedBorderPainter extends CustomPainter {
  _DashedBorderPainter({
    required this.color,
    required this.radius,
    this.width = 1.8,
  });

  final Color color;
  final double radius;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    // 内缩半个线宽：虚线完整落在头像 bounds 内，不被裁切也不外扩显粗。
    final inset = width / 2;
    // 嵌套同心：内缩 inset，内圆角 = max(0, 外圆角 − inset)，
    // 且与头像裁剪同为 superellipse。
    final path = AppShape.all((radius - inset).clamp(0, radius)).getOuterPath(
      Rect.fromLTWH(inset, inset, size.width - width, size.height - width),
    );
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        // 虚线段拉长、间隔收紧，观感更细更整齐（原 7/3 显碎显重）。
        final end = distance + 9;
        canvas.drawPath(
          metric.extractPath(distance, end.clamp(0, metric.length)),
          paint,
        );
        distance = end + 4;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorderPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.radius != radius ||
      oldDelegate.width != width;
}

/// 已装应用图标（原生 PNG，固定占位）。缓存命中同步显示不闪；
/// 未命中骨架微光，拿到后淡入。Future 只在 initState/包名变化时建，
/// 不在 build 里反复建 Future 重复 IPC。
class AppIcon extends StatefulWidget {
  const AppIcon({
    super.key,
    required this.packageName,
    this.size = AppListMetrics.leadingSlot,
  });

  final String packageName;
  final double size;

  @override
  State<AppIcon> createState() => _AppIconState();
}

class _AppIconState extends State<AppIcon> {
  Future<Uint8List?>? _future;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(AppIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.packageName != widget.packageName) _load();
  }

  void _load() {
    final (cached, _) = PlatformBridge.instance.cachedAppIcon(
      widget.packageName,
    );
    _future = cached
        ? null
        : PlatformBridge.instance.appIcon(widget.packageName);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final size = widget.size;
    Widget fallback() => GlassSurface(
      key: const ValueKey('fallback'),
      layer: GlassLayer.decorative,
      width: size,
      height: size,
      // 与外层同心：内边距 0，内圆角 = 外圆角 md。
      radius: AppCorner.md,
      color: scheme.surfaceContainerHighest,
      child: Center(
        child: GlyphIcon(
          AppGlyphs.phone,
          size: size >= 48 ? AppIconSize.lg : AppIconSize.md,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
    Widget image(Uint8List bytes) => Image.memory(
      key: const ValueKey('image'),
      bytes,
      width: size,
      height: size,
      fit: BoxFit.cover,
      // 原生图标可能是大图：按显示尺寸×像素比解码，
      // 不全尺寸解码占内存（beta26 图标第一批）。
      cacheWidth:
          (size *
                  MediaQuery.devicePixelRatioOf(context)
                      .clamp(1.0, unifiedDecodeDprCap))
              .round(),
      gaplessPlayback: true,
    );
    final (cached, cachedBytes) = PlatformBridge.instance.cachedAppIcon(
      widget.packageName,
    );
    return Container(
      decoration: ShapeDecoration(
        shape: AppShape.md.copyWith(
          side: iconFrameMode == 0
              ? BorderSide.none
              : BorderSide(
                  color: iconFrameColor == 0
                      ? scheme.onSurface.withValues(alpha: 0.85)
                      : Color(iconFrameColor),
                  width: iconFrameWidth,
                ),
        ),
      ),
      child: ClipPath(
        // 嵌套同心：内边距 0，内圆角 = 外圆角 md。
        clipper: const ShapeBorderClipper(shape: AppShape.md),
        child: SizedBox(
          width: size,
          height: size,
          child: cached
              ? (cachedBytes == null ? fallback() : image(cachedBytes))
              : FutureBuilder<Uint8List?>(
                  future: _future,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done) {
                      return _iconFade(
                        KeyedSubtree(
                          key: const ValueKey('loading'),
                          child: _iconSkeleton(size),
                        ),
                      );
                    }
                    if (snapshot.hasError) return _iconFade(fallback());
                    final bytes = snapshot.data;
                    return _iconFade(bytes == null ? fallback() : image(bytes));
                  },
                ),
        ),
      ),
    );
  }
}

/// 元信息小标签：库内 TonalChip 真接法（星数/语言/版本/状态）。
class MetaChip extends StatelessWidget {
  const MetaChip({super.key, required this.label, this.emphasized = false});

  final String label;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    // 不限宽：长标签在 Wrap 里整块换行显示全，不省略。
    return TonalChip(
      label: label,
      color: emphasized
          ? scheme.primary.withValues(alpha: 0.16)
          : scheme.surfaceContainerHighest,
      foregroundColor: emphasized ? scheme.primary : scheme.onSurfaceVariant,
    );
  }
}

/// 分区标题：大标题 + 可选副标题/尾部动作，全软件统一层级。
class SectionTitle extends StatelessWidget {
  const SectionTitle({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppPageMetrics.horizontal,
        20,
        AppPageMetrics.horizontal,
        12,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: AppTextStyle.title3.of(context)),
                if (subtitle != null)
                  Text(
                    subtitle ?? '',
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// 自动翻译文本：enabled 且原文非目标语种时后台翻译、译文到达原地
/// 替换；失败保留原文不弹错（列表场景不刷屏）。手动翻译入口在
/// 详情页仍保留，可切回原文。
class AutoTranslatedText extends StatefulWidget {
  const AutoTranslatedText({
    super.key,
    required this.text,
    required this.enabled,
    this.style,
    this.maxLines,
    this.scope = 'cards',
  });
  final String text;
  final bool enabled;

  /// 活动作用域：顶栏按键只看 cards，标签看 topics，不串状态。
  final String scope;
  final TextStyle? style;
  final int? maxLines;
  @override
  State<AutoTranslatedText> createState() => _AutoTranslatedTextState();
}

class _AutoTranslatedTextState extends State<AutoTranslatedText> {
  String? _translated;
  String _forTarget = '';

  /// 翻译代次：文本/目标/开关任一变化都递增，在途旧译文回来时
  /// 代次不符直接丢弃。此前只比对 _forText/_forTarget 字段，而
  /// 新一轮会先改写这两个字段，旧语种译文反而能通过比对覆盖新译文；
  /// 关掉自动翻译后在途译文也会照样上屏。
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    Translator.instance.cardRetryRevision.addListener(_onRetry);
    _maybeTranslate();
  }

  @override
  void dispose() {
    Translator.instance.cardRetryRevision.removeListener(_onRetry);
    super.dispose();
  }

  /// 顶栏失败态点重试：只重译未译成的（已译/缓存命中不发请求）。
  void _onRetry() {
    if (widget.scope == 'cards' && widget.enabled && _translated == null) {
      _maybeTranslate();
    }
  }

  @override
  void didUpdateWidget(AutoTranslatedText old) {
    super.didUpdateWidget(old);
    // 界面语言/翻译目标变了（如切英文）：旧译文作废，按新目标重译，
    // 不能把中文译文留在英文界面里。
    if (old.text != widget.text ||
        old.enabled != widget.enabled ||
        _forTarget != Translator.instance.target) {
      _translated = null;
      _maybeTranslate();
    }
  }

  void _maybeTranslate() {
    final gen = ++_gen;
    final text = widget.text.trim();
    final target = Translator.instance.target;
    _forTarget = target;
    if (!widget.enabled || text.isEmpty || isMostlyTarget(text, target)) {
      return;
    }
    // 同步缓存命中首帧即译文，滚动重建不闪原文不重翻。
    final cached = Translator.instance.cachedSegment(text);
    if (cached != null) {
      _translated = cached.text;
      Translator.instance.cardRetryRevision.removeListener(_onRetry);
      return;
    }
    // 帧率优先：滚动中新进屏卡片的未缓存翻译等停稳再入队，
    // 不在滑动中逐卡发批请求+回填重排；预翻译缓存命中不受影响。
    () async {
      if (widget.scope == 'cards' && appScrolling.value) {
        await waitScrollSettled();
        if (!mounted || gen != _gen || !widget.enabled) return;
        final hit = Translator.instance.cachedSegment(text);
        if (hit != null) {
          setState(() => _translated = hit.text);
          Translator.instance.cardRetryRevision.removeListener(_onRetry);
          return;
        }
      }
      try {
        final r = await Translator.instance.translate(
          text,
          scope: widget.scope,
          batchable: true,
          priority: 1,
        );
        if (mounted && gen == _gen && widget.enabled) {
          setState(() => _translated = r.text);
          Translator.instance.cardRetryRevision.removeListener(_onRetry);
        }
      } catch (_) {} // 失败保留原文，按键留可重试态
    }();
  }

  @override
  Widget build(BuildContext context) => Text(
    // 开关关时即使旧译文还在也只显示原文（双保险，防竞态残留）。
    widget.enabled ? (_translated ?? widget.text) : widget.text,
    maxLines: widget.maxLines,
    softWrap: true,
    style: widget.style,
  );
}

/// 自动翻译标签（主题 Chip 等 label 为字符串的组件用）：builder
/// 收到当前显示文案（原文或译文），点击行为仍用原文。
class AutoTranslatedLabel extends StatefulWidget {
  const AutoTranslatedLabel({
    super.key,
    required this.text,
    required this.enabled,
    required this.builder,
    this.scope = 'topics',
  });
  final String text;
  final bool enabled;
  final String scope;
  final Widget Function(String label) builder;
  @override
  State<AutoTranslatedLabel> createState() => _AutoTranslatedLabelState();
}

class _AutoTranslatedLabelState extends State<AutoTranslatedLabel> {
  String? _translated;
  String _forTarget = '';

  /// 翻译代次，同 AutoTranslatedText：变化即作废在途旧译文。
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    _maybeTranslate();
  }

  @override
  void didUpdateWidget(AutoTranslatedLabel old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text ||
        old.enabled != widget.enabled ||
        _forTarget != Translator.instance.target) {
      _translated = null;
      _maybeTranslate();
    }
  }

  void _maybeTranslate() {
    final gen = ++_gen;
    final text = widget.text.trim();
    final target = Translator.instance.target;
    _forTarget = target;
    if (widget.enabled && text.isNotEmpty && !isMostlyTarget(text, target)) {
      final cached = Translator.instance.cachedSegment(text);
      if (cached != null) {
        _translated = cached.text;
        return;
      }
      Translator.instance
          .translate(text, scope: widget.scope, batchable: true, priority: 1)
          .then((r) {
            if (mounted && gen == _gen && widget.enabled) {
              setState(() => _translated = r.text);
            }
          })
          .catchError((_) {});
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(
    widget.enabled ? (_translated ?? widget.text) : widget.text,
  );
}

/// 仓库卡片（3.2 卡片流）：大头像 + 名称/作者 + 简介两行 + 元信息标签行。
/// 用库内 Card 按压面，列表项不做玻璃采样（流畅硬指标）。
/// 并排显示配对行数（一行两个，奇数末行留空位）。
int repoPairRowCount(int itemCount, [int columns = 2]) =>
    (itemCount + columns - 1) ~/ columns;

int gridColumnsFor(double width, {int setting = 0, bool landscape = false}) {
  if (setting > 0) return setting.clamp(1, 8);
  return (width / 190).floor().clamp(2, 8);
}

/// 横屏侧边栏展开宽（组件库 NavigationSidebar 写死
/// 220，收起 48）；列数按展开宽预留，收起时卡更宽
/// 不挤压（首页旧口径，批D推广到搜索/收藏统一）。
const double kSidebarReserveWidth = 220;

/// 全页统一列数入口（批D）：首页/搜索/收藏都走此
/// 函数，不再各算各的（旧：首页扣 220、搜索全屏宽
/// ×0.6 不扣栏、收藏全宽不扣栏）。内容宽 =
/// （屏宽 − 横屏侧栏预留）× 本页占宽比（整页 1、
/// 横屏两页右页 0.6，与 TwoPaneSyncRow 4:6 一致）；
/// 手动列数 setting>0 原样保留。
int gridColumnsForPane({
  required double screenWidth,
  required double screenHeight,
  int setting = 0,
  double paneFraction = 1,
  bool sidebarReserve = false,
}) {
  final landscape = screenWidth > screenHeight;
  final contentWidth =
      (screenWidth - (landscape && sidebarReserve ? kSidebarReserveWidth : 0)) *
      paneFraction;
  return gridColumnsFor(contentWidth, setting: setting, landscape: landscape);
}

/// [gridColumnsForPane] 的 context 版：屏尺寸与横屏
/// 两页判定只读一次，调用方只报占宽与侧栏预留。
int gridColumnsForPage(
  BuildContext context, {
  required int setting,
  double paneFraction = 1,
  bool sidebarReserve = false,
}) {
  final size = MediaQuery.sizeOf(context);
  return gridColumnsForPane(
    screenWidth: size.width,
    screenHeight: size.height,
    setting: setting,
    paneFraction: paneFraction,
    sidebarReserve: sidebarReserve,
  );
}

/// 并排显示一行：左右两张卡等宽，懒构建由外层列表 builder
/// 按行调用，不一次性建全部卡片；行高取较高一卡，大字号/
/// 窄屏文本省略不溢出。
Widget repoPairRow({
  required int rowIndex,
  required int itemCount,
  required Widget Function(int index) itemBuilder,
  int columns = 2,
}) {
  final start = rowIndex * columns;
  return Padding(
    padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < columns; i++) ...[
          if (i > 0) const SizedBox(width: AppSpace.xs),
          Expanded(
            child: start + i < itemCount
                ? itemBuilder(start + i)
                : const SizedBox(),
          ),
        ],
      ],
    ),
  );
}

/// 瀑布流多列（根治双列行对齐留白）：每列独立
/// SliverList 懒构建，矮卡下方直接接下一张，不再被
/// 同行高卡撑出大块空白；条目按列轮转分配保持大致
/// 阅读序。单列退普通 SliverList。
Widget repoMasonrySliver({
  required int itemCount,
  required int columns,
  required Widget Function(int index) itemBuilder,
}) {
  if (columns <= 1) {
    return SliverList.builder(
      itemCount: itemCount,
      itemBuilder: (context, i) => itemBuilder(i),
    );
  }
  return SliverPadding(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    sliver: SliverCrossAxisGroup(
      slivers: [
        for (var col = 0; col < columns; col++)
          SliverCrossAxisExpanded(
            flex: 1,
            sliver: SliverPadding(
              padding: EdgeInsets.only(left: col == 0 ? 0 : AppSpace.xs),
              sliver: SliverList.builder(
                itemCount: itemCount <= col
                    ? 0
                    : (itemCount - col + columns - 1) ~/ columns,
                itemBuilder: (context, row) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: itemBuilder(col + row * columns),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

/// RepoRow 已装门控：监听全局已装修订，但仅本卡签名
/// 变化才 setState 重建；其余卡片零重建。
class _RepoRowGate extends StatefulWidget {
  const _RepoRowGate({required this.row, required this.state});
  final RepoRow row;
  final AppState state;
  @override
  State<_RepoRowGate> createState() => _RepoRowGateState();
}

class _RepoRowGateState extends State<_RepoRowGate> {
  late String _signature;

  @override
  void initState() {
    super.initState();
    _signature = widget.row._installedSignature(widget.state);
    widget.state.installedRevision.addListener(_onRevision);
  }

  @override
  void didUpdateWidget(_RepoRowGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      oldWidget.state.installedRevision.removeListener(_onRevision);
      widget.state.installedRevision.addListener(_onRevision);
    }
    _signature = widget.row._installedSignature(widget.state);
  }

  @override
  void dispose() {
    widget.state.installedRevision.removeListener(_onRevision);
    super.dispose();
  }

  void _onRevision() {
    final next = widget.row._installedSignature(widget.state);
    if (next != _signature && mounted) {
      setState(() => _signature = next);
    }
  }

  @override
  Widget build(BuildContext context) =>
      widget.row._buildRow(context, widget.state);
}

class RepoRow extends StatelessWidget {
  const RepoRow({
    super.key,
    required this.repo,
    required this.onPressed,
    this.state,
    this.showMetaAlways = false,
    this.compact = false,
  });

  final Repo repo;
  final VoidCallback onPressed;

  /// 传入时卡片右下显示下载按钮（自动挑包下载安装，不进仓库页）。
  final AppState? state;

  /// 分支/主仓等列表：星标/派生/下载量即使为 0 也显示，
  /// 与主页卡片同一套元信息，不因数据为零整行消失。
  final bool showMetaAlways;

  /// 并排显示双列卡：头像与名称同行、简介/元信息/下载按钮
  /// 全宽排在下方，半宽下信息与操作入口不挤压。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final st = state;
    if (st == null) return RepaintBoundary(child: _buildRow(context, null));
    // 已装关联门控：只在本卡已装签名（包名/版本/有新版）
    // 真变化时重建。旧实现每卡监听全局修订号，任意关联
    // 变化整屏+缓存区卡片全量重建，是主页掉帧源之一。
    // RepaintBoundary 隔离每卡绘制：滚动/译文到达/头像淡入
    // 只重绘本卡，不连带整屏重绘。
    return RepaintBoundary(
      child: _RepoRowGate(row: this, state: st),
    );
  }

  /// 本卡已装签名：门控比对用，签名不变不重建整卡。
  String _installedSignature(AppState st) {
    final installed = st.linkedAppForRepo(repo.fullName);
    if (installed == null) return '';
    final hasUpdate =
        st.updateCache[installed.packageName]?.verdict == VersionVerdict.newer;
    return '${installed.packageName}|${installed.versionName}|$hasUpdate';
  }

  Widget _buildRow(BuildContext context, AppState? state) {
    final scheme = context.colorScheme;
    // 已安装显示（lhj 2026-12-25）：首页/搜索/收藏/相关等所有
    // RepoRow 列表统一标记，口径与应用库关联一致。
    final installed = state?.linkedAppForRepo(repo.fullName);
    final hasUpdate =
        installed != null &&
        state?.updateCache[installed.packageName]?.verdict ==
            VersionVerdict.newer;
    // 内容层卡片面：仅 G3 全局实验档玻璃（上限/滚动护栏在
    // GlassSurface 内），G0-G2 实色与原来一致、列表零 pane。
    final globalGlass = context.glassTier >= glassTierGlobal;
    // 单层卡面：G0-G2 只 Card 自身填充（旧实现外层
    // GlassSurface 实色+Card 填充双层圆角面 overdraw，
    // 逐卡多一层绘制）；仅 G3 才套 GlassSurface pane。
    final card = Card(
      // G3 时卡面由外层 pane/实色承担，Card 自身透明不双层。
      fill: globalGlass ? const Color(0x00000000) : null,
      padding: const EdgeInsets.all(12),
      onPressed: () {
        tapHaptic();
        onPressed();
      },
      child: compact
          ? _compactContent(context, state, installed, hasUpdate)
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Avatar(
                  url: repo.ownerAvatar,
                  size: AppAvatarSize.list,
                  radius: AppCorner.md,
                  cacheable: true,
                ),
                const SizedBox(width: AppListMetrics.leadingGap),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              repo.repoName,
                              maxLines: 3,
                              style: AppTextStyle.headline.of(context),
                            ),
                          ),
                          const GlyphIcon(
                            Glyphs.chevronForward,
                            size: AppIconSize.sm,
                          ),
                        ],
                      ),
                      Text(
                        repo.fullName,
                        maxLines: 3,
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.primary),
                      ),
                      if (repo.description.isNotEmpty) ...[
                        const SizedBox(height: AppSpace.xs),
                        AutoTranslatedText(
                          text: repo.description,
                          enabled:
                              (state?.settings.autoTranslate ?? true) &&
                              (state?.settings.autoTranslateCards ?? true) &&
                              // 顶栏翻译按钮默认关：关时卡片显示原文，
                              // 点按钮开启后才译（状态持久化）。
                              (state?.settings.tabBarTranslate ?? false),
                          maxLines: 5,
                          style: AppTextStyle.subheadline
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                      const SizedBox(height: AppSpace.sm),
                      // 元数据优先级：星标/下载量最前完整显示，版本号/语言
                      // 限宽省略排后，长标签不再把下载量顶到下一行/挤掉。
                      Wrap(
                        spacing: AppSpace.sm,
                        runSpacing: AppSpace.sm,
                        children: [
                          if (installed != null)
                            MetaChip(
                              label: hasUpdate
                                  ? tr(
                                      '✓ 已安装 ${installed.versionName} · 有新版',
                                      '✓ Installed ${installed.versionName} · Update available',
                                    )
                                  : tr(
                                      '✓ 已安装 ${installed.versionName}',
                                      '✓ Installed ${installed.versionName}',
                                    ),
                              emphasized: true,
                            ),
                          if (repo.stars > 0 || showMetaAlways)
                            MetaChip(label: '★ ${formatCount(repo.stars)}'),
                          if (showMetaAlways)
                            MetaChip(label: '⑂ ${formatCount(repo.forks)}'),
                          if (repo.downloadCount > 0 || showMetaAlways)
                            MetaChip(
                              label: '↓ ${formatCount(repo.downloadCount)}',
                            ),
                          if (repo.latestTag.isNotEmpty)
                            MetaChip(label: repo.latestTag, emphasized: true),
                          if (repo.language.isNotEmpty)
                            MetaChip(label: repo.language),
                        ],
                      ),
                      if (state != null) ...[
                        const SizedBox(height: AppSpace.sm),
                        Align(
                          alignment: Alignment.centerRight,
                          child: installed != null && !hasUpdate
                              ? _CardOpenButton(app: installed)
                              : _CardDownloadButton(
                                  repo: repo,
                                  state: state,
                                  isUpdate: hasUpdate,
                                  label: hasUpdate ? tr('更新', 'Update') : null,
                                ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
    );
    final padded = Padding(
      padding: compact
          ? EdgeInsets.zero
          : EdgeInsets.fromLTRB(
              AppPageMetrics.horizontal,
              4,
              AppPageMetrics.horizontal,
              4,
            ),
      child: globalGlass
          ? GlassSurface(
              radius: AppCorner.md,
              color: scheme.surfaceContainer,
              child: card,
            )
          : card,
    );
    // Windows 右键菜单（prism PopupMenu 现成件锚定指针）。
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapDown: (d) =>
          _showContextMenu(context, state, d.globalPosition),
      child: padded,
    );
  }

  void _showContextMenu(BuildContext context, AppState? state, Offset pos) {
    final url = repo.htmlUrl.isNotEmpty
        ? repo.htmlUrl
        : 'https://github.com/${repo.fullName}';
    Navigator.of(context).push<void>(
      AnchoredPopupRoute<void>(
        barrierLabel: repo.fullName,
        placement: PopupPlacement.belowPoint,
        anchorOf: () => pos & Size.zero,
        builder: (ctx) => PopupMenu(
          items: [
            PopupMenuItem(
              label: tr('打开详情', 'Open details'),
              onPressed: onPressed,
            ),
            if (state != null)
              PopupMenuItem(
                label: state.isFavorite(repo.fullName)
                    ? tr('取消收藏', 'Remove favorite')
                    : tr('收藏', 'Favorite'),
                onPressed: () => state.toggleFavorite(repo),
              ),
            PopupMenuItem(
              label: tr('复制仓库链接', 'Copy repository link'),
              onPressed: () => PlatformBridge.instance.shareText(url),
            ),
            if (state != null)
              PopupMenuItem(
                label: state.isLiked(repo.fullName)
                    ? tr('取消点赞', 'Unlike')
                    : tr('点赞', 'Like'),
                onPressed: () => state.toggleLike(repo),
              ),
            PopupMenuItem(
              label: tr('复制仓库名', 'Copy repository name'),
              onPressed: () => PlatformBridge.instance.shareText(repo.fullName),
            ),
            PopupMenuItem(
              label: tr('在浏览器打开', 'Open in browser'),
              onPressed: () => PlatformBridge.instance.openUrl(url),
            ),
          ],
        ),
      ),
    );
  }

  /// 双列紧凑卡内容：头像+名称一行，简介三行截断，元信息
  /// Wrap 换行，下载/打开按钮全宽保留可点；点卡进详情不变。
  Widget _compactContent(
    BuildContext context,
    AppState? state,
    InstalledApp? installed,
    bool hasUpdate,
  ) {
    final scheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Avatar(
              url: repo.ownerAvatar,
              size: AppAvatarSize.list,
              radius: AppCorner.md,
              cacheable: true,
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    repo.repoName,
                    maxLines: 3,
                    style: AppTextStyle.headline.of(context),
                  ),
                  Text(
                    repo.fullName,
                    maxLines: 3,
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: scheme.primary),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (repo.description.isNotEmpty) ...[
          const SizedBox(height: AppSpace.sm),
          AutoTranslatedText(
            text: repo.description,
            enabled:
                (state?.settings.autoTranslate ?? true) &&
                (state?.settings.autoTranslateCards ?? true) &&
                (state?.settings.tabBarTranslate ?? false),
            maxLines: 6,
            style: AppTextStyle.subheadline
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
        const SizedBox(height: AppSpace.sm),
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          children: [
            if (installed != null)
              MetaChip(
                label: hasUpdate
                    ? tr(
                        '✓ 已安装 ${installed.versionName} · 有新版',
                        '✓ Installed ${installed.versionName} · Update available',
                      )
                    : tr(
                        '✓ 已安装 ${installed.versionName}',
                        '✓ Installed ${installed.versionName}',
                      ),
                emphasized: true,
              ),
            if (repo.stars > 0 || showMetaAlways)
              MetaChip(label: '★ ${formatCount(repo.stars)}'),
            if (showMetaAlways) MetaChip(label: '⑂ ${formatCount(repo.forks)}'),
            if (repo.downloadCount > 0 || showMetaAlways)
              MetaChip(label: '↓ ${formatCount(repo.downloadCount)}'),
            if (repo.latestTag.isNotEmpty)
              MetaChip(label: repo.latestTag, emphasized: true),
            if (repo.language.isNotEmpty) MetaChip(label: repo.language),
          ],
        ),
        if (state != null) ...[
          const SizedBox(height: AppSpace.sm),
          Align(
            alignment: Alignment.centerRight,
            child: installed != null && !hasUpdate
                ? _CardOpenButton(app: installed)
                : _CardDownloadButton(
                    repo: repo,
                    state: state,
                    isUpdate: hasUpdate,
                    label: hasUpdate ? tr('更新', 'Update') : null,
                  ),
          ),
        ],
      ],
    );
  }
}

/// 卡内按钮面（下载/已安装打开同口径，修旧全局档一玻璃
/// 一实色）：独立控件层 G2 起玻璃，G0/G1 实色，G3 卡面
/// 玻璃时深度抑制实色。
Widget _cardButtonSurface(BuildContext context, Widget child) {
  final scheme = context.colorScheme;
  final content = Container(
    constraints: const BoxConstraints(minHeight: 44),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    child: child,
  );
  // 列表内重复出现的按钮不玻璃（逐卡 pane 是滚动掉帧源），
  // 恒实色 tonal；独立控件玻璃口径不变。
  return DecoratedBox(
    decoration: ShapeDecoration(
      color: scheme.primary.withValues(alpha: 0.16),
      shape: AppShape.lg,
    ),
    child: content,
  );
}

/// 卡片已安装按钮：点按直接打开已装应用（与详情页已安装·打开同口径）。
class _CardOpenButton extends StatelessWidget {
  const _CardOpenButton({required this.app});
  final InstalledApp app;
  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Semantics(
      button: true,
      label: tr('已安装，打开 ${app.label}', 'Installed, open ${app.label}'),
      onTap: () => _open(context),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _open(context),
        child: _cardButtonSurface(
          context,
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              GlyphIcon(
                Glyphs.check,
                size: AppIconSize.sm,
                color: scheme.primary,
              ),
              const SizedBox(width: AppSpace.sm),
              Text(
                tr('已安装 · 打开', 'Installed · Open'),
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.primary),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context) async {
    tapHaptic();
    final ok = await PlatformBridge.instance.openApp(app.packageName);
    if (!ok && context.mounted) {
      showBanner(
        context,
        tr(
          '打开失败，应用可能没有启动入口',
          'Failed to open, the application may not have a startup entry',
        ),
        error: true,
      );
    }
  }
}

/// 卡片/刷项目共用真下载（1.8.0.19）：挑最新稳定版目标
/// 系统包走 downloadAsset 全链路（复用已下载、镜像重试、
/// 非安卓只下载）。同仓库在途防重复发起。
final _latestDownloadInFlight = <String>{};

Future<void> downloadLatestRepoAsset(
  BuildContext context,
  AppState state,
  Repo repo, {
  bool isUpdate = false,
  String line = 'auto',
}) async {
  final key = repo.fullName.toLowerCase();
  if (!_latestDownloadInFlight.add(key)) return;
  tapHaptic();
  try {
    final releases = await Api.instance.releases(repo.owner, repo.repoName);
    final stable = releases.where((r) => !r.prerelease).toList();
    // 与应用库检查同口径取最高正式版，不假设列表顺序
    // （维护版排在新版前时不误下旧版触发降级停装）。
    stable.sort((a, b) {
      final cmp = compareVersionTags(a.tag, b.tag);
      if (cmp == null) {
        return compareVersionTags(a.tag, a.tag) == null ? 1 : -1;
      }
      return -cmp;
    });
    // 更新动作始终挑 APK 真更新，不被所选下载包系统污染；
    // 非安卓下载只走「下载」按钮（未装/无更新时，P1-2）。
    final platform = cardDownloadPlan(
      hasUpdate: isUpdate,
      selectedPlatform: state.settings.downloadPlatform,
      hostIsWindows: Platform.isWindows,
    ).platform;
    // 卡片下载与详情页同口径：优先带目标系统包的最新稳定版。
    final stableWithPackage = stable
        .where((r) => platformAssets(r.assets, platform).isNotEmpty)
        .toList();
    final latest = stableWithPackage.isNotEmpty
        ? stableWithPackage.first
        : stable.isNotEmpty
        ? stable.first
        : (releases.isEmpty ? null : releases.first);
    if (latest == null) {
      throw ApiException(tr('该仓库暂无发布版', 'This repository has no releases yet'));
    }
    final pick = pickPlatformAsset(
      latest.assets,
      platform,
      state.settings.effectiveTargetArch,
      order: state.settings.pickOrder,
      identityHints: [repo.repoName],
    );
    final asset = pick.asset;
    if (asset == null) {
      throw ApiException(
        tr(
          '没有 ${platform.shortLabel} 包，进仓库页查看其他资产',
          'No ${platform.shortLabel} package; open the repository page for other assets',
        ),
      );
    }
    final reused = state.isDownloaded(asset);
    state.installNotice = null;
    final savedPath = await state.downloadAsset(
      asset,
      repoFullName: repo.fullName,
      tag: latest.tag,
      line: line,
      // 本机可装包（APK / Windows 资产）走安装链，
      // 其他系统包只下载保存，绝不走安装链路。
      autoInstall:
          (asset.isApk ||
              (Platform.isWindows && isWindowsInstallable(asset.name)))
          ? null
          : false,
      installMethod:
          (asset.isApk ||
              (Platform.isWindows && isWindowsInstallable(asset.name)))
          ? 'installer'
          : 'downloadOnly',
      // 卡片是自动挑最新版入口（找茬 P1-8）：已装更新
      // 时下载包不高于已装停装明示；未装时防线无-op。
      forUpdate: asset.isApk,
    );
    if (context.mounted &&
        state.installNotice == null &&
        (!asset.isApk || !state.settings.autoInstall)) {
      await showDownloadSavedDialog(
        context,
        state: state,
        fileName: asset.name,
        path: savedPath,
        canInstall:
            asset.isApk ||
            (Platform.isWindows && isWindowsInstallable(asset.name)),
      );
    } else if (context.mounted) {
      showBanner(
        context,
        state.installNotice ??
            (!asset.isApk
                ? tr(
                    '${platform.shortLabel} 包下载完成，已保存到下载目录',
                    '${platform.shortLabel} package downloaded to Downloads',
                  )
                : !state.settings.autoInstall
                ? tr(
                    '下载完成，自动安装已关，手动安装即可',
                    'Download complete. Auto-install is off; install it manually.',
                  )
                : reused
                ? tr(
                    '已下载包直接复用，已拉起安装',
                    'Reusing the downloaded package; installation started.',
                  )
                : tr(
                    '下载完成，已拉起安装，装好后自动收录到应用库',
                    'Download complete; installation started. It will appear in your library once installed.',
                  )),
      );
    }
  } on ApiException catch (e) {
    if (!context.mounted) return;
    final canMirrorRetry =
        e.connectionFailure && line == 'auto' && !state.settings.mirrorEnabled;
    showBanner(
      context,
      e.message,
      error: true,
      actionLabel: canMirrorRetry ? tr('镜像重试', 'Retry via mirror') : null,
      onAction: canMirrorRetry
          ? () => downloadLatestRepoAsset(
              context,
              state,
              repo,
              isUpdate: isUpdate,
              line: 'mirror',
            )
          : null,
    );
  } catch (_) {
    if (!context.mounted) return;
    showBanner(
      context,
      tr('下载失败，请稍后重试', 'Download failed, please try again later'),
      error: true,
    );
  } finally {
    _latestDownloadInFlight.remove(key);
  }
}

/// 卡片下载按钮：与卡片点击区域分离防误触，走自动挑包下载安装链路
/// （进度条全局显示、已下载复用、装好自动收录应用库）。
/// [isUpdate] 为真时按钮标「更新」，动作始终挑 Android APK
/// 真更新本机应用，不跟随下载包系统设置下桌面包（找茬 P1-2）；
/// 为假时是「下载」，才按所选系统挑包、非安卓仅下载保存。
class _CardDownloadButton extends StatefulWidget {
  const _CardDownloadButton({
    required this.repo,
    required this.state,
    this.isUpdate = false,
    this.label,
  });

  final Repo repo;
  final AppState state;
  final bool isUpdate;
  final String? label;

  @override
  State<_CardDownloadButton> createState() => _CardDownloadButtonState();
}

class _CardDownloadButtonState extends State<_CardDownloadButton> {
  bool _busy = false;

  /// 下载身份：只认自己仓库的下载任务（并行分槽查
  /// active 表，全局最新进度是别人的也不串）。其余按钮
  /// 不变下载中、不填进度。
  DownloadState? _mine(DownloadState dl) =>
      widget.state.downloadStateForRepo(widget.repo.fullName) ??
      (dl.running &&
              dl.repoFullName.toLowerCase() ==
                  widget.repo.fullName.toLowerCase()
          ? dl
          : null);

  bool _isMine(DownloadState dl) => _mine(dl) != null;

  @override
  void didUpdateWidget(_CardDownloadButton old) {
    super.didUpdateWidget(old);
    // 列表复用位置换了仓库：旧仓库 busy 不串到新卡。
    if (old.repo.fullName != widget.repo.fullName) _busy = false;
  }

  Future<void> _download({String line = 'auto'}) async {
    if (_busy) return;
    tapHaptic();
    setState(() => _busy = true);
    try {
      final releases = await Api.instance.releases(
        widget.repo.owner,
        widget.repo.repoName,
      );
      final stable = releases.where((r) => !r.prerelease).toList();
      // 与应用库检查同口径取最高正式版，不假设列表顺序
      // （维护版排在新版前时不误下旧版触发降级停装）。
      stable.sort((a, b) {
        final cmp = compareVersionTags(a.tag, b.tag);
        if (cmp == null) {
          return compareVersionTags(a.tag, a.tag) == null ? 1 : -1;
        }
        return -cmp;
      });
      // 更新动作始终挑 APK 真更新，不被所选下载包系统污染；
      // 非安卓下载只走「下载」按钮（未装/无更新时，P1-2）。
      final platform = cardDownloadPlan(
        hasUpdate: widget.isUpdate,
        selectedPlatform: widget.state.settings.downloadPlatform,
        hostIsWindows: Platform.isWindows,
      ).platform;
      // 卡片下载与详情页同口径：优先带目标系统包的最新稳定版。
      final stableWithPackage = stable
          .where((r) => platformAssets(r.assets, platform).isNotEmpty)
          .toList();
      final latest = stableWithPackage.isNotEmpty
          ? stableWithPackage.first
          : stable.isNotEmpty
          ? stable.first
          : (releases.isEmpty ? null : releases.first);
      if (latest == null) {
        throw ApiException(
          tr('该仓库暂无发布版', 'There is currently no Release in this repository'),
        );
      }
      final pick = pickPlatformAsset(
        latest.assets,
        platform,
        widget.state.settings.effectiveTargetArch,
        order: widget.state.settings.pickOrder,
        identityHints: [widget.repo.repoName],
      );
      final asset = pick.asset;
      if (asset == null) {
        throw ApiException(
          tr(
            '没有 ${platform.shortLabel} 包，进仓库页查看其他资产',
            'No ${platform.shortLabel} package; open the repository page for other assets',
          ),
        );
      }
      final reused = widget.state.isDownloaded(asset);
      widget.state.installNotice = null;
      final savedPath = await widget.state.downloadAsset(
        asset,
        repoFullName: widget.repo.fullName,
        tag: latest.tag,
        line: line,
        // 本机可装包（APK / Windows 资产）走安装链，
        // 其他系统包只下载保存。
        autoInstall:
            (asset.isApk ||
                (Platform.isWindows && isWindowsInstallable(asset.name)))
            ? null
            : false,
        installMethod:
            (asset.isApk ||
                (Platform.isWindows && isWindowsInstallable(asset.name)))
            ? 'installer'
            : 'downloadOnly',
        // 卡片是自动挑最新版入口（找茬 P1-8）：已装更新
        // 时下载包不高于已装停装明示；未装时防线无-op。
        forUpdate: asset.isApk,
      );
      if (mounted &&
          widget.state.installNotice == null &&
          (!asset.isApk || !widget.state.settings.autoInstall)) {
        await showDownloadSavedDialog(
          context,
          state: widget.state,
          fileName: asset.name,
          path: savedPath,
          canInstall:
              asset.isApk ||
              (Platform.isWindows && isWindowsInstallable(asset.name)),
        );
      } else if (mounted) {
        showBanner(
          context,
          widget.state.installNotice ??
              (!asset.isApk
                  ? tr(
                      '${platform.shortLabel} 包下载完成，已保存到下载目录',
                      '${platform.shortLabel} package downloaded to Downloads',
                    )
                  : !widget.state.settings.autoInstall
                  ? tr(
                      '下载完成，自动安装已关，手动安装即可',
                      'Download is complete, automatic installation is turned off, manual installation is enough',
                    )
                  : reused
                  ? tr(
                      '已下载包直接复用，已拉起安装',
                      'The downloaded package can be reused directly and the installation has been started.',
                    )
                  : tr(
                      '下载完成，已拉起安装，装好后自动收录到应用库',
                      'The download is completed, the installation has been started, and it will be automatically included in the library after installation.',
                    )),
        );
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      final canMirrorRetry =
          e.connectionFailure &&
          line == 'auto' &&
          !widget.state.settings.mirrorEnabled;
      showBanner(
        context,
        e.message,
        error: true,
        actionLabel: canMirrorRetry ? tr('镜像重试', 'Retry via mirror') : null,
        onAction: canMirrorRetry ? () => _download(line: 'mirror') : null,
      );
    } catch (_) {
      if (!mounted) return;
      showBanner(
        context,
        tr('下载失败，请稍后重试', 'Download failed, please try again later'),
        error: true,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return ValueListenableBuilder<DownloadState>(
      valueListenable: widget.state.download,
      builder: (context, dl, _) {
        final busy = _busy || _isMine(dl);
        return Semantics(
          button: true,
          enabled: !busy,
          label: busy
              ? widget.isUpdate
                    ? tr(
                        '正在更新 ${widget.repo.fullName}',
                        'Updating ${widget.repo.fullName}',
                      )
                    : tr(
                        '正在下载 ${widget.repo.fullName}',
                        'Downloading ${widget.repo.fullName}',
                      )
              : widget.isUpdate
              ? tr(
                  '更新 ${widget.repo.fullName}',
                  'Update ${widget.repo.fullName}',
                )
              : tr(
                  '下载 ${widget.repo.fullName}',
                  'Download ${widget.repo.fullName}',
                ),
          onTap: busy ? null : () => _download(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // busy（含别处发起的本仓库下载）时真禁用点按，
            // 不只靠 _busy 守卫（别处下载时 _busy 为假会重复发起）。
            onTap: busy ? null : () => _download(),
            child: _downloadSurface(
              context,
              Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  GlyphIcon(
                    AppGlyphs.download,
                    size: AppIconSize.sm,
                    color: scheme.onPrimary,
                  ),
                  const SizedBox(width: AppSpace.sm),
                  Text(
                    busy
                        ? widget.isUpdate
                              ? tr('更新中', 'Updating')
                              : tr('下载中', 'Downloading')
                        : (widget.label ?? tr('下载', 'Download')),
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: scheme.onPrimary),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 独立控件层：G2 起 primary 色调玻璃，G0/G1 实色 primary；
  /// G3 卡面玻璃时深度抑制内件实色（一面一 pane）。
  Widget _downloadSurface(BuildContext context, Widget child) {
    final scheme = context.colorScheme;
    final content = Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: child,
    );
    // 整个下载按钮变进度条：下载中按全局进度填充按钮底，
    // 文字显示百分比，各界面同一按钮同口径。
    return ValueListenableBuilder<DownloadState>(
      valueListenable: widget.state.download,
      builder: (context, dl, _) {
        final mineState = _mine(dl);
        final pct = mineState != null && mineState.total > 0
            ? (mineState.downloaded / mineState.total).clamp(0.0, 1.0)
            : (_busy ? null : 0.0);
        return ClipRRect(
          borderRadius: BorderRadius.circular(AppCorner.lg),
          child: Stack(
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: scheme.primary.withValues(alpha: 0.35),
                    shape: AppShape.lg,
                  ),
                ),
              ),
              if (pct != null)
                Positioned.fill(
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: pct == 0 && !_busy ? 1 : pct,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: scheme.primary,
                        shape: AppShape.lg,
                      ),
                    ),
                  ),
                ),
              content,
            ],
          ),
        );
      },
    );
  }
}

/// 空态：图标 + 一句 + 下一步动作（不做死页面）。
/// 空状态：prism NullStatus 现成件（插画+标题+说明+动作），
/// glyph 经 Illustration 适配传入，不手拼圆圈图标。
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.glyph,
    required this.title,
    this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final Glyph glyph;
  final String title;
  final String? subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return EmptyGuideEntrance(
      child: NullStatus(
        illustration: _GlyphIllustration(glyph),
        label: title,
        description: subtitle,
        action: actionLabel != null && onAction != null
            ? FilledButton(onPressed: onAction, child: Text(actionLabel ?? ''))
            : null,
      ),
    );
  }
}

class _GlyphIllustration implements Illustration {
  const _GlyphIllustration(this.glyph);

  @override
  final Glyph glyph;

  @override
  bool get isError => false;
}

/// 错误态：信息 + 重试。
class ErrorState extends StatelessWidget {
  const ErrorState({super.key, required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return EmptyState(
      glyph: AppGlyphs.alert,
      title: tr('加载失败', 'Failed to load'),
      subtitle: friendlyError(message),
      actionLabel: tr('重试', 'Retry'),
      onAction: onRetry,
    );
  }
}

/// 帧率诊断：真实帧耗时统计（SchedulerBinding timings）。
/// 开关默认关：关时完全不注册帧回调、零采集零刷新；开时才诊断。
class FrameStats {
  FrameStats._();
  static final FrameStats instance = FrameStats._();

  int frames = 0;
  int jankFrames = 0; // build+raster > 16.7ms
  double totalMs = 0;
  double maxMs = 0;
  bool _started = false;

  bool get running => _started;

  void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      final ms =
          (t.buildDuration.inMicroseconds + t.rasterDuration.inMicroseconds) /
          1000.0;
      frames++;
      totalMs += ms;
      if (ms > maxMs) maxMs = ms;
      if (ms > 16.7) jankFrames++;
    }
  }

  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addTimingsCallback(_onTimings);
  }

  void stop() {
    if (!_started) return;
    _started = false;
    WidgetsBinding.instance.removeTimingsCallback(_onTimings);
  }

  void setEnabled(bool enabled) => enabled ? start() : stop();

  double get avgMs => frames == 0 ? 0 : totalMs / frames;
  double get jankPercent => frames == 0 ? 0 : jankFrames * 100 / frames;

  void reset() {
    frames = 0;
    jankFrames = 0;
    totalMs = 0;
    maxMs = 0;
  }

  String get summary => !_started
      ? tr('已关闭（不采集帧数据）', 'Closed (no frame data is collected)')
      : frames == 0
      ? tr(
          '暂无帧数据，滑动几下列表再看',
          'There is no frame data yet. Slide the list a few times to see again.',
        )
      : tr(
              '已测 $frames 帧 · 平均 ${avgMs.toStringAsFixed(1)}ms · ',
              'Measured $frames frames · Average ${avgMs.toStringAsFixed(1)}ms ·',
            ) +
            tr(
              '最差 ${maxMs.toStringAsFixed(1)}ms · ',
              'Worst ${maxMs.toStringAsFixed(1)}ms ·',
            ) +
            tr(
              '掉帧 ${jankPercent.toStringAsFixed(1)}%',
              'Frame drops ${jankPercent.toStringAsFixed(1)}%',
            );
}

void showBanner(
  BuildContext context,
  String message, {
  bool error = false,
  String? actionLabel,
  VoidCallback? onAction,
}) {
  BannerHost.maybeOf(context)?.show(
    message,
    level: error ? BannerLevel.error : BannerLevel.info,
    actionLabel: actionLabel,
    onTap: onAction,
  );
}

void hideBanner(BuildContext context, String message) {
  BannerHost.maybeOf(context)?.dismissText(message);
}

/// 不感兴趣处置结果：调用方据此从列表移除对应卡片。
enum NotInterestedOutcome { cancelled, reason, hideAuthor, hideTopic }

/// 不感兴趣统一入口（78）：相关推荐与刷项目同一套——
/// 原因选项（含隐藏作者/这类）+ 移除卡片 + 横幅撤销。
/// 旧刷项目版无原因、不移除、不可撤销，与相关推荐
/// 不一致。撤销整表恢复画像快照并回调 [onUndo] 让
/// 调用方把卡片放回原位。
Future<void> showNotInterestedSheet(
  BuildContext context,
  AppState state,
  Repo item, {
  required void Function(NotInterestedOutcome outcome) onApplied,
  required VoidCallback onUndo,
}) async {
  final labels = [
    tr('已经有了', 'Already have it'),
    tr('太大了', 'Too large'),
    tr('没中文', 'No Chinese'),
    tr('不喜欢作者', 'Dislike author'),
    tr('暂时不要', 'Not now'),
    tr('有广告', 'Has ads'),
    tr('要超级权限', 'Requires root'),
    tr('就是不感兴趣', 'Just not interested'),
    tr('不再看这个作者', 'Hide this author'),
    tr('不再看这类软件', 'Hide this category'),
  ];
  const reasons = [
    RecoNotInterestedReason.alreadyHave,
    RecoNotInterestedReason.tooLarge,
    RecoNotInterestedReason.noChinese,
    RecoNotInterestedReason.dislikeAuthor,
    RecoNotInterestedReason.notNow,
    RecoNotInterestedReason.hasAds,
    RecoNotInterestedReason.requiresRoot,
    RecoNotInterestedReason.generic,
  ];
  final i = await showChoiceSheet(
    context,
    title: tr('不感兴趣的原因', 'Why not interested'),
    labels: labels,
    current: -1,
  );
  if (i == null || !context.mounted) return;
  final snapshot = state.recoUndoSnapshot();
  final outcome = i == labels.length - 2
      ? NotInterestedOutcome.hideAuthor
      : i == labels.length - 1
      ? NotInterestedOutcome.hideTopic
      : NotInterestedOutcome.reason;
  switch (outcome) {
    case NotInterestedOutcome.hideAuthor:
      state.recoHideAuthor(item);
    case NotInterestedOutcome.hideTopic:
      state.recoHideTopic(item);
    case NotInterestedOutcome.reason:
      state.recoEvent(item, RecoEventType.notInterested, reason: reasons[i]);
    case NotInterestedOutcome.cancelled:
      return;
  }
  onApplied(outcome);
  if (!context.mounted) return;
  showBanner(
    context,
    tr('已减少这类推荐', 'We will show less like this'),
    actionLabel: tr('撤销', 'Undo'),
    onAction: () {
      state.recoRestoreSnapshot(snapshot);
      onUndo();
    },
  );
}

/// 下载进度：只留顶部总进度条 + 下方文字（线程数/速度/
/// 剩余/竞速线路），点「线程明细」展开每线程文字；多线程/
/// 竞速小条图形已砍（用户定版），功能不砍。合并/校验/安装
/// 阶段显示阶段状态，不假卡 100%。叶子读取 ValueNotifier，
/// 不重建列表。应用库/详情/刷项目/弹窗等全软件共用此件。
class DownloadProgressBar extends StatefulWidget {
  const DownloadProgressBar({
    super.key,
    required this.state,
    required this.fileName,
    this.repoFullName,
    this.padding = EdgeInsets.zero,
  });

  final AppState state;
  final String fileName;
  final String? repoFullName;
  final EdgeInsets padding;

  @override
  State<DownloadProgressBar> createState() => _DownloadProgressBarState();
}

class _DownloadProgressBarState extends State<DownloadProgressBar> {
  bool _expanded = false;

  String _eta(int seconds) {
    if (seconds < 60) return tr('约 $seconds 秒', '~${seconds}s left');
    final m = seconds ~/ 60;
    if (m < 60) return tr('约 $m 分钟', '~${m}m left');
    return tr('约 ${m ~/ 60} 小时 ${m % 60} 分', '~${m ~/ 60}h ${m % 60}m left');
  }

  String _threadStatus(DownloadThreadStatus status) => switch (status) {
    DownloadThreadStatus.downloading => tr('下载中', 'Downloading'),
    DownloadThreadStatus.retrying => tr('重试中', 'Retrying'),
    DownloadThreadStatus.waiting => tr('等待帮工', 'Waiting to help'),
    DownloadThreadStatus.done => tr('本块完成', 'Chunk done'),
  };

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return ValueListenableBuilder<DownloadState>(
      valueListenable: widget.state.download,
      builder: (context, globalDownload, _) {
        // 并行分槽：优先自己资产的在下进度，全局最新是
        // 别人的时不消失；终态（完成/失败）查全局。
        final download =
            widget.state.downloadStateFor(
              widget.fileName,
              widget.repoFullName,
            ) ??
            globalDownload;
        final queueIndex = widget.state.queuedDownloadIndex(
          widget.fileName,
          widget.repoFullName,
        );
        if (queueIndex >= 0 && download.fileName != widget.fileName) {
          return Padding(
            padding: widget.padding,
            child: Text(
              tr(
                '排队下载中（第 ${queueIndex + 1} 个）',
                'Queued for download (#${queueIndex + 1})',
              ),
              style: AppTextStyle.footnote.of(context),
            ),
          );
        }
        if (download.fileName != widget.fileName ||
            (widget.repoFullName != null &&
                download.repoFullName.toLowerCase() !=
                    widget.repoFullName!.toLowerCase())) {
          return const SizedBox.shrink();
        }
        if (!download.running) {
          // 失败保留（62）：错误行常驻到重试/关闭任务，
          // 不再横幅一闪就无入口；重试入口在应用库任务卡
          // 与本页下载按钮。
          final error = download.error;
          if (error == null || error.isEmpty) {
            return const SizedBox.shrink();
          }
          return Padding(
            padding: widget.padding,
            child: Text(
              error,
              softWrap: true,
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.error),
            ),
          );
        }
        final stagePhase = download.phase != 'downloading';
        final percent = stagePhase || download.fraction == null
            ? null
            : (download.fraction! * 100).floor();
        final threadLabel = download.threads.isEmpty
            ? null
            : download.threads.length == 1
            ? tr('单连接', 'Single connection')
            : tr(
                '${download.threads.length} 线程',
                '${download.threads.length} threads',
              );
        // 下方文字两行：主行百分比/大小/速度/剩余，副行
        // 线程/竞速选中/状态；不重复、不空占三行。
        final mainParts = [
          if (percent != null) '$percent%',
          download.total > 0
              ? '${formatBytes(download.downloaded)} / ${formatBytes(download.total)}'
              : formatBytes(download.downloaded),
          if (!stagePhase && download.speedBps > 0)
            '${formatBytes(download.speedBps)}/s',
          if (!stagePhase && download.etaSeconds != null)
            _eta(download.etaSeconds!),
        ];
        final raceLabel = _raceLabel(download);
        final subParts = [
          ?threadLabel,
          ?raceLabel,
          if (download.status.isNotEmpty) download.status,
        ];
        return Padding(
          padding: widget.padding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              JellyOnce(
                trigger: percent == 100 || stagePhase,
                child: LinearProgressIndicator(
                  value: stagePhase ? null : download.fraction,
                ),
              ),
              const SizedBox(height: AppSpace.xs),
              // 固定两行高防抽搐：数值变化只换字不增减行高。
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 60),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              if (percent != null)
                                FlipCounterText(
                                  '$percent%',
                                  style: AppTextStyle.footnote.of(context),
                                ),
                              Flexible(
                                child: Text(
                                  (percent != null
                                          ? [' · ', ...mainParts.skip(1)]
                                          : mainParts)
                                      .join(' · '),
                                  maxLines: 2,
                                  softWrap: true,
                                  style: AppTextStyle.footnote.of(context),
                                ),
                              ),
                            ],
                          ),
                          if (subParts.isNotEmpty)
                            Text(
                              subParts.join(' · '),
                              maxLines: 2,
                              softWrap: true,
                              style: AppTextStyle.footnote
                                  .of(context)
                                  .copyWith(color: scheme.primary),
                            ),
                        ],
                      ),
                    ),
                    if (download.threads.length > 1)
                      TextButton(
                        onPressed: () => setState(() => _expanded = !_expanded),
                        child: Text(
                          _expanded
                              ? tr('收起线程', 'Hide threads')
                              : tr('线程明细', 'Thread details'),
                        ),
                      ),
                    Semantics(
                      button: true,
                      label: tr('取消下载', 'Cancel download'),
                      child: TextButton(
                        onPressed: () => widget.state.cancelDownloadFor(
                          widget.fileName,
                          widget.repoFullName,
                        ),
                        child: Text(tr('取消', 'Cancel')),
                      ),
                    ),
                  ],
                ),
              ),
              if (_expanded && download.threads.length > 1) ...[
                const SizedBox(height: AppSpace.xs),
                // 明细固定高度内滚动：线程增减不撑高外层。
                SizedBox(
                  height: 168,
                  child: ListView(
                    physics: const ClampingScrollPhysics(),
                    children: [
                      for (final t in download.threads)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            tr(
                              '线程${t.index + 1} ${_threadStatus(t.status)} ${formatBytes(t.chunkReceived)}/${formatBytes(t.chunkSize)} 累计${formatBytes(t.threadBytes)}',
                              'Thread ${t.index + 1} · ${_threadStatus(t.status)} · chunk ${formatBytes(t.chunkReceived)}/${formatBytes(t.chunkSize)} · total ${formatBytes(t.threadBytes)}',
                            ),
                            maxLines: 3,
                            style: AppTextStyle.footnote
                                .of(context)
                                .copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// 竞速副行文字：只报线路数与选中线路/速度，不逐线罗列。
String? _raceLabel(DownloadState download) {
  final count = download.raceLines.isNotEmpty
      ? download.raceLines.length
      : download.race.length;
  if (count <= 1) return null;
  if (download.race.isEmpty) {
    return tr('竞速 $count 条选线中…', 'Racing $count lines…');
  }
  final winner = download.race.first;
  return tr(
    '竞速 $count 条 · 选中 ${Uri.tryParse(winner.url)?.host ?? ''} ${formatBytes(winner.bps)}/s',
    'Raced $count lines · picked ${Uri.tryParse(winner.url)?.host ?? ''} ${formatBytes(winner.bps)}/s',
  );
}

/// 列表行 leading 统一槽：宽 [AppListMetrics.leadingSlot]、
/// 子件水平居中、不定高（高度随子件，防撑高行与图标偏离
/// 首行）。借 prism badge fit（ink=0、titleGap=12）使标题
/// 左线恒为槽宽+gap=56，不同 leading（glyph/头像/应用
/// 图标/色点）同组共线；几何测试钉住此值防 prism 改
/// badge gap 时静默漂移。DecorationListItem 的 glyph 行
/// 保留 prism 原生 ink 对齐（UI2 墨迹共线），不套此槽。
class AppListLeading extends StatelessWidget implements ListLeadingSpace {
  const AppListLeading({super.key, required this.child});

  final Widget child;

  @override
  ListLeadingFit leadingFitIn(BuildContext context) =>
      const ListLeadingFit.badge();

  @override
  Widget build(BuildContext context) => SizedBox(
    width: AppListMetrics.leadingSlot,
    child: Center(child: child),
  );
}

/// 二级菜单行（lhj 2026-12-24 定版）：砍掉分组卡片背景，
/// 只留行与行之间的分割线。复用 prism_ui ListRow 排版，
/// 本身透明、无圆角灰底；弹窗/半屏里的菜单统一用它，
/// 不再用 DecorationListItem 的 inset grouped 卡片底。
class FlatMenuItem extends StatelessWidget {
  const FlatMenuItem({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.onPressed,
  });

  final Widget title;
  final Widget? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final row = ListRow(
      // leading 统一进 44 槽：同组标题共用一条左线；
      // 有副标题（多行文本）时顶对齐，图标对首行而非
      // 整块中心（trailing 随之顶对齐，菜单行可接受）。
      leading: leading == null ? null : AppListLeading(child: leading!),
      title: title,
      subtitle: subtitle,
      trailing: trailing,
      alignment: subtitle == null
          ? ListRowAlignment.center
          : ListRowAlignment.top,
      padding: const EdgeInsets.symmetric(horizontal: 4),
    );
    // 菜单行是内容层重复件：全档位恒实色只分割线，
    // 浮层整面玻璃由 Sheet/Popup 本体承担（一面一 pane）。
    final Widget content = row;
    if (onPressed == null) return content;
    return Semantics(
      button: true,
      onTap: onPressed,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: content,
      ),
    );
  }
}

/// 把二级菜单行拼成无背景列表：行间只加一条发丝分割线，
/// 首尾不加线、不加任何底色/圆角容器。
List<Widget> flatMenuRows(List<Widget> items) => [
  for (var i = 0; i < items.length; i++) ...[
    if (i > 0) const Divider(height: 1, thickness: 1),
    items[i],
  ],
];

/// 单选二级菜单列表：无背景、只分割线（FlatMenuItem）+
/// SelectionCheck 选中对勾。全软件单选统一用它，
/// 替代弹窗灰框/分组卡片底/自绘选项行。
Widget groupedChoiceSection({
  String? title,
  required List<String> labels,
  List<String?>? subtitles,
  List<Widget?>? leadings,
  required int selected,
  required ValueChanged<int> onSelected,
}) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (title != null) ListHeader(title: title),
      ...flatMenuRows([
        for (var i = 0; i < labels.length; i++)
          FlatMenuItem(
            leading: leadings != null && i < leadings.length
                ? leadings[i]
                : null,
            title: Text(labels[i], softWrap: true),
            subtitle:
                subtitles != null &&
                    i < subtitles.length &&
                    subtitles[i] != null
                ? Text(subtitles[i] ?? '', maxLines: 5)
                : null,
            trailing: SelectionCheck(visible: selected == i),
            onPressed: () {
              tapHaptic();
              onSelected(i);
            },
          ),
      ]),
    ],
  );
}

/// 全软件统一输入弹窗（lhj 2026-12-24）：prism_ui InputDialog 真接法——
/// 圆角玻璃 AlertDialog + 胶囊填充输入框（FilledInputTheme）+
/// 取消/提交双胶囊按钮（提交为填充主按钮）。自定义数字、改名、
/// 粘贴链接等一切输入都走这里，不自绘弹窗。
Future<String?> showAppInputDialog(
  BuildContext context, {
  required String title,
  String value = '',
  String? hintText,
  String? suffixText,
  TextInputType? keyboardType,
  List<TextInputFormatter>? inputFormatters,
  String? Function(String?)? validator,
  bool selectAll = true,
  bool obscureText = false,
}) {
  return showFloatingDialog<String>(
    context: context,
    child: ValueListenableBuilder<int>(
      valueListenable: L10n.revision,
      builder: (_, _, _) => InputDialog(
        title: title,
        value: value,
        hintText: hintText,
        suffixText: suffixText,
        keyboardType: keyboardType,
        inputFormatters: inputFormatters,
        validator: validator,
        selectAll: selectAll,
        obscureText: obscureText,
      ),
    ),
  );
}

/// 数字自定义弹窗：同款样式，范围校验不过不提交。
/// 精确调节步进簇（lhj 2026-12-25：数值不要滑动调节）：
/// − 数值 ＋，步进 ±step、到界置灰，点数值走数字输入弹窗。
/// 用既有 IconButton/Glyph 零件拼，不自设计新样式。
class NumberStepperTrailing extends StatelessWidget {
  const NumberStepperTrailing({
    super.key,
    required this.value,
    required this.valueLabel,
    required this.min,
    required this.max,
    required this.onChanged,
    required this.onTapValue,
    this.step = 1,
  });

  final double value;
  final String valueLabel;
  final double min;
  final double max;
  final double step;
  final ValueChanged<double> onChanged;
  final VoidCallback onTapValue;

  @override
  Widget build(BuildContext context) {
    final canDec = value > min;
    final canInc = value < max;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          onPressed: canDec
              ? () {
                  tapHaptic();
                  onChanged((value - step).clamp(min, max));
                }
              : null,
          icon: const GlyphIcon(AppGlyphs.minus, size: AppIconSize.md),
          tooltip: tr('减少', 'Decrease'),
        ),
        Semantics(
          button: true,
          label: valueLabel,
          onTap: onTapValue,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              tapHaptic();
              onTapValue();
            },
            child: SizedBox(
              width: 76,
              child: Text(valueLabel, textAlign: TextAlign.center, maxLines: 2),
            ),
          ),
        ),
        IconButton(
          onPressed: canInc
              ? () {
                  tapHaptic();
                  onChanged((value + step).clamp(min, max));
                }
              : null,
          icon: const GlyphIcon(AppGlyphs.plus, size: AppIconSize.md),
          tooltip: tr('增加', 'Increase'),
        ),
      ],
    );
  }
}

Future<double?> showAppNumberDialog(
  BuildContext context, {
  required String title,
  required double value,
  required double min,
  required double max,
  bool integer = false,
  String? suffixText,
}) async {
  final text = await showAppInputDialog(
    context,
    title: title,
    value: integer ? '${value.round()}' : value.toStringAsFixed(1),
    suffixText: suffixText,
    keyboardType: TextInputType.numberWithOptions(decimal: !integer),
    inputFormatters: [
      FilteringTextInputFormatter.allow(RegExp(integer ? r'[0-9]' : r'[0-9.]')),
    ],
    validator: (v) {
      final n = double.tryParse((v ?? '').trim());
      if (n == null) return tr('请输入数字', 'Please enter a number');
      if (n < min || n > max) {
        return tr(
          '范围 ${integer ? min.round() : min}–${integer ? max.round() : max}',
          'Range ${integer ? min.round() : min}–${integer ? max.round() : max}',
        );
      }
      return null;
    },
  );
  if (text == null) return null;
  final n = double.tryParse(text.trim());
  if (n == null) return null;
  return integer ? n.round().toDouble() : n;
}

Offset? _lastTapPosition;
bool _tapRouteInstalled = false;
void ensureChoiceTapRoute() {
  if (_tapRouteInstalled) return;
  _tapRouteInstalled = true;
  WidgetsBinding.instance.pointerRouter.addGlobalRoute((event) {
    if (event is PointerDownEvent) _lastTapPosition = event.position;
  });
}

/// 单选二级菜单 sheet：分组列表样式，点选即返回下标，关闭返回 null。
Future<int?> showChoiceSheet(
  BuildContext context, {
  required String title,
  required List<String> labels,
  List<String?>? subtitles,
  List<Widget?>? leadings,
  required int current,
}) {
  // 小选择（≤8 项）走组件库悬浮菜单 popover 锚定触发行，
  // 不用底部弹窗；大列表才 bottom sheet（用户定版）。
  ensureChoiceTapRoute();
  if (labels.length <= 8) {
    final box = context.findRenderObject();
    final navigator = Navigator.of(context);
    if (box is RenderBox && box.hasSize) {
      // 锚定触发行：context 常是整页，旧版拿整页 rect 锚定
      // 导致错位；用最近一次点按位置作锚点，菜单贴触发处展开。
      final tap = _lastTapPosition;
      final pageRect = box.localToGlobal(Offset.zero) & box.size;
      final rect = tap != null && pageRect.contains(tap)
          ? Rect.fromCenter(center: tap, width: 48, height: 48)
          : pageRect;
      // PopupMenu 点选时先自己 pop 菜单路由、再跑 onPressed；
      // 回调里再 pop 会把底下设置页一起退掉（配色风格选完
      // 直接返回根因）。只记下标，菜单关完再返回。
      int? picked;
      return navigator
          .push<void>(
            AnchoredPopupRoute<void>(
              barrierLabel: title,
              placement: PopupPlacement.belowPoint,
              anchorOf: () => rect.bottomLeft & Size.zero,
              avoid: rect,
              builder: (ctx) => PopupMenu(
                items: [
                  for (var i = 0; i < labels.length; i++)
                    PopupMenuItem(
                      label: labels[i],
                      subtitle: subtitles != null && i < subtitles.length
                          ? subtitles[i]
                          : null,
                      checked: i == current,
                      onPressed: () => picked = i,
                    ),
                  PopupMenuItem(
                    label: tr('取消', 'Cancel'),
                    onPressed: () => picked = null,
                  ),
                ],
              ),
            ),
          )
          .then((_) => picked);
    }
  }
  return showSheet<int>(
    context: context,
    // 监听语言 revision：半屏打开期间切语言即时换字（标题/关闭提示）。
    builder: (context) => ValueListenableBuilder<int>(
      valueListenable: L10n.revision,
      builder: (context, _, _) => PrismScaffold(
        bar: prismBar(
          context,
          AppBar(
            leading: IconButton(
              onPressed: () => Navigator.of(context).pop(),
              icon: const GlyphIcon(Glyphs.close),
              tooltip: tr('关闭', 'Close'),
            ),
            title: Text(title, maxLines: 3, softWrap: true),
            centerTitle: true,
          ),
        ),
        body: SectionsView(
          children: [
            groupedChoiceSection(
              labels: labels,
              subtitles: subtitles,
              leadings: leadings,
              selected: current,
              onSelected: (i) => Navigator.of(context).pop(i),
            ),
          ],
        ),
      ),
    ),
  );
}

/// 骨架屏卡片：与真实 RepoRow 卡片同尺寸同位置（头像 44 + 标题/作者/
/// 简介/标签骨架），内容到达原地填充不跳动。宽度按下标轮换。
class RepoSkeletonRow extends StatelessWidget {
  const RepoSkeletonRow({super.key, this.index = 0, this.compact = false});

  final int index;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    const titleWidths = [132.0, 96.0, 168.0, 112.0];
    const lineWidths = [210.0, 176.0, 232.0, 150.0];
    final i = index % titleWidths.length;
    return Padding(
      padding: compact
          ? const EdgeInsets.fromLTRB(0, 4, 0, 4)
          : const EdgeInsets.fromLTRB(
              AppPageMetrics.horizontal,
              4,
              AppPageMetrics.horizontal,
              4,
            ),
      child: Card(
        padding: const EdgeInsets.all(12),
        inert: true,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SkeletonPill(
              width: AppAvatarSize.list,
              height: AppAvatarSize.list,
            ),
            const SizedBox(width: AppListMetrics.leadingGap),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SkeletonText(width: titleWidths[i]),
                  SkeletonText(width: lineWidths[i] * 0.55),
                  const SizedBox(height: AppSpace.xs),
                  SkeletonText(width: lineWidths[(i + 1) % lineWidths.length]),
                  SkeletonText(
                    width: lineWidths[(i + 2) % lineWidths.length] * 0.7,
                  ),
                  const SizedBox(height: AppSpace.sm),
                  const Row(
                    children: [
                      SkeletonPill(width: 54, height: 18),
                      SizedBox(width: AppSpace.sm),
                      SkeletonPill(width: 44, height: 18),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 骨架屏列表：发现/搜索/收藏/应用库首次加载先出框，内容后填。
/// 批D骨架同列：[columns] 与内容实际列数一致时走与
/// 真实列表同一 repoMasonrySliver 瀑布流，内容到达
/// 不跳版；单列（应用库分组列表等）保持原单列。
/// [count] 为每列行数，总骨架卡 = count×columns。
class SkeletonList extends StatelessWidget {
  const SkeletonList({
    super.key,
    this.count = 8,
    this.topPadding = 0,
    this.columns = 1,
  });

  final int count;
  final double topPadding;
  final int columns;

  @override
  Widget build(BuildContext context) {
    if (columns <= 1) {
      return ListView.builder(
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.only(top: topPadding, bottom: 24),
        itemCount: count,
        itemBuilder: (context, index) => RepoSkeletonRow(index: index),
      );
    }
    return CustomScrollView(
      physics: const NeverScrollableScrollPhysics(),
      slivers: [
        SliverPadding(
          padding: EdgeInsets.only(top: topPadding, bottom: 24),
          sliver: repoMasonrySliver(
            itemCount: count * columns,
            columns: columns,
            itemBuilder: (index) =>
                RepoSkeletonRow(index: index, compact: true),
          ),
        ),
      ],
    );
  }
}

/// 头像预取（预加载与缓存结合）：走 Avatar 显示用的同一磁盘缓存链
/// 预热——旧图读盘回填内存、缺图联网落盘，列表滚到直接命中。
/// 此前走 NetworkImage 图片缓存，与 Avatar 的字节缓存互不相通，
/// 预取了也暖不到显示路径，还白费流量。失败静默。
void precacheRepoAvatars(
  BuildContext context,
  Iterable<Repo> repos, {
  int limit = 24,
  int concurrency = 4,
  bool Function()? isCancelled,
}) {
  if (limit <= 0) return;
  unawaited(
    AvatarDiskCache.instance.warm(
      [for (final repo in repos) repo.ownerAvatar],
      displaySize: AppAvatarSize.list,
      limit: limit,
      concurrency: concurrency.clamp(1, unifiedAvatarConcurrencyCap),
      isCancelled: isCancelled,
    ),
  );
}

/// 品牌标（3.2.3 定版，lhj 逐轮确认）：黑色梯形实心 + 上边下面白色小弧朝下
/// + 白色纯剪影猫（端正、小耳朵、无眼睛嘴巴，猫头缩小上移）+ 笔直长方形猫身 + 小尾巴，
/// 梯形外透明；底部一点微微高光自底向上短距离渐隐（2026-12-25 lhj 要求，别处不变）。
/// 猫头形源自 Lucide「cat」（ISC），与启动图标同一几何。
class BrandMark extends StatelessWidget {
  const BrandMark({
    super.key,
    this.size = 92,
    this.foreground = const Color(0xFF000000),
    this.detail = const Color(0xFFFFFFFF),
  });

  final double size;
  final Color foreground;
  final Color detail;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _BrandMarkPainter(foreground, detail)),
    );
  }
}

class _BrandMarkPainter extends CustomPainter {
  _BrandMarkPainter(this.foreground, this.detail);

  final Color foreground;
  final Color detail;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 108);
    canvas.translate(54, 54);
    canvas.scale(0.92);
    canvas.translate(-54, -54);
    final trapezoid = Path()
      ..moveTo(28, 29)
      ..quadraticBezierTo(28, 23, 34, 23)
      ..lineTo(74, 23)
      ..quadraticBezierTo(80, 23, 80.6, 28.6)
      ..lineTo(86, 79)
      ..quadraticBezierTo(87, 88, 78, 88)
      ..lineTo(30, 88)
      ..quadraticBezierTo(21, 88, 22, 79)
      ..close();
    canvas.drawPath(
      trapezoid,
      Paint()
        ..color = foreground
        ..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      trapezoid,
      Paint()
        ..color = foreground
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..strokeJoin = StrokeJoin.round,
    );
    // 底部微高光：与启动图标同口径，底边约 15% 细节色、向上约 19 单位渐隐，
    // 只在梯形轮廓内，弧与猫在其后绘制不受影响。
    canvas.drawPath(
      trapezoid,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [detail.withValues(alpha: 0.15), detail.withValues(alpha: 0)],
        ).createShader(const Rect.fromLTRB(18, 72, 90, 91)),
    );
    final arc = Path()
      ..moveTo(44, 27)
      ..cubicTo(44, 36, 64, 36, 64, 27);
    canvas.drawPath(
      arc,
      Paint()
        ..color = detail
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round,
    );
    final tail = Path()
      ..moveTo(60.3, 78.3)
      ..cubicTo(65.7, 78.3, 68.4, 74.7, 67.5, 70.2);
    canvas.drawPath(
      tail,
      Paint()
        ..color = detail
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.5
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawRect(
      const Rect.fromLTRB(47.7, 67.5, 60.3, 81),
      Paint()..color = detail,
    );
    canvas.save();
    canvas.translate(36.72, 39.15);
    canvas.scale(1.44);
    final head = Path()
      ..moveTo(8.4, 6.6)
      ..cubicTo(7.2, 5.3, 6, 4.2, 5.2, 3.4)
      ..cubicTo(4.9, 3.1, 4.5, 3.3, 4.4, 3.9)
      ..cubicTo(4.2, 5.8, 3.9, 7.9, 3.7, 9.8)
      ..cubicTo(3.5, 15.6, 7.3, 19.9, 12, 19.9)
      ..cubicTo(16.7, 19.9, 20.5, 15.6, 20.3, 9.8)
      ..cubicTo(20.1, 7.9, 19.8, 5.8, 19.6, 3.9)
      ..cubicTo(19.5, 3.3, 19.1, 3.1, 18.8, 3.4)
      ..cubicTo(18, 4.2, 16.8, 5.3, 15.6, 6.6)
      ..cubicTo(13.9, 5.7, 10.1, 5.7, 8.4, 6.6)
      ..close();
    canvas.drawPath(head, Paint()..color = detail);
    canvas.drawPath(
      head,
      Paint()
        ..color = detail
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BrandMarkPainter oldDelegate) =>
      oldDelegate.foreground != foreground || oldDelegate.detail != detail;
}

/// 刷项目与相关推荐同一组件代码：统计格网格共用，
/// 两处排版基准一致不大改（用户定版）。
class RepoStatGrid extends StatelessWidget {
  const RepoStatGrid({super.key, required this.cells, required this.columns});
  final List<(String, String)> cells;
  final int columns;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    // 4个整块玻璃板块（用户定版）：格子不要小底，
    // 文字直接在板块玻璃上；共用代码三处一致。
    Widget cell(String label, String value) => Padding(
      padding: const EdgeInsets.fromLTRB(2, 2, 8, 5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
            maxLines: 3,
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value.isEmpty ? '—' : value,
              style: AppTextStyle.title3.of(context),
              maxLines: 1,
            ),
          ),
        ],
      ),
    );
    final rows = <Widget>[];
    for (var i = 0; i < cells.length; i += columns) {
      rows.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var j = 0; j < columns; j++)
              Expanded(
                child: i + j < cells.length
                    ? cell(cells[i + j].$1, cells[i + j].$2)
                    : const SizedBox.shrink(),
              ),
          ],
        ),
      );
    }
    return Column(children: rows);
  }
}

/// 刷项目与相关推荐共用侧边操作栏（一套代码省空间）：
/// 下载/点赞/收藏/分享/不感兴趣，小排竖列玻璃。
/// 点赞等级低于星标（弱信号，见 toggleLike）。
class RepoSideActions extends StatelessWidget {
  const RepoSideActions({
    super.key,
    required this.state,
    required this.item,
    required this.onDownload,
    required this.onNotInterested,
    this.onChanged,
    this.onPersonalization,
  });
  final AppState state;
  final Repo item;
  final VoidCallback onDownload;
  final VoidCallback onNotInterested;
  final VoidCallback? onChanged;
  final VoidCallback? onPersonalization;

  @override
  Widget build(BuildContext context) {
    // 组装厂模式：按钮用组件库现成 TonalButton，
    // 不自绘图标+文字点击区（旧自绘点击没反应）。
    // 按钮太宽是因为显示了名称（用户定版）：只显示
    // 图标不显示名称，方形紧凑，名称留无障碍语义。
    // 横屏 compact 紧凑档，竖屏 bar 档好点按。
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;
    Widget btn(
      Glyph glyph,
      String label,
      VoidCallback onTap, {
      bool? filled,
      int level = 1,
    }) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: BounceOnFilled(
        filled: filled ?? false,
        level: level,
        child: PressBounce(
          child: AppTonalButton(
            size: landscape ? TonalButtonSize.compact : TonalButtonSize.bar,
            glyph: glyph,
            label: label,
            iconOnly: true,
            filled: filled,
            onPressed: onTap,
          ),
        ),
      ),
    );
    final column = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        btn(AppGlyphs.download, tr('下载', 'Download'), onDownload),
        // 点赞/收藏选中实心、未选描边（用户定版）。
        btn(
          AppGlyphs.heart,
          state.isLiked(item.fullName) ? tr('已赞', 'Liked') : tr('点赞', 'Like'),
          () {
            state.toggleLike(item);
            onChanged?.call();
          },
          filled: state.isLiked(item.fullName),
        ),
        btn(AppGlyphs.star, state.favoriteLabel, () async {
          await state.toggleFavorite(item);
          onChanged?.call();
        }, filled: state.isFavorite(item.fullName)),
        btn(AppGlyphs.share, tr('分享', 'Share'), () async {
          final ok = await PlatformBridge.instance.shareText(
            repoShareText(item),
            title: item.repoName,
          );
          if (ok) state.recoEvent(item, RecoEventType.share);
        }),
        btn(AppGlyphs.minus, tr('不感兴趣', 'Not interested'), onNotInterested),
        if (onPersonalization != null)
          btn(
            AppGlyphs.person,
            tr('个性化设置', 'Personalization settings'),
            onPersonalization!,
          ),
      ],
    );
    // 按钮列超显示区时等比缩小完整显示，不溢出卡片。
    return FittedBox(fit: BoxFit.scaleDown, child: column);
  }
}
