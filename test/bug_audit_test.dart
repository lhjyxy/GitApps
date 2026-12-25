// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// 全面 bug 排查回归：链接解析形态、翻译分项默认值迁移。
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/link_parse.dart';
import 'package:gitapps/engine/settings.dart';

void main() {
  group('parseRepoLink 常见形态', () {
    test('大小写主机、中文冒号、引号、.github 仓库', () {
      expect(parseRepoLink('GITHUB.COM/lhjyxy/TROOT')?.repo, 'TROOT');
      expect(parseRepoLink('链接：https://github.com/a/b')?.owner, 'a');
      expect(parseRepoLink('"https://github.com/a/b"')?.repo, 'b');
      expect(parseRepoLink('github.com/a/.github')?.repo, '.github');
    });
    test('仿冒主机仍拒绝', () {
      expect(parseRepoLink('https://evilgithub.com/a/b'), isNull);
      expect(parseRepoLink('https://github.com.evil.com/a/b'), isNull);
    });
  });

  group('翻译分项迁移', () {
    test('旧数据各自字段为准，不被 autoTranslate 缺失强制改回', () {
      final s = AppSettings.fromJson({
        'translationSearch': false,
        'browserTranslate': false,
      });
      expect(s.translationSearch, isFalse);
      expect(s.browserTranslate, isFalse);
    });
    test('无字段时默认开', () {
      final s = AppSettings.fromJson({});
      expect(s.translationSearch, isTrue);
      expect(s.browserTranslate, isTrue);
    });
  });
}
