// GitApps · 作者 lhjyxy99
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/api.dart';
import 'package:gitapps/engine/settings.dart';

void main() {
  test('搜索镜像候选：已选优先、去重、封顶6、只收{url}模板', () {
    final c = Api.instance.searchMirrorCandidates(
      preferredTemplate: 'https://gh-proxy.com/{url}',
    );
    expect(c.length, lessThanOrEqualTo(6));
    expect(c.first.urlTemplate, 'https://gh-proxy.com/{url}');
    expect(c.map((m) => m.urlTemplate).toSet().length, c.length);
    expect(c.every((m) => m.urlTemplate.contains('{url}')), isTrue);
    // 镜像 apply 正确代理 api.github.com
    expect(
      c.first.apply('https://api.github.com/search/repositories?q=troot'),
      'https://gh-proxy.com/https://api.github.com/search/repositories?q=troot',
    );
  });

  test('搜索镜像开关默认开且持久化往返', () {
    expect(AppSettings().searchMirrorAuto, isTrue);
    final s = AppSettings()..searchMirrorAuto = false;
    expect(AppSettings.fromJson(s.toJson()).searchMirrorAuto, isFalse);
    // 旧数据缺字段默认开
    expect(AppSettings.fromJson(const {}).searchMirrorAuto, isTrue);
  });
}
