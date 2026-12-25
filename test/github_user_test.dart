// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// 「我的」页账号详细数据：GitHub /user 真数据解析（含空值兜底）。
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/github_auth.dart';

void main() {
  test('GithubUser.fromJson 解析头像名称简介与详细数据', () {
    final user = GithubUser.fromJson({
      'login': 'lhjyxy',
      'name': '雪鉴憬潜',
      'avatar_url': 'https://avatars.githubusercontent.com/u/1',
      'html_url': 'https://github.com/lhjyxy',
      'bio': '开发者',
      'company': 'lhjyxy99',
      'location': 'China',
      'blog': 'https://example.com',
      'email': null,
      'twitter_username': 'lhjyxy99',
      'followers': 12,
      'following': 3,
      'public_repos': 8,
      'public_gists': 1,
      'created_at': '2025-01-02T03:04:05Z',
      'updated_at': '2026-12-24T00:00:00Z',
    });
    expect(user.login, 'lhjyxy');
    expect(user.name, '雪鉴憬潜');
    expect(user.bio, '开发者');
    expect(user.company, 'lhjyxy99');
    expect(user.location, 'China');
    expect(user.email, '');
    expect(user.followers, 12);
    expect(user.following, 3);
    expect(user.publicRepos, 8);
    expect(user.publicGists, 1);
    expect(user.createdAt, '2025-01-02T03:04:05Z');
  });

  test('GithubUser.fromJson 空字段不崩、数值归零', () {
    final user = GithubUser.fromJson({'login': 'someone'});
    expect(user.bio, '');
    expect(user.followers, 0);
    expect(user.publicRepos, 0);
  });
}
