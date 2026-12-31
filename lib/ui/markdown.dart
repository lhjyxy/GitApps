// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// P1 轻量 Markdown 渲染（README/Issue/公告/评论共用一套，
/// 避免与详情页更新内容两处渲染不一致）：标题/段落/列表/
/// 任务列表/引用/代码块/表格/图片/链接，不引新依赖。
///
/// 兼容纪律：图片相对路径按 raw.githubusercontent 补全并经
/// Accelerator.rawUrl 改写（加速开关/镜像禁用自动生效），
/// 懒加载占位+失败占位不白屏；链接走 openWeb 兜底（内置
/// 浏览器/系统浏览器/凭据页直连口径全复用），下载资产链接
/// 不裸下、提示走详情页版本区。文案 tr()，样式复用
/// AppTextStyle + colorScheme，不写死颜色。
library;

import 'dart:async';

import 'package:flutter/gestures.dart' show TapGestureRecognizer;
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/accelerator.dart';
import '../engine/image_accel.dart';
import '../engine/network_qos.dart';
import '../engine/state.dart';
import '../engine/translate.dart';
import 'bar.dart';
import 'browser.dart';
import 'common.dart';
import 'l10n.dart';

/// Markdown 正文视图。[repoFullName]（owner/repo）与 [branch]
/// 用于相对图片/链接补全；缺省时相对路径无法补全、如实占位。
class MarkdownView extends StatefulWidget {
  const MarkdownView({
    super.key,
    required this.markdown,
    required this.state,
    this.repoFullName,
    this.branch,
  });

  final String markdown;
  final AppState state;
  final String? repoFullName;
  final String? branch;

  @override
  State<MarkdownView> createState() => _MarkdownViewState();
}

class _MarkdownViewState extends State<MarkdownView> {
  // 链接 recognizer 随构建树缓存：markdown/主题/语种不变不重建，
  // 重建时先释放旧 recognizer，不泄漏、不重复创建。
  Widget? _tree;
  String _treeKey = '';
  String? _treeMarkdown;
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void dispose() {
    for (final r in _recognizers) {
      r.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 缓存键必须含构建树实际消费的全部输入（审计 P2）：只含
    // brightness 时换种子色/配色风格/玻璃/字号上限，缓存树
    // 颜色与字号停在旧主题；不含镜像/加速线路时改镜像设置
    // 图片链仍走旧线路。markdown 本体单独 == 比对，不靠
    // hashCode+长度（碰撞会显示旧文）。
    final scheme = context.colorScheme;
    final settings = widget.state.settings;
    final accel = Accelerator.instance;
    final rawRoute = accel.selected(AccelUse.raw);
    final key =
        '${identityHashCode(widget.state)}'
        '|${widget.repoFullName}|${widget.branch}'
        '|${scheme.brightness}|${scheme.primary.toARGB32()}'
        '|${scheme.surfaceContainer.toARGB32()}'
        '|${scheme.onSurface.toARGB32()}'
        '|${scheme.onSurfaceVariant.toARGB32()}'
        '|${scheme.outlineVariant.toARGB32()}'
        '|${settings.themeMode}|${settings.seedColor}'
        '|${settings.colorStyle}|${settings.glass}'
        '|${settings.maxTextScale}'
        '|${MediaQuery.textScalerOf(context).scale(1)}'
        '|${settings.mirrorEnabled}|${settings.mirrorTemplate}'
        '|${accel.enabled}|${accel.mirrorMasterEnabled}'
        '|${rawRoute.id}|${rawRoute.template}'
        '|${L10n.effective}';
    if (_tree == null || key != _treeKey || widget.markdown != _treeMarkdown) {
      for (final r in _recognizers) {
        r.dispose();
      }
      _recognizers.clear();
      _treeKey = key;
      _treeMarkdown = widget.markdown;
      _tree = _MarkdownBody(
        markdown: widget.markdown,
        state: widget.state,
        repoFullName: widget.repoFullName,
        branch: widget.branch,
        depth: 0,
        recognizers: _recognizers,
      );
    }
    return _tree!;
  }
}

/// 图片竞速链状态件：对冲竞速（同头像链口径）——首路
/// 立即、后路错峰 1.2s/2.5s 并行跟上，首成功胜出显示，
/// 不再串行每路等满 20 秒才换路（详情图长时间看不到的
/// 根因：wsrv 不通时占位要等 20 秒才轮到镜像/原址）。
/// wsrv 记账每候选至多一次；单路 20 秒无结果判失败，
/// 全部失败落失败占位。下载在跑时界面让路不对冲，
/// 只失败换路不抢下载带宽。
class _ChainImage extends StatefulWidget {
  const _ChainImage({
    required this.chain,
    required this.loadingBuilder,
    required this.failureBuilder,
    this.height,
    this.width,
  });

  final List<String> chain;
  final Widget Function(BuildContext context, Widget child, bool loaded)
  loadingBuilder;
  final Widget Function(BuildContext context) failureBuilder;
  final double? height;
  final double? width;

  /// 单候选等待上限：超时判该路失败（慢网大图给足时间，
  /// 又不让挂死的线路永久占住占位）。
  static const attemptTimeout = Duration(seconds: 20);

  /// 对冲错峰：第二路 1.2s、第三路起 2.5s 后跟上。
  static Duration hedgeDelay(int index) => index <= 1
      ? const Duration(milliseconds: 1200)
      : const Duration(milliseconds: 2500);

  @override
  State<_ChainImage> createState() => _ChainImageState();
}

class _ChainImageState extends State<_ChainImage> {
  final Set<int> _launched = {};
  final Set<int> _failed = {};
  final List<Timer> _timers = [];
  int? _winner;
  bool _wsrvOutcomeRecorded = false;

  bool get _exhausted =>
      _winner == null &&
      widget.chain.isNotEmpty &&
      _failed.length >= widget.chain.length;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(_ChainImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 链内容真变（换图/换镜像/熔断状态变）才从头竞速；
    // 主题等无关重建链字符串不变，不重发请求不重复记账。
    if (widget.chain.join('\n') != oldWidget.chain.join('\n')) {
      _reset();
      _start();
    }
  }

  @override
  void dispose() {
    for (final t in _timers) {
      t.cancel();
    }
    super.dispose();
  }

  void _reset() {
    for (final t in _timers) {
      t.cancel();
    }
    _timers.clear();
    _launched.clear();
    _failed.clear();
    _winner = null;
    _wsrvOutcomeRecorded = false;
  }

  void _start() {
    if (widget.chain.isEmpty) return;
    _launch(0);
    // 下载在跑界面让路：不对冲并行，前路失败才换路。
    if (NetworkQoS.uiShouldYield) return;
    for (var i = 1; i < widget.chain.length; i++) {
      _timers.add(
        Timer(_ChainImage.hedgeDelay(i), () {
          if (mounted && _winner == null) _launch(i);
        }),
      );
    }
  }

  void _launch(int index) {
    if (!mounted || _winner != null || _launched.contains(index)) return;
    if (Uri.tryParse(widget.chain[index])?.host == 'wsrv.nl') {
      WsrvGate.instance.recordRequest();
    }
    setState(() => _launched.add(index));
    _timers.add(Timer(_ChainImage.attemptTimeout, () => _fail(index)));
  }

  void _recordWsrv(int index, {required bool success}) {
    if (_wsrvOutcomeRecorded) return;
    if (Uri.tryParse(widget.chain[index])?.host != 'wsrv.nl') return;
    _wsrvOutcomeRecorded = true;
    if (success) {
      WsrvGate.instance.recordSuccess();
    } else {
      WsrvGate.instance.recordFailure();
    }
  }

  void _succeed(int index) {
    if (!mounted || _winner != null || _failed.contains(index)) return;
    _recordWsrv(index, success: true);
    // loadingBuilder 在 build 期回调：post-frame 再 setState。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _winner == null) setState(() => _winner = index);
    });
  }

  void _fail(int index) {
    if (!mounted || _winner != null || _failed.contains(index)) return;
    _recordWsrv(index, success: false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _winner != null || _failed.contains(index)) return;
      setState(() => _failed.add(index));
      // 前路失败立即启动下一未启动路，不空等错峰。
      for (var i = 0; i < widget.chain.length; i++) {
        if (!_launched.contains(i)) {
          _launch(i);
          break;
        }
      }
    });
  }

  Widget _attempt(int index) {
    final candidate = widget.chain[index];
    return Image.network(
      candidate,
      key: ValueKey(candidate),
      height: widget.height,
      width: widget.width,
      fit: BoxFit.contain,
      loadingBuilder: (context, child, progress) {
        if (progress == null) _succeed(index);
        return child;
      },
      errorBuilder: (context, error, stack) {
        _fail(index);
        return const SizedBox.shrink();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.chain.isEmpty || _exhausted) {
      return widget.failureBuilder(context);
    }
    final winner = _winner;
    if (winner != null) {
      return widget.loadingBuilder(context, _attempt(winner), true);
    }
    // 未胜出：占位在前，各路图片离屏加载竞速，首成功切换。
    return Stack(
      children: [
        widget.loadingBuilder(context, const SizedBox.shrink(), false),
        for (final i in _launched)
          if (!_failed.contains(i)) Offstage(child: _attempt(i)),
      ],
    );
  }
}

class _MarkdownBody extends StatelessWidget {
  const _MarkdownBody({
    required this.markdown,
    required this.state,
    required this.repoFullName,
    required this.branch,
    required this.depth,
    required this.recognizers,
  });

  final String markdown;
  final AppState state;
  final String? repoFullName;
  final String? branch;
  final int depth;
  final List<TapGestureRecognizer> recognizers;

  @override
  Widget build(BuildContext context) {
    final blocks = _parseBlocks(markdown);
    if (blocks.isEmpty) {
      return Text(
        tr('（无内容）', '(No content)'),
        style: AppTextStyle.body
            .of(context)
            .copyWith(color: context.colorScheme.onSurfaceVariant),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < blocks.length; i++) ...[
          if (i > 0)
            SizedBox(
              height: blocks[i].kind == _BlockKind.heading
                  ? AppSpace.xl
                  : AppSpace.md,
            ),
          _blockWidget(context, blocks[i]),
        ],
      ],
    );
  }

  Widget _blockWidget(BuildContext context, _Block block) {
    final scheme = context.colorScheme;
    switch (block.kind) {
      case _BlockKind.heading:
        final style = switch (block.level) {
          1 => AppTextStyle.title2.of(context, emphasized: true),
          2 => AppTextStyle.title3.of(context, emphasized: true),
          3 => AppTextStyle.headline.of(context, emphasized: true),
          _ => AppTextStyle.subheadline.of(context, emphasized: true),
        };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text.rich(
              TextSpan(children: _inline(context, block.text, style)),
              style: style,
            ),
            if (block.level <= 2) ...[
              const SizedBox(height: AppSpace.sm),
              Container(
                height: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.5),
              ),
            ],
          ],
        );
      case _BlockKind.paragraph:
        final style = AppTextStyle.body.of(context);
        return Text.rich(
          TextSpan(children: _inline(context, block.text, style)),
          style: style,
        );
      case _BlockKind.code:
        return Container(
          decoration: ShapeDecoration(
            color: scheme.surfaceContainer,
            shape: AppShape.sm,
          ),
          padding: const EdgeInsets.all(12),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            // IntrinsicWidth 给 SelectableText 有限宽，
            // 否则横向滚动+纵向滚动嵌套时 RenderEditable 无限宽崩。
            child: IntrinsicWidth(
              child: SelectableText(
                block.text,
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(fontFamily: 'monospace', color: scheme.onSurface),
              ),
            ),
          ),
        );
      case _BlockKind.quote:
        // 引用内递归渲染（深度封顶防嵌套引用爆栈），左竖线+弱化色。
        return Container(
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(color: scheme.outlineVariant, width: 3),
            ),
          ),
          padding: const EdgeInsets.only(left: 12, top: 4, bottom: 4),
          child: depth >= 3
              ? Text(
                  block.text,
                  style: AppTextStyle.body
                      .of(context)
                      .copyWith(color: scheme.onSurfaceVariant),
                )
              : _MarkdownBody(
                  markdown: block.text,
                  state: state,
                  repoFullName: repoFullName,
                  branch: branch,
                  depth: depth + 1,
                  recognizers: recognizers,
                ),
        );
      case _BlockKind.list:
        final style = AppTextStyle.body.of(context);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final item in block.items)
              Padding(
                padding: EdgeInsets.only(
                  left: item.indent * AppSpace.xl,
                  bottom: 4,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 26,
                      child: item.checked != null
                          ? Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: _TaskBox(checked: item.checked!),
                            )
                          : Text(
                              item.marker,
                              style: style.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                    ),
                    Expanded(
                      child: Text.rich(
                        TextSpan(children: _inline(context, item.text, style)),
                        style: style,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      case _BlockKind.table:
        return _tableWidget(context, block);
      case _BlockKind.image:
        if (block.images.length == 1) {
          return _imageWidget(context, block.images.first, block: true);
        }
        // 多图：全是徽章/SVG 才横向流式；含截图等普通图
        // 逐张整宽竖排展示，不再挤成小图看不清。
        final allBadges = block.images.every(
          (img) =>
              _isSvgUrl(img.url) ||
              (img.linkUrl != null && img.linkUrl!.isNotEmpty),
        );
        if (allBadges) {
          return Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final img in block.images)
                _imageWidget(context, img, block: false),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < block.images.length; i++) ...[
              if (i > 0) const SizedBox(height: AppSpace.md),
              _imageWidget(context, block.images[i], block: true),
            ],
          ],
        );
      case _BlockKind.divider:
        return Container(
          height: 1,
          color: scheme.outlineVariant.withValues(alpha: 0.5),
        );
    }
  }

  Widget _tableWidget(BuildContext context, _Block block) {
    final scheme = context.colorScheme;
    final headStyle = AppTextStyle.subheadline.of(context, emphasized: true);
    final cellStyle = AppTextStyle.subheadline.of(context);
    Widget cell(String text, TextStyle style, int col) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Text.rich(
        TextSpan(children: _inline(context, text, style)),
        style: style,
        textAlign: col < block.aligns.length
            ? block.aligns[col]
            : TextAlign.left,
      ),
    );
    return Container(
      decoration: ShapeDecoration(
        shape: AppShape.sm.copyWith(
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder.symmetric(
            inside: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.4),
            ),
          ),
          children: [
            for (var r = 0; r < block.rows.length; r++)
              TableRow(
                decoration: r == 0
                    ? BoxDecoration(color: scheme.surfaceContainer)
                    : null,
                children: [
                  for (var c = 0; c < block.rows[r].length; c++)
                    cell(block.rows[r][c], r == 0 ? headStyle : cellStyle, c),
                ],
              ),
          ],
        ),
      ),
    );
  }

  /// 是否 SVG 图（徽章多为 SVG，Flutter Image 无法解码）：
  /// .svg 后缀、format=svg、shields.io 默认 SVG 都算，
  /// 直接显示可点 alt 占位，不等解码失败。
  static bool _isSvgUrl(String url) {
    final lower = url.trim().toLowerCase();
    if (lower.startsWith('data:image/svg')) return true;
    final uri = Uri.tryParse(lower);
    final path = uri?.path ?? lower;
    if (path.endsWith('.svg')) return true;
    if ((uri?.query ?? '').contains('format=svg')) return true;
    final host = uri?.host ?? '';
    return host == 'img.shields.io' || host == 'shields.io';
  }

  /// 徽章/SVG 占位小片：显示 alt 文案，可点（外链优先），
  /// 不白屏、不丢链接。
  Widget _badgeChip(BuildContext context, String alt, VoidCallback? onTap) {
    final scheme = context.colorScheme;
    final label = alt.isNotEmpty ? alt : tr('徽章', 'Badge');
    // prism TonalChip 现成件，不手拼容器。
    return Semantics(
      button: onTap != null,
      label: label,
      onTap: onTap,
      child: TonalChip(
        label: label,
        color: scheme.surfaceContainer,
        foregroundColor: scheme.primary,
        onPressed: onTap,
      ),
    );
  }

  /// 图片：相对路径补 raw 后经 Accelerator.rawUrl 改写；
  /// 加载中/失败都有占位（弱网不白屏）。嵌套徽章点按走
  /// 外链，普通图片点按看原图；SVG 徽章直接 alt 占位
  /// 可点，不等解码失败、保留外链。
  Widget _imageWidget(
    BuildContext context,
    ({String alt, String url, String? linkUrl}) img, {
    required bool block,
  }) {
    final scheme = context.colorScheme;
    final resolved = _resolveImageUrl(img.url);
    final linkUrl = img.linkUrl;
    void onTapTarget() {
      tapHaptic();
      if (linkUrl != null && linkUrl.isNotEmpty) {
        _onLink(context, linkUrl);
      } else if (resolved != null) {
        _showImageViewer(context, resolved, img.alt);
      }
    }

    Widget placeholder(String label) => Container(
      constraints: BoxConstraints(
        minHeight: block ? 90 : 28,
        minWidth: block ? double.infinity : 72,
      ),
      decoration: ShapeDecoration(
        color: scheme.surfaceContainer,
        shape: AppShape.sm,
      ),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(12),
      child: Text(
        label,
        textAlign: TextAlign.center,
        style: AppTextStyle.footnote
            .of(context)
            .copyWith(color: scheme.onSurfaceVariant),
      ),
    );
    if (_isSvgUrl(img.url) || (resolved != null && _isSvgUrl(resolved))) {
      final chip = _badgeChip(context, img.alt, onTapTarget);
      return block ? Align(alignment: Alignment.centerLeft, child: chip) : chip;
    }
    if (resolved == null) {
      // 图片地址补不全但有外链：占位仍可点走外链。
      if (linkUrl != null && linkUrl.isNotEmpty) {
        final chip = _badgeChip(context, img.alt, onTapTarget);
        return block
            ? Align(alignment: Alignment.centerLeft, child: chip)
            : chip;
      }
      return placeholder(
        img.alt.isNotEmpty
            ? tr('图片：${img.alt}', 'Image: ${img.alt}')
            : tr('图片无法显示', 'Image unavailable'),
      );
    }
    // v1.6.2.0 图片竞速链（默认开）：wsrv 缩图 WebP
    // （门控熔断、SVG/private 不走）→ 加速镜像 → 原址，
    // 逐路失败自动回退；块图按 1080px 治理尺寸不拉原图。
    final chain = imageRaceUrls(
      resolved,
      width: block ? 1080 : 440,
      accelerated: Accelerator.instance.rawUrl(resolved),
      wsrvAllowed: WsrvGate.instance.allow(),
    );
    // 记账与推进在 _ChainImage 状态内一次完成，不在 build 里
    // 反复 recordRequest/recordSuccess/recordFailure 污染
    // wsrv 熔断（重建几次就误熔断，审计 P2）。
    final image = _ChainImage(
      chain: chain,
      width: block ? double.infinity : null,
      loadingBuilder: (context, child, loaded) =>
          loaded ? child : placeholder(tr('图片加载中…', 'Loading image…')),
      failureBuilder: (context) => placeholder(
        img.alt.isNotEmpty
            ? tr('图片加载失败：${img.alt}', 'Image failed: ${img.alt}')
            : tr('图片加载失败', 'Image failed to load'),
      ),
    );
    return Semantics(
      image: true,
      button: linkUrl != null && linkUrl.isNotEmpty,
      label: img.alt.isNotEmpty ? img.alt : tr('图片', 'Image'),
      child: GestureDetector(
        onTap: onTapTarget,
        child: ClipPath(
          clipper: const ShapeBorderClipper(shape: AppShape.sm),
          child: block
              ? ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.8,
                  ),
                  child: image,
                )
              : ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxHeight: 64,
                    maxWidth: 220,
                  ),
                  child: image,
                ),
        ),
      ),
    );
  }

  /// 点按放大查看：全屏 InteractiveViewer 双指缩放/拖动，
  /// 走图片竞速链拉大图，不跳浏览器。
  void _showImageViewer(BuildContext context, String resolved, String alt) {
    final chain = imageRaceUrls(
      resolved,
      width: 2048,
      accelerated: Accelerator.instance.rawUrl(resolved),
      wsrvAllowed: WsrvGate.instance.allow(),
    );
    pushPage(
      context,
      () => PrismScaffold(
        bar: prismBar(
          context,
          AppBar(
            leading: IconButton(
              onPressed: () => Navigator.of(context).pop(),
              icon: const GlyphIcon(Glyphs.close),
              tooltip: tr('关闭', 'Close'),
            ),
            title: Text(
              alt.isNotEmpty ? alt : tr('图片', 'Image'),
              maxLines: 2,
              softWrap: true,
            ),
            centerTitle: true,
          ),
        ),
        body: InteractiveViewer(
          minScale: 1,
          maxScale: 6,
          child: Center(
            child: _ChainImage(
              chain: chain,
              width: double.infinity,
              loadingBuilder: (context, child, loaded) => loaded
                  ? child
                  : Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(tr('图片加载中…', 'Loading image…')),
                    ),
              failureBuilder: (context) => Padding(
                padding: const EdgeInsets.all(24),
                child: Text(tr('图片加载失败', 'Image failed to load')),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String? _resolveImageUrl(String url) {
    var u = url.trim();
    if (u.isEmpty) return null;
    if (u.startsWith('//')) u = 'https:$u';
    final uri = Uri.tryParse(u);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      // github.com/o/r/blob/branch/path 形式的图片链接转 raw。
      if (uri.host.toLowerCase() == 'github.com') {
        final seg = uri.pathSegments;
        if (seg.length >= 5 && seg[2] == 'blob') {
          return 'https://raw.githubusercontent.com/'
              '${seg[0]}/${seg[1]}/${seg.sublist(3).join('/')}';
        }
      }
      return u;
    }
    // 相对路径：按仓库 raw 补全（分支缺省 HEAD）。
    final repo = repoFullName;
    if (repo == null || !repo.contains('/')) return null;
    // ../、./、/ 前缀按仓库根归一（README 多在根目录，
    // 旧实现 ../ 会把分支段吃掉导致 raw 地址错误）。
    var path = u;
    while (path.startsWith('../') ||
        path.startsWith('./') ||
        path.startsWith('/')) {
      path = path.replaceFirst(RegExp(r'^(\.\./|\./|/)'), '');
    }
    return 'https://raw.githubusercontent.com/$repo/'
        '${branch == null || branch!.isEmpty ? 'HEAD' : branch}/$path';
  }

  void _onLink(BuildContext context, String rawUrl) {
    var url = rawUrl.trim();
    if (url.isEmpty) return;
    if (url.startsWith('#')) {
      showBanner(
        context,
        tr('页内锚点暂不支持跳转', 'In-page anchors are not supported yet'),
      );
      return;
    }
    if (url.startsWith('//')) url = 'https:$url';
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme.isEmpty) {
      // 相对链接按仓库 blob 页补全，再走 openWeb 兜底。
      final repo = repoFullName;
      if (repo == null || !repo.contains('/')) {
        showBanner(
          context,
          tr('链接无法打开：$url', 'Cannot open link: $url'),
          error: true,
        );
        return;
      }
      final path = url.replaceFirst(RegExp(r'^\.?/'), '');
      url =
          'https://github.com/$repo/blob/'
          '${branch == null || branch!.isEmpty ? 'HEAD' : branch}/$path';
    }
    if (_isDownloadAsset(url)) {
      // 下载资产不裸下：走详情页版本区才有镜像/识别/签名口径。
      showBanner(
        context,
        tr(
          '这是下载文件，请在应用详情页的版本区下载，不要裸链下载',
          'This is a download file — download it from the versions section on the app detail page',
        ),
      );
      return;
    }
    tapHaptic();
    openWeb(context, state, url);
  }

  static bool _isDownloadAsset(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    if (host == 'objects.githubusercontent.com' ||
        host == 'release-assets.githubusercontent.com') {
      return true;
    }
    final path = uri.path.toLowerCase();
    if (path.contains('/releases/download/')) return true;
    const exts = [
      '.apk',
      '.aab',
      '.apks',
      '.xapk',
      '.ipa',
      '.zip',
      '.tar.gz',
      '.tgz',
      '.7z',
      '.rar',
      '.exe',
      '.msi',
      '.dmg',
      '.pkg',
      '.deb',
      '.rpm',
      '.appimage',
    ];
    return exts.any(path.endsWith);
  }

  static final _inlinePattern = RegExp(
    r'(`+)([\s\S]+?)\1' // 1,2 行内代码
    // 3,4 HTML 徽章 <a href><img></a>、5 HTML img：
    // 排在标签剥离之前，保留外链与 alt。
    r'''|<a[^>]*\bhref\s*=\s*["']([^"']+)["'][^>]*>\s*<img([^>]*)>\s*</a>'''
    r'|<img([^>]*)>'
    // 6,7,8 嵌套徽章 [![alt](img)](url)：必须排在图片/
    // 链接之前，否则会被拆成链接+残文乱码且丢外链。
    r'|\[!\[([^\]]*)\]\(([^)\s]+)(?:\s+["'
    "'"
    r'][^"'
    "'"
    r']*["'
    "'"
    r'])?\)\]\(([^)\s]+)(?:\s+["'
    "'"
    r'][^"'
    "'"
    r']*["'
    "'"
    r'])?\)'
    r'|!\[([^\]]*)\]\(([^)\s]+)(?:\s+["'
    "'"
    r'][^"'
    "'"
    r']*["'
    "'"
    r'])?\)' // 9,10 图片
    r'|\[([^\]]+)\]\(([^)\s]+)(?:\s+["'
    "'"
    r'][^"'
    "'"
    r']*["'
    "'"
    r'])?\)' // 11,12 链接
    r'|\*\*([\s\S]+?)\*\*' // 13 粗体
    r'|__([\s\S]+?)__' // 14 粗体
    r'|~~([\s\S]+?)~~' // 15 删除线
    r'|\*([^*\n]+?)\*' // 16 斜体
    r'|_([^_\n]+?)_' // 17 斜体（下划线，词内不生效见下）
    r'|<((?:https?|mailto):[^>\s]+)>' // 18 自动链接
    r'|(https?://[^\s<>()\[\]]+)' // 19 裸链接
    r'|<br\s*/?>' // 换行
    r'|<[^>]+>', // HTML 标签剥离（内文保留）
  );

  List<InlineSpan> _inline(
    BuildContext context,
    String text,
    TextStyle base, {
    int depth = 0,
  }) {
    final scheme = context.colorScheme;
    final spans = <InlineSpan>[];
    var last = 0;
    void plain(String s) {
      if (s.isEmpty) return;
      spans.add(TextSpan(text: _decodeEntities(s), style: base));
    }

    // 段内图片/嵌套徽章：SVG 或地址补不全直接可点 alt
    // 占位；点按外链优先（嵌套徽章保留外链），无外链
    // 看原图；加载失败同样落 alt 占位不丢链接。
    InlineSpan imageSpan(String alt, String imgUrl, String? linkUrl) {
      final resolved = _resolveImageUrl(imgUrl);
      void onTap() {
        tapHaptic();
        if (linkUrl != null && linkUrl.isNotEmpty) {
          _onLink(context, linkUrl);
        } else if (resolved != null) {
          _showImageViewer(context, resolved, alt);
        }
      }

      final chipLabel = alt.isNotEmpty
          ? alt
          : linkUrl != null
          ? ''
          : tr('[图片]', '[image]');
      if (resolved == null || _isSvgUrl(imgUrl) || _isSvgUrl(resolved)) {
        return WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: _badgeChip(context, chipLabel, onTap),
        );
      }
      return WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: GestureDetector(
          onTap: onTap,
          // v1.6.2.0 行内图同样走 wsrv→镜像→原址链
          // （40px 缩略治理，SVG 已在上方走徽章占位）；
          // 记账在 _ChainImage 状态内，不污染 build。
          child: _ChainImage(
            chain: imageRaceUrls(
              resolved,
              width: 160,
              accelerated: Accelerator.instance.rawUrl(resolved),
              wsrvAllowed: WsrvGate.instance.allow(),
            ),
            height: 20,
            loadingBuilder: (context, child, loaded) => child,
            failureBuilder: (context) => _badgeChip(context, chipLabel, onTap),
          ),
        ),
      );
    }

    for (final m in _inlinePattern.allMatches(text)) {
      plain(text.substring(last, m.start));
      last = m.end;
      if (m.group(2) != null) {
        spans.add(
          TextSpan(
            text: m.group(2),
            style: base.copyWith(
              fontFamily: 'monospace',
              fontSize: (base.fontSize ?? 17) * 0.92,
              backgroundColor: scheme.surfaceContainer,
            ),
          ),
        );
      } else if (m.group(4) != null) {
        // HTML 徽章 <a href><img></a>：保留外链与 alt。
        final attrs = m.group(4)!;
        spans.add(
          imageSpan(
            _htmlAttr(attrs, 'alt'),
            _htmlAttr(attrs, 'src'),
            m.group(3),
          ),
        );
      } else if (m.group(5) != null) {
        final attrs = m.group(5)!;
        spans.add(
          imageSpan(_htmlAttr(attrs, 'alt'), _htmlAttr(attrs, 'src'), null),
        );
      } else if (m.group(8) != null) {
        // 嵌套徽章 [![alt](img)](url)：保留外链不乱码。
        spans.add(imageSpan(m.group(6) ?? '', m.group(7)!, m.group(8)));
      } else if (m.group(10) != null) {
        spans.add(imageSpan(m.group(9) ?? '', m.group(10)!, null));
      } else if (m.group(12) != null ||
          m.group(18) != null ||
          m.group(19) != null) {
        final url = m.group(12) ?? m.group(18) ?? m.group(19)!;
        final label = m.group(11) ?? url;
        final recognizer = TapGestureRecognizer()
          ..onTap = () => _onLink(context, url);
        recognizers.add(recognizer);
        final linkStyle = base.copyWith(
          color: scheme.primary,
          decoration: TextDecoration.underline,
          decorationColor: scheme.primary.withValues(alpha: 0.5),
        );
        spans.add(
          TextSpan(
            children: depth >= 4
                ? [TextSpan(text: _decodeEntities(label), style: linkStyle)]
                : _inline(context, label, linkStyle, depth: depth + 1)
                      .map(
                        (s) => s is TextSpan
                            ? TextSpan(
                                text: s.text,
                                style: s.style ?? linkStyle,
                                children: s.children,
                                recognizer: recognizer,
                              )
                            : s,
                      )
                      .toList(),
            recognizer: recognizer,
          ),
        );
      } else if (m.group(13) != null || m.group(14) != null) {
        final inner = m.group(13) ?? m.group(14)!;
        spans.addAll(
          _inline(
            context,
            inner,
            base.copyWith(fontWeight: FontWeight.w700),
            depth: depth + 1,
          ),
        );
      } else if (m.group(15) != null) {
        spans.addAll(
          _inline(
            context,
            m.group(15)!,
            base.copyWith(decoration: TextDecoration.lineThrough),
            depth: depth + 1,
          ),
        );
      } else if (m.group(16) != null) {
        spans.addAll(
          _inline(
            context,
            m.group(16)!,
            base.copyWith(fontStyle: FontStyle.italic),
            depth: depth + 1,
          ),
        );
      } else if (m.group(17) != null) {
        // 下划线斜体仅词边界生效，snake_case 不误伤。
        final before = m.start > 0 ? text[m.start - 1] : ' ';
        final after = m.end < text.length ? text[m.end] : ' ';
        final wordChar = RegExp(r'[A-Za-z0-9_]');
        if (wordChar.hasMatch(before) || wordChar.hasMatch(after)) {
          plain(m.group(0)!);
        } else {
          spans.addAll(
            _inline(
              context,
              m.group(17)!,
              base.copyWith(fontStyle: FontStyle.italic),
              depth: depth + 1,
            ),
          );
        }
      } else if (m.group(0)!.toLowerCase().startsWith('<br')) {
        spans.add(const TextSpan(text: '\n'));
      }
      // 其余 HTML 标签直接剥离，内文由 plain 段保留。
    }
    plain(text.substring(last));
    return spans;
  }

  static String _decodeEntities(String s) => s
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&');
}

/// 任务列表复选框：prism Checkbox 现成件，18px 标记槽内
/// 缩放贴合行高；只读展示 IgnorePointer 不假装可点。
class _TaskBox extends StatelessWidget {
  const _TaskBox({required this.checked});

  final bool checked;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 18,
      height: 18,
      child: FittedBox(
        fit: BoxFit.contain,
        child: IgnorePointer(
          child: Checkbox(value: checked, onChanged: (_) {}),
        ),
      ),
    );
  }
}

enum _BlockKind { heading, paragraph, code, quote, list, table, image, divider }

class _ListItem {
  const _ListItem({
    required this.indent,
    required this.marker,
    required this.checked,
    required this.text,
  });

  final int indent;
  final String marker;

  /// 非任务项为 null；任务项 true/false。
  final bool? checked;
  final String text;
}

class _Block {
  const _Block(
    this.kind, {
    this.level = 0,
    this.text = '',
    this.items = const [],
    this.rows = const [],
    this.aligns = const [],
    this.images = const [],
  });

  final _BlockKind kind;

  /// 标题级别（heading 用）。
  final int level;
  final String text;
  final List<_ListItem> items;
  final List<List<String>> rows;
  final List<TextAlign> aligns;

  /// 图片列表；[linkUrl] 为嵌套徽章 `[![alt](img)](url)`
  /// 的外链（无外链为 null），点图/占位走外链不丢。
  final List<({String alt, String url, String? linkUrl})> images;
}

final _fenceRe = RegExp(r'^\s*(```+|~~~+)\s*(\S*)\s*$');
final _headingRe = RegExp(r'^(#{1,6})\s+(.*?)\s*#*\s*$');
final _dividerRe = RegExp(r'^\s*([-*_])(\s*\1){2,}\s*$');
final _quoteRe = RegExp(r'^\s*>\s?');
final _listRe = RegExp(r'^(\s*)([-*+]|\d+[.)])\s+(.*)$');
final _taskRe = RegExp(r'^\[([ xX])\]\s+(.*)$');
final _htmlImgRe = RegExp(
  r'''<img[^>]*\bsrc\s*=\s*(?:["']([^"']+)["']|([^\s>]+))[^>]*>''',
  caseSensitive: false,
);

/// picture/source srcset：
/// 取 srcset 第一候选（无 img 兜底时图不丢）。
final _htmlSourceRe = RegExp(
  r'''<source[^>]*\bsrcset\s*=\s*["']([^"'\s,]+)[^"']*["'][^>]*>''',
  caseSensitive: false,
);
final _mdImageRe = RegExp(
  r'!\[([^\]]*)\]\(([^)\s]+)(?:\s+["'
  "'"
  r'][^"'
  "'"
  r']*["'
  "'"
  r'])?\)',
);

/// 嵌套徽章 [![alt](img)](url)：外链单独捕获保留。
final _mdBadgeRe = RegExp(
  r'\[!\[([^\]]*)\]\(([^)\s]+)(?:\s+["'
  "'"
  r'][^"'
  "'"
  r']*["'
  "'"
  r'])?\)\]\(([^)\s]+)(?:\s+["'
  "'"
  r'][^"'
  "'"
  r']*["'
  "'"
  r'])?\)',
);

/// HTML 徽章 <a href="url"><img ...></a>：外链+img 属性。
final _htmlBadgeRe = RegExp(
  r'''<a[^>]*\bhref\s*=\s*["']([^"']+)["'][^>]*>\s*<img([^>]*)>\s*</a>''',
  caseSensitive: false,
);

String _htmlAttr(String attrs, String name) {
  final quoted = RegExp(
    '\\b$name\\s*=\\s*["\']([^"\']*)["\']',
    caseSensitive: false,
  ).firstMatch(attrs);
  if (quoted != null) return quoted.group(1) ?? '';
  // 无引号属性 src=https://… 同样认。
  final bare = RegExp(
    '\\b$name\\s*=\\s*([^\\s>]+)',
    caseSensitive: false,
  ).firstMatch(attrs);
  return bare?.group(1) ?? '';
}

bool _isTableSeparator(String line) {
  final t = line.trim();
  if (!t.contains('|') && !t.contains('-')) return false;
  final cells = _splitTableRow(t);
  return cells.isNotEmpty &&
      cells.every((c) => RegExp(r'^:?-{1,}:?$').hasMatch(c.trim()));
}

List<String> _splitTableRow(String line) {
  var t = line.trim();
  if (t.startsWith('|')) t = t.substring(1);
  if (t.endsWith('|')) t = t.substring(0, t.length - 1);
  return t.split('|').map((c) => c.trim()).toList();
}

List<_Block> _parseBlocks(String markdown) {
  // 引用式图片 ![alt][id] / ![id] + [id]: url 定义：
  // 先展开成行内图片再解析，定义行删除（不渲染成文字）。
  final refs = <String, String>{};
  final refDefRe = RegExp(r'^\s{0,3}\[([^\]]+)\]:\s*(\S+)', multiLine: true);
  for (final m in refDefRe.allMatches(markdown)) {
    refs[m.group(1)!.trim().toLowerCase()] = m.group(2)!;
  }
  if (refs.isNotEmpty) {
    markdown = markdown
        .replaceAllMapped(RegExp(r'!\[([^\]]*)\]\[([^\]]*)\]'), (m) {
          final id = (m.group(2)!.isEmpty ? m.group(1)! : m.group(2)!)
              .trim()
              .toLowerCase();
          final url = refs[id];
          return url == null ? m.group(0)! : '![${m.group(1)}]($url)';
        })
        .replaceAll(refDefRe, '');
  }
  final lines = markdown.replaceAll('\r\n', '\n').split('\n');
  final blocks = <_Block>[];
  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    final trimmed = line.trim();
    if (trimmed.isEmpty) {
      i++;
      continue;
    }
    // 代码块（围栏）。
    final fence = _fenceRe.firstMatch(line);
    if (fence != null) {
      final marker = fence.group(1)!;
      final buf = <String>[];
      i++;
      while (i < lines.length) {
        final close = _fenceRe.firstMatch(lines[i]);
        if (close != null && close.group(1)![0] == marker[0]) {
          i++;
          break;
        }
        buf.add(lines[i]);
        i++;
      }
      blocks.add(_Block(_BlockKind.code, text: buf.join('\n')));
      continue;
    }
    // 标题。
    final heading = _headingRe.firstMatch(trimmed);
    if (heading != null) {
      blocks.add(
        _Block(
          _BlockKind.heading,
          level: heading.group(1)!.length,
          text: heading.group(2)!,
        ),
      );
      i++;
      continue;
    }
    // 分隔线。
    if (_dividerRe.hasMatch(line)) {
      blocks.add(const _Block(_BlockKind.divider));
      i++;
      continue;
    }
    // 表格：表头行 + 分隔行 + 数据行。
    if (line.contains('|') &&
        i + 1 < lines.length &&
        _isTableSeparator(lines[i + 1])) {
      final header = _splitTableRow(line);
      final aligns = [
        for (final c in _splitTableRow(lines[i + 1]))
          if (c.startsWith(':') && c.endsWith(':'))
            TextAlign.center
          else if (c.endsWith(':'))
            TextAlign.right
          else
            TextAlign.left,
      ];
      final rows = <List<String>>[header];
      i += 2;
      while (i < lines.length &&
          lines[i].trim().isNotEmpty &&
          lines[i].contains('|')) {
        final row = _splitTableRow(lines[i]);
        // 列数对齐表头：缺补空、多截断，不崩。
        rows.add([
          for (var c = 0; c < header.length; c++) c < row.length ? row[c] : '',
        ]);
        i++;
      }
      blocks.add(_Block(_BlockKind.table, rows: rows, aligns: aligns));
      continue;
    }
    // 引用：连续 > 行合并，内文递归渲染。
    if (_quoteRe.hasMatch(line)) {
      final buf = <String>[];
      while (i < lines.length && _quoteRe.hasMatch(lines[i])) {
        buf.add(lines[i].replaceFirst(_quoteRe, ''));
        i++;
      }
      blocks.add(_Block(_BlockKind.quote, text: buf.join('\n')));
      continue;
    }
    // 列表（含任务列表、缩进嵌套、续行）。
    if (_listRe.hasMatch(line)) {
      final items = <_ListItem>[];
      while (i < lines.length) {
        final m = _listRe.firstMatch(lines[i]);
        if (m != null) {
          final indent = (m.group(1)!.length ~/ 2).clamp(0, 3);
          var text = m.group(3)!.trim();
          bool? checked;
          final task = _taskRe.firstMatch(text);
          if (task != null) {
            checked = task.group(1)!.toLowerCase() == 'x';
            text = task.group(2)!;
          }
          final marker = m.group(2)!;
          items.add(
            _ListItem(
              indent: indent,
              marker: RegExp(r'^\d').hasMatch(marker) ? marker : '•',
              checked: checked,
              text: text,
            ),
          );
          i++;
          continue;
        }
        // 缩进续行并入上一项；空行后仍是列表项则继续。
        final cur = lines[i];
        if (cur.trim().isNotEmpty &&
            RegExp(r'^\s{2,}').hasMatch(cur) &&
            items.isNotEmpty) {
          final lastItem = items.removeLast();
          items.add(
            _ListItem(
              indent: lastItem.indent,
              marker: lastItem.marker,
              checked: lastItem.checked,
              text: '${lastItem.text} ${cur.trim()}',
            ),
          );
          i++;
          continue;
        }
        break;
      }
      blocks.add(_Block(_BlockKind.list, items: items));
      continue;
    }
    // 纯图片行（Markdown 图片/嵌套徽章/HTML img/a>img）：
    // 整行只有图片与包裹链接时作图片块，嵌套徽章外链
    // 保留在 linkUrl，不渲染成链接文字冒充内容。
    final found = <(int, ({String alt, String url, String? linkUrl}))>[];
    final badgeSpans = <(int, int)>[];
    for (final m in _mdBadgeRe.allMatches(line)) {
      badgeSpans.add((m.start, m.end));
      found.add((
        m.start,
        (alt: m.group(1) ?? '', url: m.group(2)!, linkUrl: m.group(3)),
      ));
    }
    for (final m in _htmlBadgeRe.allMatches(line)) {
      final src = _htmlAttr(m.group(2)!, 'src');
      if (src.isEmpty) continue;
      badgeSpans.add((m.start, m.end));
      found.add((
        m.start,
        (alt: _htmlAttr(m.group(2)!, 'alt'), url: src, linkUrl: m.group(1)),
      ));
    }
    bool inBadge(int start) =>
        badgeSpans.any((span) => start >= span.$1 && start < span.$2);
    for (final m in _mdImageRe.allMatches(line)) {
      if (inBadge(m.start)) continue;
      found.add((
        m.start,
        (alt: m.group(1) ?? '', url: m.group(2)!, linkUrl: null),
      ));
    }
    for (final m in _htmlImgRe.allMatches(line)) {
      if (inBadge(m.start)) continue;
      final src = m.group(1) ?? m.group(2) ?? '';
      if (src.isNotEmpty) {
        found.add((m.start, (alt: '', url: src, linkUrl: null)));
      }
    }
    // picture/source：同行已有 img 时以 img 为准不重复。
    if (found.isEmpty) {
      for (final m in _htmlSourceRe.allMatches(line)) {
        found.add((m.start, (alt: '', url: m.group(1)!, linkUrl: null)));
      }
    }
    found.sort((a, b) => a.$1.compareTo(b.$1));
    final images = [for (final entry in found) entry.$2];
    if (images.isNotEmpty) {
      final rest = line
          .replaceAll(_mdBadgeRe, '')
          .replaceAll(_htmlBadgeRe, '')
          .replaceAll(_mdImageRe, '')
          .replaceAll(_htmlImgRe, '')
          .replaceAll(_htmlSourceRe, '')
          .replaceAll(RegExp(r'\[[^\]]*\]\([^)]*\)'), '')
          .replaceAll(RegExp(r'<[^>]+>'), '')
          .trim();
      if (rest.isEmpty) {
        blocks.add(_Block(_BlockKind.image, images: images));
        i++;
        continue;
      }
    }
    // 段落：收集到空行或下一块起始。
    final buf = <String>[trimmed];
    i++;
    while (i < lines.length) {
      final next = lines[i];
      if (next.trim().isEmpty ||
          _fenceRe.hasMatch(next) ||
          _headingRe.hasMatch(next.trim()) ||
          _dividerRe.hasMatch(next) ||
          _quoteRe.hasMatch(next) ||
          _listRe.hasMatch(next) ||
          (next.contains('|') &&
              i + 1 < lines.length &&
              _isTableSeparator(lines[i + 1]))) {
        break;
      }
      buf.add(next.trim());
      i++;
    }
    blocks.add(_Block(_BlockKind.paragraph, text: buf.join(' ')));
  }
  return blocks;
}

// ---- Markdown 翻译（结构占位保护） ----

/// 占位符抽取：代码块/行内代码/链接地址/HTML 标签/裸链接/
/// @提及/#编号/CVE/GHSA/版本号/任务复选框/表格分隔行先抽成
/// `⟦n⟧` 占位，译后 [restoreMarkdownPlaceholders] 还原，
/// 译文不把代码和链接译坏。链接/图片的文字部分保留可译，
/// 只保护 `](地址)` 段。
({String text, List<String> values}) protectMarkdownPlaceholders(String md) {
  final values = <String>[];
  final pattern = RegExp(
    // 原文已有的 【n】/⟦n⟧ 先保护：还原阶段会把 【n】
    // 当占位回填，不先抽走就会把原文编号串成别的内容。
    r'【\s*\d+\s*】|⟦\d+⟧'
    // 围栏代码块；未闭合围栏保护到 EOF，尾部代码不送译。
    r'|^[ \t]*(```+|~~~+)[\s\S]*?^[ \t]*\1[ \t]*$'
    r'|^[ \t]*(?:```+|~~~+)[\s\S]*'
    r'|`+[^`\n]+?`+' // 行内代码
    r'|\]\([^)\n]*\)' // 链接/图片地址段
    r'|^[ \t]*\[[^\]\n]+\]:[ \t]*\S+.*$' // 引用式链接定义行
    r'|^[ \t]*\|[ \t:|-]+$' // 表格分隔行
    r'|<[^>\n]+>' // HTML 标签（含 img src）
    r'|https?://[^\s<>()\[\]]+' // 裸链接
    r'|\bCVE-\d{4}-\d{4,}\b' // CVE 编号
    r'|\bGHSA-[0-9a-zA-Z]{4}-[0-9a-zA-Z]{4}-[0-9a-zA-Z]{4}\b' // GHSA
    r'|@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?' // @提及
    r'|#\d+' // #编号
    r'|\[[ xX]\]' // 任务复选框
    r'|\bv\d+\.\d+(?:\.\d+)?(?:[-+][0-9A-Za-z.-]+)?\b' // v版本号
    r'|\b\d+\.\d+\.\d+(?:\.\d+)?[A-Za-z]*\d*(?:[-+][0-9A-Za-z.-]+)?\b', // 版本号
    multiLine: true,
  );
  final text = md.replaceAllMapped(pattern, (m) {
    values.add(m.group(0)!);
    return '⟦${values.length - 1}⟧';
  });
  return (text: text, values: values);
}

/// 占位还原：容忍引擎把占位写成全角/带空格形态；
/// 未知编号原样保留，不编造。
String restoreMarkdownPlaceholders(String text, List<String> values) {
  return text.replaceAllMapped(RegExp(r'[⟦【]\s*(\d+)\s*[⟧】]'), (m) {
    final idx = int.tryParse(m.group(1)!) ?? -1;
    return (idx >= 0 && idx < values.length) ? values[idx] : m.group(0)!;
  });
}

/// Markdown 全文翻译：先占位保护结构（代码块/行内代码/
/// 链接/版本号等，小改进 40），再按段落分段走现有
/// [Translator]（引擎链/缓存/目标语种设置自动生效），译后
/// 还原占位。某段翻译失败或占位丢失时该段保留原文，
/// 不假成功、不译坏结构；全部失败返回原文。
/// [translateSegment] 仅供单测注入，生产走 Translator；
/// [scope]/[priority]/[cancelToken] 透传 Translator，
/// [onEngine] 回报首个成功段的引擎名（界面标注用）。
Future<String> translateMarkdown(
  String md, {
  Future<String> Function(String segment)? translateSegment,
  String scope = 'general',
  int priority = 0,
  TranslateCancelToken? cancelToken,
  void Function(String engine)? onEngine,
}) async {
  if (md.trim().isEmpty) return md;
  final protected = protectMarkdownPlaceholders(md);
  final segments = protected.text.split(RegExp(r'\n{2,}'));
  final out = <String>[];
  for (final segment in segments) {
    // 纯占位/纯符号段（代码块、徽章行等）不送译，省带宽。
    // 字母检测走 Unicode \p{L}：日/韩/俄/阿/带音标拉丁
    // 等都算可译，不只认英文与汉字。
    final letters = segment.replaceAll(RegExp(r'⟦\d+⟧'), '');
    if (!RegExp(r'\p{L}', unicode: true).hasMatch(letters)) {
      out.add(segment);
      continue;
    }
    try {
      final String translated;
      if (translateSegment != null) {
        translated = await translateSegment(segment);
      } else {
        final result = await Translator.instance.translate(
          segment,
          scope: scope,
          priority: priority,
          cancelToken: cancelToken,
        );
        onEngine?.call(result.engine);
        translated = result.text;
      }
      // 占位完整性校验：任一占位丢失则整段保留原文，
      // 宁可不译也不把代码/链接译没。
      final needed = RegExp(r'⟦(\d+)⟧')
          .allMatches(segment)
          .map((m) => m.group(1))
          .toSet();
      final present = RegExp(r'[⟦【]\s*(\d+)\s*[⟧】]')
          .allMatches(translated)
          .map((m) => m.group(1))
          .toSet();
      out.add(needed.every(present.contains) ? translated : segment);
    } on TranslateCancelledException {
      rethrow; // 页面离开/切版本取消：不吞成保留原文假完成
    } catch (_) {
      out.add(segment); // 引擎全失败：保留原文，如实不假成功
    }
  }
  return restoreMarkdownPlaceholders(out.join('\n\n'), protected.values);
}
