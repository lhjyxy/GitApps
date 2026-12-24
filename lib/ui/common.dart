// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 公共组件（3.2 完全重新设计：卡片流）：无左滑返回路由、仓库卡片、
/// 头像（下采样+固定占位，流畅优先）、元信息小标签、分区标题。
library;

import 'dart:async';
import 'dart:ui' show FrameTiming;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/api.dart';
import '../engine/models.dart';
import '../engine/update_logic.dart';
import '../engine/platform.dart';
import '../engine/state.dart';
import 'bar.dart';
import 'glyphs.dart';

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

/// 全局页面跳转（无左滑返回 + 防连点重复推页）。
Future<T?> pushPage<T>(BuildContext context, Widget page) async {
  final now = DateTime.now().millisecondsSinceEpoch;
  _recentPushes.removeWhere((_, at) => now - at > 450);
  final signature = '${page.runtimeType}|${page.key}';
  if (_recentPushes.containsKey(signature)) return null;
  _recentPushes[signature] = now;
  return Navigator.of(context)
      .push<T>(NoDragCardRoute<T>(builder: (_) => page));
}

/// 统一确认弹窗（prism_ui AlertDialog 真接法，与设置页确认同款）：
/// 返回 true=确认，false/null=取消或划掉。
Future<bool?> showConfirmDialog(
  BuildContext context, {
  required String title,
  required String body,
  String confirmLabel = '确定',
  String cancelLabel = '取消',
  bool destructive = false,
}) {
  return showFloatingDialog<bool>(
    context: context,
    child: AlertDialog(
      title: title,
      destructive: destructive,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(cancelLabel),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(confirmLabel),
        ),
      ],
      child: Text(body),
    ),
  );
}

/// 触感（设置开关真控制；关时不发任何触感）。
bool hapticsEnabled = true;

/// 图标框设置（全局同步，设置页/main 写入）：0关闭 1默认 2极其明显；
/// 颜色 0 跟随主题，其余 ARGB。真实生效于头像虚线框与应用图标实线框。
int iconFrameMode = 1;
int iconFrameColor = 0;
double get iconFrameWidth => iconFrameMode == 2 ? 4.5 : 2.8;

void tapHaptic() {
  if (hapticsEnabled) HapticFeedback.selectionClick();
}

/// 图标加载占位：库内 SkeletonPill 脉冲微光（减动画时自动静止），
/// 固定尺寸，图标到达不重排列表。
Widget _iconSkeleton(double size) => SkeletonPill(width: size, height: size);

/// 图标淡入：加载完成 220ms 淡入，只换图标位不整行刷新；
/// 缓存命中时首帧即图片，AnimatedSwitcher 不播动画不闪烁。
Widget _iconFade(Widget child) => AnimatedSwitcher(
  duration: const Duration(milliseconds: 220),
  switchInCurve: Curves.easeOut,
  switchOutCurve: Curves.easeIn,
  transitionBuilder: (child, animation) =>
      FadeTransition(opacity: animation, child: child),
  child: child,
);

/// 头像：固定尺寸占位 + 下采样解码（cacheWidth），滚动不抖、不全尺寸解码。
/// 加载中骨架微光，完成后平滑淡入。
class Avatar extends StatelessWidget {
  const Avatar({
    super.key,
    required this.url,
    this.size = 44,
    this.radius = 12,
    this.fallbackGlyph = AppGlyphs.compass,
  });

  final String url;
  final double size;
  final double radius;

  /// 空头像/加载失败占位图标（个人头像传 person，仓库头像默认 compass）。
  final Glyph fallbackGlyph;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final fallback = ColoredBox(
      key: const ValueKey('fallback'),
      color: scheme.surfaceContainerHighest,
      child: Center(
        child: GlyphIcon(
          fallbackGlyph,
          size: size * 0.5,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
    final frameColor = iconFrameColor == 0
        ? scheme.primary
        : Color(iconFrameColor);
    final inner = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: url.isEmpty
            ? fallback
            : Image.network(
                url,
                width: size,
                height: size,
                fit: BoxFit.cover,
                cacheWidth: (size * 2).round(),
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => fallback,
                loadingBuilder: (_, child, progress) => _iconFade(
                  progress == null
                      ? KeyedSubtree(key: const ValueKey('image'), child: child)
                      : KeyedSubtree(
                          key: const ValueKey('loading'),
                          child: _iconSkeleton(size),
                        ),
                ),
              ),
      ),
    );
    if (iconFrameMode == 0) return inner;
    return CustomPaint(
      foregroundPainter: _DashedBorderPainter(
        color: frameColor,
        radius: radius,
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
    this.width = 2.8,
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
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    final path = Path()..addRRect(rrect);
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = distance + 7;
        canvas.drawPath(
          metric.extractPath(distance, end.clamp(0, metric.length)),
          paint,
        );
        distance = end + 3;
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
  const AppIcon({super.key, required this.packageName, this.size = 44});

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
    Widget fallback() => ColoredBox(
      key: const ValueKey('fallback'),
      color: scheme.surfaceContainerHighest,
      child: Center(
        child: GlyphIcon(
          AppGlyphs.phone,
          size: size * 0.5,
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
      gaplessPlayback: true,
    );
    final (cached, cachedBytes) = PlatformBridge.instance.cachedAppIcon(
      widget.packageName,
    );
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: iconFrameMode == 0
            ? null
            : Border.all(
                color: iconFrameColor == 0
                    ? scheme.onSurface.withValues(alpha: 0.85)
                    : Color(iconFrameColor),
                width: iconFrameWidth,
              ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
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
  const MetaChip({
    super.key,
    required this.label,
    this.emphasized = false,
    this.maxWidth,
  });

  final String label;
  final bool emphasized;

  /// 长标签（版本号/语言）限宽省略，防挤压星标/下载量等优先元数据。
  final double? maxWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final chip = TonalChip(
      label: label,
      color: emphasized
          ? scheme.primary.withValues(alpha: 0.16)
          : scheme.surfaceContainerHighest,
      foregroundColor: emphasized ? scheme.primary : scheme.onSurfaceVariant,
    );
    final maxWidth = this.maxWidth;
    if (maxWidth == null) return chip;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: chip,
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
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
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

/// 仓库卡片（3.2 卡片流）：大头像 + 名称/作者 + 简介两行 + 元信息标签行。
/// 用库内 Card 按压面，列表项不做玻璃采样（流畅硬指标）。
class RepoRow extends StatelessWidget {
  const RepoRow({
    super.key,
    required this.repo,
    required this.onPressed,
    this.state,
  });

  final Repo repo;
  final VoidCallback onPressed;

  /// 传入时卡片右下显示下载按钮（自动挑包下载安装，不进仓库页）。
  final AppState? state;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 5, 16, 5),
      child: Card(
        padding: const EdgeInsets.all(14),
        onPressed: () {
          tapHaptic();
          onPressed();
        },
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Avatar(url: repo.ownerAvatar, size: 52, radius: 15),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          repo.repoName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.headline.of(context),
                        ),
                      ),
                      const GlyphIcon(Glyphs.chevronForward, size: 15),
                    ],
                  ),
                  Text(
                    repo.fullName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: scheme.primary),
                  ),
                  if (repo.description.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      repo.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                  const SizedBox(height: 9),
                  // 元数据优先级：星标/下载量最前完整显示，版本号/语言
                  // 限宽省略排后，长标签不再把下载量顶到下一行/挤掉。
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (repo.stars > 0)
                        MetaChip(label: '★ ${formatCount(repo.stars)}'),
                      if (repo.downloadCount > 0)
                        MetaChip(label: '↓ ${formatCount(repo.downloadCount)}'),
                      if (repo.latestTag.isNotEmpty)
                        MetaChip(
                          label: repo.latestTag,
                          emphasized: true,
                          maxWidth: 120,
                        ),
                      if (repo.language.isNotEmpty)
                        MetaChip(label: repo.language, maxWidth: 96),
                    ],
                  ),
                  if (state != null) ...[
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerRight,
                      child: _CardDownloadButton(
                        repo: repo,
                        state: state as AppState,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 卡片下载按钮：与卡片点击区域分离防误触，走自动挑包下载安装链路
/// （进度条全局显示、已下载复用、装好自动收录应用库）。
class _CardDownloadButton extends StatefulWidget {
  const _CardDownloadButton({required this.repo, required this.state});

  final Repo repo;
  final AppState state;

  @override
  State<_CardDownloadButton> createState() => _CardDownloadButtonState();
}

class _CardDownloadButtonState extends State<_CardDownloadButton> {
  bool _busy = false;

  Future<void> _download() async {
    if (_busy) return;
    tapHaptic();
    setState(() => _busy = true);
    try {
      final releases = await Api.instance.releases(
        widget.repo.owner,
        widget.repo.repoName,
      );
      final stable = releases.where((r) => !r.prerelease).toList();
      final latest = stable.isNotEmpty
          ? stable.first
          : (releases.isEmpty ? null : releases.first);
      if (latest == null) throw ApiException('该仓库暂无 Release');
      final pick = pickAsset(
        latest.assets,
        widget.state.settings.targetArch,
        order: widget.state.settings.pickOrder,
      );
      if (pick.asset == null) {
        throw ApiException('没有适合当前架构的安装包，进仓库页查看');
      }
      final asset = pick.asset;
      if (asset == null) {
        throw ApiException('没有适合当前架构的安装包，进仓库页查看');
      }
      final reused = widget.state.isDownloaded(asset);
      await widget.state.downloadAsset(
        asset,
        repoFullName: widget.repo.fullName,
        tag: latest.tag,
      );
      if (mounted) {
        showBanner(
          context,
          reused ? '已下载包直接复用，已拉起安装' : '下载完成，已拉起安装，装好后自动收录到应用库',
        );
      }
    } on ApiException catch (e) {
      if (mounted) showBanner(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Semantics(
      button: true,
      enabled: !_busy,
      label: _busy
          ? '正在下载 ${widget.repo.fullName}'
          : '下载 ${widget.repo.fullName}',
      onTap: _busy ? null : _download,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _download,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: scheme.primary,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              GlyphIcon(AppGlyphs.download, size: 16, color: scheme.onPrimary),
              const SizedBox(width: 6),
              Text(
                _busy ? '下载中…' : '下载',
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.onPrimary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 空态：图标 + 一句 + 下一步动作（不做死页面）。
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
    final scheme = context.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: scheme.primary.withValues(alpha: 0.12),
              ),
              child: Center(
                child: GlyphIcon(glyph, size: 34, color: scheme.primary),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: AppTextStyle.title3.of(context),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 6),
              Text(
                subtitle ?? '',
                textAlign: TextAlign.center,
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 16),
              FilledButton(onPressed: onAction, child: Text(actionLabel ?? '')),
            ],
          ],
        ),
      ),
    );
  }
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
      title: '加载失败',
      subtitle: message,
      actionLabel: '重试',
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
      ? '已关闭（不采集帧数据）'
      : frames == 0
      ? '暂无帧数据，滑动几下列表再看'
      : '已测 $frames 帧 · 平均 ${avgMs.toStringAsFixed(1)}ms · '
            '最差 ${maxMs.toStringAsFixed(1)}ms · '
            '掉帧 ${jankPercent.toStringAsFixed(1)}%';
}

void showBanner(BuildContext context, String message, {bool error = false}) {
  BannerHost.maybeOf(context)
      ?.show(message, level: error ? BannerLevel.error : BannerLevel.info);
}

/// 下载进度条（叶子读取 ValueNotifier，不重建列表）：
/// 进度条 + 百分比/已下载/总大小/速度/状态，真实数据。
class DownloadProgressBar extends StatelessWidget {
  const DownloadProgressBar({
    super.key,
    required this.state,
    required this.fileName,
    this.padding = EdgeInsets.zero,
  });

  final AppState state;
  final String fileName;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return ValueListenableBuilder<DownloadState>(
      valueListenable: state.download,
      builder: (context, download, _) {
        if (!download.running || download.fileName != fileName) {
          return const SizedBox.shrink();
        }
        final percent = download.fraction == null
            ? null
            : (download.fraction! * 100).floor();
        final parts = [
          if (percent != null) '$percent%',
          download.total > 0
              ? '${formatBytes(download.downloaded)} / ${formatBytes(download.total)}'
              : formatBytes(download.downloaded),
          if (download.speedBps > 0) '${formatBytes(download.speedBps)}/s',
          if (download.status.isNotEmpty) download.status,
        ];
        return Padding(
          padding: padding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LinearProgressIndicator(value: download.fraction),
              if (download.segments.length > 1) ...[
                const SizedBox(height: 5),
                _SegmentBars(segments: download.segments),
              ],
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      parts.join(' · '),
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: '取消下载',
                    child: TextButton(
                      onPressed: () {
                        if (state.cancelDownload()) {
                          showBanner(context, '已取消下载，已保留进度可续传');
                        }
                      },
                      child: const Text('取消'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 分片小条：每连接一小段，超过 16 段两两聚合保持简洁。
class _SegmentBars extends StatelessWidget {
  const _SegmentBars({required this.segments});

  final List<double> segments;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    var bars = segments;
    while (bars.length > 16) {
      bars = [
        for (var i = 0; i < bars.length; i += 2)
          i + 1 < bars.length ? (bars[i] + bars[i + 1]) / 2 : bars[i],
      ];
    }
    return Row(
      children: [
        for (var i = 0; i < bars.length; i++) ...[
          if (i > 0) const SizedBox(width: 3),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: bars[i].clamp(0.0, 1.0),
                minHeight: 5,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 单选分组列表（inset grouped，UI2 真接法）：generateSection 组圆角 +
/// DecorationListItem（ListRow）分隔线从标题起点 + SelectionCheck 选中对勾。
/// 全软件单选统一用它，替代弹窗灰框/自绘选项行。
Widget groupedChoiceSection({
  String? title,
  required List<String> labels,
  List<String?>? subtitles,
  List<Widget?>? leadings,
  required int selected,
  required ValueChanged<int> onSelected,
}) {
  return generateSection(
    title: title,
    items: [
      for (var i = 0; i < labels.length; i++)
        DecorationListItem(
          leading: leadings != null && i < leadings.length ? leadings[i] : null,
          title: Text(labels[i], softWrap: true),
          subtitle:
              subtitles != null && i < subtitles.length && subtitles[i] != null
              ? Text(
                  subtitles[i] ?? '',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                )
              : null,
          isSelected: selected == i,
          trailing: SelectionCheck(visible: selected == i),
          onPressed: () {
            tapHaptic();
            onSelected(i);
          },
        ),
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
}) {
  return showFloatingDialog<String>(
    context: context,
    child: InputDialog(
      title: title,
      value: value,
      hintText: hintText,
      suffixText: suffixText,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
      validator: validator,
      selectAll: selectAll,
    ),
  );
}

/// 数字自定义弹窗：同款样式，范围校验不过不提交。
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
      if (n == null) return '请输入数字';
      if (n < min || n > max) {
        return '范围 ${integer ? min.round() : min}–${integer ? max.round() : max}';
      }
      return null;
    },
  );
  if (text == null) return null;
  final n = double.tryParse(text.trim());
  if (n == null) return null;
  return integer ? n.round().toDouble() : n;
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
  return showSheet<int>(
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
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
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
  );
}

/// 骨架屏卡片：与真实 RepoRow 卡片同尺寸同位置（头像 52 + 标题/作者/
/// 简介/标签骨架），内容到达原地填充不跳动。宽度按下标轮换。
class RepoSkeletonRow extends StatelessWidget {
  const RepoSkeletonRow({super.key, this.index = 0});

  final int index;

  @override
  Widget build(BuildContext context) {
    const titleWidths = [132.0, 96.0, 168.0, 112.0];
    const lineWidths = [210.0, 176.0, 232.0, 150.0];
    final i = index % titleWidths.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 5, 16, 5),
      child: Card(
        padding: const EdgeInsets.all(14),
        inert: true,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SkeletonPill(width: 52, height: 52),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SkeletonText(width: titleWidths[i]),
                  SkeletonText(width: lineWidths[i] * 0.55),
                  const SizedBox(height: 5),
                  SkeletonText(width: lineWidths[(i + 1) % lineWidths.length]),
                  SkeletonText(
                    width: lineWidths[(i + 2) % lineWidths.length] * 0.7,
                  ),
                  const SizedBox(height: 9),
                  const Row(
                    children: [
                      SkeletonPill(width: 54, height: 18),
                      SizedBox(width: 6),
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
class SkeletonList extends StatelessWidget {
  const SkeletonList({super.key, this.count = 8, this.topPadding = 0});

  final int count;
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.only(top: topPadding, bottom: 24),
      itemCount: count,
      itemBuilder: (context, index) => RepoSkeletonRow(index: index),
    );
  }
}

/// 头像预取：与 Avatar 列表尺寸相同的下采样（52*2=104）进图片缓存，
/// 列表滚到/刷新填入时直接命中，不闪骨架。失败静默（真显示时再走占位）。
void precacheRepoAvatars(BuildContext context, Iterable<Repo> repos) {
  for (final repo in repos) {
    final url = repo.ownerAvatar;
    if (url.isEmpty) continue;
    precacheImage(
      ResizeImage(NetworkImage(url), width: 104),
      context,
      onError: (_, _) {},
    );
  }
}

/// 品牌标（3.2.3 定版，lhj 逐轮确认）：纯黑梯形实心 + 上边下面白色小弧朝下
/// + 白色纯剪影猫（端正、小耳朵、无眼睛嘴巴，猫头缩小上移）+ 笔直长方形猫身 + 小尾巴，
/// 梯形外透明。猫头形源自 Lucide「cat」（ISC），与启动图标同一几何。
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
