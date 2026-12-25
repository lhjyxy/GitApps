// GitApps · 作者 lhjyxy99（雪鉴憬潜）
// 预览版5 UI 同步纯逻辑回归：发现 allHidden 空态判定、
// 详情版本筛选四档计数（默认 iOS 平台口径）。
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/update_logic.dart' show DownloadPlatform;
import 'package:gitapps/ui/detail.dart';
import 'package:gitapps/ui/pages.dart';

Release _release(
  String tag, {
  bool prerelease = false,
  List<String> assets = const [],
}) => Release(
  tag: tag,
  prerelease: prerelease,
  assets: [
    for (final name in assets)
      ReleaseAsset(name: name, size: 1, url: 'https://example.com/$name'),
  ],
);

void main() {
  group('discoverBodyKind', () {
    test('loading with no items is skeleton', () {
      expect(
        discoverBodyKind(
          loading: true,
          hasError: false,
          itemCount: 0,
          visibleCount: 0,
        ),
        DiscoverBodyKind.skeleton,
      );
    });
    test('error with no items is error', () {
      expect(
        discoverBodyKind(
          loading: false,
          hasError: true,
          itemCount: 0,
          visibleCount: 0,
        ),
        DiscoverBodyKind.error,
      );
    });
    test('no items is empty', () {
      expect(
        discoverBodyKind(
          loading: false,
          hasError: false,
          itemCount: 0,
          visibleCount: 0,
        ),
        DiscoverBodyKind.empty,
      );
    });
    test('all loaded hidden is allHidden, not list', () {
      expect(
        discoverBodyKind(
          loading: false,
          hasError: false,
          itemCount: 12,
          visibleCount: 0,
        ),
        DiscoverBodyKind.allHidden,
      );
    });
    test('some visible is list even while loading more', () {
      expect(
        discoverBodyKind(
          loading: true,
          hasError: false,
          itemCount: 12,
          visibleCount: 3,
        ),
        DiscoverBodyKind.list,
      );
    });
  });

  group('releaseFilterCounts', () {
    final releases = [
      _release('v2.0', assets: ['app.ipa']),
      _release('v1.9', assets: ['app.apk']),
      _release('v2.1-beta', prerelease: true, assets: ['app.tipa']),
      _release('v1.8'),
    ];
    test('four counts with default iOS platform', () {
      final counts = releaseFilterCounts(releases);
      expect(counts.all, 4);
      expect(counts.stable, 3);
      expect(counts.prerelease, 1);
      // 有 iOS 包：v2.0 (.ipa) + v2.1-beta (.tipa)，apk 不算。
      expect(counts.withPackage, 2);
    });
    test('android platform counts apk releases instead', () {
      final counts = releaseFilterCounts(
        releases,
        platform: DownloadPlatform.android,
      );
      expect(counts.withPackage, 1);
    });
    test('empty releases count zero', () {
      final counts = releaseFilterCounts(const []);
      expect(counts.all, 0);
      expect(counts.withPackage, 0);
    });
  });
}
