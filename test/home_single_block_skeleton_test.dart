// 首页一个板块 + 刷项目/相关推荐骨架填入回归。
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:gitapps/ui/repo_swipe_card.dart';
import 'package:prism_ui/prism_ui.dart';

void main() {
  test('首页完全一个板块：发现页无两页分支，搜索拉长顶部', () {
    final pages = File('lib/ui/pages.dart').readAsStringSync();
    final discover = pages.substring(
      pages.indexOf('class DiscoverPage'),
      pages.indexOf('class SearchPage'),
    );
    expect(discover.contains('TwoPaneSyncRow'), isFalse);
    expect(discover.contains('landscapeTwoPane'), isFalse);
    // 横屏头部搜索 Expanded 拉长占满剩余宽。
    expect(discover.contains('Expanded(child: searchEntry)'), isTrue);
  });

  test('刷项目与相关推荐加载中共用骨架卡后续填入', () {
    final swipe = File('lib/ui/swipe_feed.dart').readAsStringSync();
    final detail = File('lib/ui/detail.dart').readAsStringSync();
    expect(swipe.contains('RepoSwipeSkeletonCard'), isTrue);
    expect(detail.contains('RepoSwipeSkeletonCard'), isTrue);
  });

  test('收藏一板块、我的两板块、翻译摊开与集中', () {
    final pages = File('lib/ui/pages.dart').readAsStringSync();
    final fav = pages.substring(pages.indexOf('class FavoritesPage'));
    expect(fav.contains('TwoPaneSyncRow'), isFalse);
    expect(fav.contains('landscapeTwoPane'), isFalse);
    final main = File('lib/main.dart').readAsStringSync();
    // Windows 固定侧边栏：同一位置未登录收藏、登录换我的。
    expect(main.contains('state.isLoggedIn'), isTrue);
    expect(main.contains('ProfilePage(state: state)'), isTrue);
    expect(main.contains('FavoritesPage('), isTrue);
    final profile = File('lib/ui/profile.dart').readAsStringSync();
    final left = profile.substring(
      profile.indexOf('final leftSlivers'),
      profile.indexOf('final rightSlivers'),
    );
    // 个人信息/账号按键/收藏点赞切换都在第一板块。
    expect(left.contains('SegmentedControl<bool>'), isTrue);
    expect(left.contains('账号管理'), isTrue);
    final right = profile.substring(profile.indexOf('final rightSlivers'));
    expect(right.contains('repoMasonrySliver'), isTrue);
    expect(right.contains('SegmentedControl'), isFalse);
  });

  test('Windows 主页无悬浮翻译层，悬浮开关默认关', () {
    final main = File('lib/main.dart').readAsStringSync();
    final pages = File('lib/ui/pages.dart').readAsStringSync();
    // Windows 固定侧边栏+命令栏，不接安卓悬浮按钮层；
    // DiscoverPage 头部行尾插槽保留但主页不传悬浮件。
    expect(main.contains('headerTrailing:'), isFalse);
    expect(pages.contains('widget.headerTrailing!'), isTrue);
    // 默认关；旧存档已落盘 true 无迁移标记时强制关一次，
    // 标记后用户手动开保留不顶回。
    expect(AppSettings().showFloatingTopButtons, isFalse);
    expect(
      AppSettings.fromJson({'showFloatingTopButtons': true})
          .showFloatingTopButtons,
      isFalse,
    );
    expect(
      AppSettings.fromJson({
        'showFloatingTopButtons': true,
        'floatingTopButtonsDefaultOffApplied': true,
      }).showFloatingTopButtons,
      isTrue,
    );
  });

  testWidgets('骨架卡占整卡版式渲染骨架件', (tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 800,
          height: 500,
          child: RepoSwipeSkeletonCard(),
        ),
      ),
    );
    expect(find.byType(SkeletonPill), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
