import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps_windows/engine/download/mirror_catalog.dart';
import 'package:gitapps_windows/engine/download/windows_asset.dart';
import 'package:gitapps_windows/engine/github_data.dart';

void main() {
  test('151 镜像全迁入，活线默认开、死线默认关', () {
    expect(builtinMirrorCatalog.length, 151);
    expect(builtinMirrorCatalog.where((m) => m.enabled).length,
        inInclusiveRange(1, 150));
    expect(builtinMirrorCatalog.map((m) => m.id).toSet().length, 151);
  });
  test('自更新只认 Windows 包，apk 混排不选', () {
    final picked = pickBestWindowsAsset(const [
      WindowsAsset(name: 'GitApps-v1.8.0.17.apk', url: 'u1'),
      WindowsAsset(name: 'GitApps-Setup-0.6.1.exe', url: 'u2'),
    ]);
    expect(picked?.name, 'GitApps-Setup-0.6.1.exe');
    expect(
        pickBestWindowsAsset(const [
          WindowsAsset(name: 'GitApps-v1.8.0.17.apk', url: 'u1')
        ]),
        isNull);
  });
  test('GithubData 可构造（真实请求不在单测发）', () {
    expect(GithubData(), isNotNull);
  });
}
