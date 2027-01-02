// 仓库作者头像：真图加载，骨架→真图交叉淡化，失败 glyph。
// 绝不 identicon/假头像（用户定版）。
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/avatar_cache.dart';
import 'glyphs.dart';

class RepoAvatar extends StatefulWidget {
  const RepoAvatar({
    super.key,
    required this.owner,
    this.avatarUrl,
    this.size = 40,
  });
  final String owner;
  final String? avatarUrl;
  final double size;
  @override
  State<RepoAvatar> createState() => _RepoAvatarState();
}

class _RepoAvatarState extends State<RepoAvatar> {
  Uint8List? _bytes;
  bool _failed = false;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    _bytes = AvatarCache.instance.memoryHit(widget.owner);
    if (_bytes == null) _load();
  }

  @override
  void didUpdateWidget(RepoAvatar old) {
    super.didUpdateWidget(old);
    if (old.owner != widget.owner) {
      _bytes = AvatarCache.instance.memoryHit(widget.owner);
      _failed = false;
      if (_bytes == null) _load();
    }
  }

  Future<void> _load() async {
    final gen = ++_gen;
    final owner = widget.owner;
    final bytes = await AvatarCache.instance.load(owner, widget.avatarUrl);
    if (!mounted || gen != _gen || widget.owner != owner) return;
    setState(() {
      _bytes = bytes;
      _failed = bytes == null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final radius = BorderRadius.circular(size * 0.24);
    Widget child;
    if (_bytes != null) {
      child = Image.memory(
        _bytes!,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => _glyph(context, size),
      );
    } else if (_failed) {
      child = _glyph(context, size);
    } else {
      child = SizedBox(
        width: size,
        height: size,
        child: SkeletonPill(width: size, height: size),
      );
    }
    return ClipRRect(
      borderRadius: radius,
      child: SizedBox(width: size, height: size, child: child),
    );
  }

  Widget _glyph(BuildContext context, double size) => ColoredBox(
    color: context.colorScheme.surfaceContainerHighest,
    child: Center(
      child: GlyphIcon(AppGlyphs.compass, size: size * 0.55),
    ),
  );
}
