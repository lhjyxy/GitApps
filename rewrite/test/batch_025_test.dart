import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps_windows/engine/app_settings.dart';
import 'package:gitapps_windows/engine/avatar_cache.dart';
import 'package:gitapps_windows/engine/backup_codec.dart';
import 'package:gitapps_windows/engine/feed_logic.dart';
import 'package:gitapps_windows/engine/github_data.dart';
import 'package:gitapps_windows/ui/browser_embed.dart';
import 'package:gitapps_windows/engine/translate_recommend_auth/translate_engines.dart';

void main() {
  test('头像地址优先 API，缺失走官方 png，非 identicon', () {
    expect(avatarUrlFor('a', 'https://avatars.githubusercontent.com/u/1'),
        contains('avatars.githubusercontent.com'));
    expect(avatarUrlFor('octocat', ''), 'https://github.com/octocat.png?size=160');
    expect(avatarUrlFor('', ''), '');
    expect(avatarCacheKey(' OctoCat '), 'octocat');
  });

  test('头像只认真图片魔数', () {
    expect(isImageBytes([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0, 0, 0, 0, 0]), isTrue);
    expect(isImageBytes('<html>404</html>'.codeUnits), isFalse);
  });

  test('图形捕获不支持判定', () {
    expect(isCaptureUnsupported('GraphicsCaptureSession 0x8007041D'), isTrue);
    expect(isCaptureUnsupported('runtime missing'), isFalse);
  });

  test('备份编解码与合并，不含令牌', () {
    final s = AppSettings();
    s.ledger.favorites.add('a/b');
    s.ledger.seen.add('c/d');
    final raw = encodeBackup(s, activeAccount: 'me');
    expect(raw.contains('token'), isFalse);
    final back = decodeBackup(raw)!;
    expect(back.settings.ledger.favorites, contains('a/b'));
    expect(back.activeAccount, 'me');
    expect(decodeBackup('{"format":"x"}'), isNull);
    final cur = AppSettings();
    cur.ledger.favorites.add('e/f');
    final merged = mergeBackup(cur, back.settings);
    expect(merged.ledger.favorites, containsAll(['a/b', 'e/f']));
    expect(merged.ledger.seen, contains('c/d'));
  });

  test('刷项目未看优先、相关推荐话题加权排除自身', () {
    RepoItem r(String n, int stars, List<String> topics) => RepoItem(
        n, '', stars, 'Dart',
        owner: n.split('/').first, topics: topics);
    final feed = orderSwipeFeed([r('a/seen', 99999, []), r('b/new', 10, [])],
        seen: {'a/seen'}, boostFor: (_) => 0);
    expect(feed.first.fullName, 'b/new');
    final self = r('me/app', 100, ['windows', 'flutter']);
    final related = rankRelated(
        self,
        [self, r('x/win', 50, ['windows']), r('y/and', 5000, ['android'])],
        boostFor: (_) => 0);
    expect(related.first.fullName, 'x/win');
    expect(related.any((e) => e.fullName == 'me/app'), isFalse);
  });

  test('资产变体过滤非法正则不崩', () {
    expect(filterAssetsByPattern(['a-arm64.exe', 'a-x64.exe'], 'x64', (e) => e),
        ['a-x64.exe']);
    expect(filterAssetsByPattern(['a.exe'], '[', (e) => e), ['a.exe']);
  });

  test('串联自查：火山尾斜杠/隐藏不查更新', () {
    expect(volcanoTranslateUrl.endsWith('/v1/'), isTrue);
    expect(updateCandidates(['a', 'b'], {'b'}), ['a']);
    expect(parseTranslateResponse('volcano', '{"translation":"你好"}'), '你好');
  });

  test('RepoItem 解析 owner 头像话题', () {
    final r = repoFromJson({
      'full_name': 'octocat/Hello',
      'description': 'hi',
      'stargazers_count': 5,
      'language': 'Dart',
      'topics': ['windows'],
      'owner': {'login': 'octocat', 'avatar_url': 'https://avatars.githubusercontent.com/u/583231'},
    });
    expect(r.owner, 'octocat');
    expect(r.avatarUrl, contains('avatars'));
    expect(r.topics, ['windows']);
  });
}
