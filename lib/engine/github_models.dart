// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// P1 GitHub 只读数据模型：星标者/关注者/贡献者、Issue、评论、
/// 安全公告、许可证、语言占比。全部 safe 解析（复用 models.dart
/// 的 safeStr/safeInt 口径）：缺字段/类型不对一律给默认值，
/// 畸形数据不强转崩溃。日期保留 GitHub ISO 字符串，与 Repo
/// 模型口径一致，显示格式化归 UI。
library;

import 'dart:convert';

import 'models.dart';

/// GitHub 用户（星标者/关注者/贡献者共用）。
/// [contributions] 仅贡献者接口有值，其余为 0。
class GhUser {
  const GhUser({
    this.login = '',
    this.avatarUrl = '',
    this.htmlUrl = '',
    this.contributions = 0,
  });

  final String login;
  final String avatarUrl;
  final String htmlUrl;
  final int contributions;

  factory GhUser.fromJson(Map<String, dynamic> j) => GhUser(
    login: safeStr(j['login']),
    avatarUrl: safeStr(j['avatar_url']),
    htmlUrl: safeStr(j['html_url']),
    contributions: safeInt(j['contributions']),
  );
}

/// 开发者详情（API users/{login} 全字段，网站兜底只填能解析的）。
class GhDeveloper {
  const GhDeveloper({
    this.login = '',
    this.name = '',
    this.avatarUrl = '',
    this.htmlUrl = '',
    this.bio = '',
    this.company = '',
    this.blog = '',
    this.location = '',
    this.email = '',
    this.twitter = '',
    this.type = '',
    this.publicRepos = 0,
    this.publicGists = 0,
    this.followers = 0,
    this.following = 0,
    this.createdAt = '',
    this.updatedAt = '',
    this.fromWeb = false,
  });
  final String login, name, avatarUrl, htmlUrl, bio, company, blog;
  final String location, email, twitter, type, createdAt, updatedAt;
  final int publicRepos, publicGists, followers, following;
  final bool fromWeb;
  factory GhDeveloper.fromJson(Map<String, dynamic> j) => GhDeveloper(
    login: safeStr(j['login']),
    name: safeStr(j['name']),
    avatarUrl: safeStr(j['avatar_url']),
    htmlUrl: safeStr(j['html_url']),
    bio: safeStr(j['bio']),
    company: safeStr(j['company']),
    blog: safeStr(j['blog']),
    location: safeStr(j['location']),
    email: safeStr(j['email']),
    twitter: safeStr(j['twitter_username']),
    type: safeStr(j['type']),
    publicRepos: safeInt(j['public_repos']),
    publicGists: safeInt(j['public_gists']),
    followers: safeInt(j['followers']),
    following: safeInt(j['following']),
    createdAt: safeStr(j['created_at']),
    updatedAt: safeStr(j['updated_at']),
  );
}

/// Issue（列表与详情共用）。GitHub issues 接口混排 PR，
/// [isPullRequest] 由 `pull_request` 字段判定；github_read
/// 列表口径直接过滤 PR，本标记保留给 UI/测试如实区分。
class GhIssue {
  const GhIssue({
    this.number = 0,
    this.title = '',
    this.body = '',
    this.state = '',
    this.authorLogin = '',
    this.authorAvatar = '',
    this.createdAt = '',
    this.updatedAt = '',
    this.comments = 0,
    this.labels = const [],
    this.htmlUrl = '',
    this.isPullRequest = false,
  });

  final int number;
  final String title;
  final String body;

  /// `open` / `closed`（原样保留官方值，不编造）。
  final String state;
  final String authorLogin;
  final String authorAvatar;
  final String createdAt;
  final String updatedAt;

  /// 评论数（官方 `comments` 计数）。
  final int comments;

  /// 标签名列表（官方 labels 对象数组只取 name，字符串形态兼容）。
  final List<String> labels;
  final String htmlUrl;
  final bool isPullRequest;

  factory GhIssue.fromJson(Map<String, dynamic> j) {
    final user = safeMap(j['user']);
    return GhIssue(
      number: safeInt(j['number']),
      title: safeStr(j['title']),
      body: safeStr(j['body']),
      state: safeStr(j['state']),
      authorLogin: safeStr(user?['login']),
      authorAvatar: safeStr(user?['avatar_url']),
      createdAt: safeStr(j['created_at']),
      updatedAt: safeStr(j['updated_at']),
      comments: safeInt(j['comments']),
      labels: _labelNames(j['labels']),
      htmlUrl: safeStr(j['html_url']),
      isPullRequest: j['pull_request'] != null,
    );
  }

  static List<String> _labelNames(Object? v) {
    if (v is! List) return const [];
    return [
      for (final e in v)
        if (e is String && e.isNotEmpty)
          e
        else if (safeMap(e) case final m? when safeStr(m['name']).isNotEmpty)
          safeStr(m['name']),
    ];
  }
}

/// Issue 评论。
class GhComment {
  const GhComment({
    this.id = 0,
    this.authorLogin = '',
    this.authorAvatar = '',
    this.body = '',
    this.createdAt = '',
    this.htmlUrl = '',
  });

  final int id;
  final String authorLogin;
  final String authorAvatar;
  final String body;
  final String createdAt;
  final String htmlUrl;

  factory GhComment.fromJson(Map<String, dynamic> j) {
    final user = safeMap(j['user']);
    return GhComment(
      id: safeInt(j['id']),
      authorLogin: safeStr(user?['login']),
      authorAvatar: safeStr(user?['avatar_url']),
      body: safeStr(j['body']),
      createdAt: safeStr(j['created_at']),
      htmlUrl: safeStr(j['html_url']),
    );
  }
}

/// 仓库安全公告（security-advisories 接口）。
/// [vulnerabilitiesText] 为受影响包/版本范围/修复版本的
/// 可读拼行（Markdown 列表行），供 UI 直接 Markdown 渲染；
/// 官方无数据时为空串，不编造。
class GhAdvisory {
  const GhAdvisory({
    this.ghsaId = '',
    this.cveId = '',
    this.summary = '',
    this.description = '',
    this.severity = '',
    this.publishedAt = '',
    this.htmlUrl = '',
    this.vulnerabilitiesText = '',
  });

  final String ghsaId;

  /// 可能为空（官方 cve_id 可为 null）。
  final String cveId;
  final String summary;
  final String description;

  /// `low` / `medium` / `high` / `critical`（原样保留官方值）。
  final String severity;
  final String publishedAt;
  final String htmlUrl;
  final String vulnerabilitiesText;

  factory GhAdvisory.fromJson(Map<String, dynamic> j) => GhAdvisory(
    ghsaId: safeStr(j['ghsa_id']),
    cveId: safeStr(j['cve_id']),
    summary: safeStr(j['summary']),
    description: safeStr(j['description']),
    severity: safeStr(j['severity']),
    publishedAt: safeStr(j['published_at']),
    htmlUrl: safeStr(j['html_url']),
    vulnerabilitiesText: _vulnerabilitiesText(j['vulnerabilities']),
  );

  static String _vulnerabilitiesText(Object? v) {
    if (v is! List) return '';
    final lines = <String>[];
    for (final e in v) {
      final m = safeMap(e);
      if (m == null) continue;
      final pkg = safeMap(m['package']);
      final name = safeStr(pkg?['name']);
      final ecosystem = safeStr(pkg?['ecosystem']);
      final range = safeStr(m['vulnerable_version_range']);
      final patched = safeStr(
        safeMap(m['first_patched_version'])?['identifier'],
      );
      final parts = <String>[
        if (name.isNotEmpty)
          ecosystem.isNotEmpty ? '`$name` ($ecosystem)' : '`$name`',
        if (range.isNotEmpty) range,
        if (patched.isNotEmpty) '→ $patched',
      ];
      if (parts.isNotEmpty) lines.add('- ${parts.join(' ')}');
    }
    return lines.join('\n');
  }
}

/// 仓库许可证全文（license 接口）。
/// [body] 为 content 字段 base64 解码后的全文；接口未带
/// content 时为空串（UI 只显示名称/SPDX，不假装有全文）。
class GhLicense {
  const GhLicense({
    this.name = '',
    this.spdxId = '',
    this.body = '',
    this.htmlUrl = '',
  });

  final String name;
  final String spdxId;
  final String body;
  final String htmlUrl;

  factory GhLicense.fromJson(Map<String, dynamic> j) {
    final license = safeMap(j['license']);
    final licenseName = safeStr(license?['name']);
    return GhLicense(
      name: licenseName.isNotEmpty ? licenseName : safeStr(j['name']),
      spdxId: safeStr(license?['spdx_id']),
      body: decodeGithubBase64(safeStr(j['content'])),
      htmlUrl: safeStr(j['html_url']),
    );
  }
}

/// 语言占比一项：[percent] 为 0~100（字节占比，非官方字段，
/// 由 [fromBytesMap] 按总字节算出；总字节为 0 时全为 0 不除零）。
class LanguageStat {
  const LanguageStat({this.name = '', this.bytes = 0, this.percent = 0});

  final String name;
  final int bytes;
  final double percent;

  /// languages 接口返回 `{语言: 字节数}` 映射：过滤非正字节、
  /// 按字节降序（同字节按名称升序稳定排序）、算占比。
  static List<LanguageStat> fromBytesMap(Map<String, dynamic> j) {
    final entries =
        <({String name, int bytes})>[
          for (final e in j.entries)
            if (e.key.isNotEmpty && safeInt(e.value) > 0)
              (name: e.key, bytes: safeInt(e.value)),
        ]..sort((a, b) {
          final byBytes = b.bytes.compareTo(a.bytes);
          return byBytes != 0 ? byBytes : a.name.compareTo(b.name);
        });
    final total = entries.fold<int>(0, (sum, e) => sum + e.bytes);
    return [
      for (final e in entries)
        LanguageStat(
          name: e.name,
          bytes: e.bytes,
          percent: total > 0 ? e.bytes * 100 / total : 0,
        ),
    ];
  }
}

/// GitHub contents 类接口的 base64 正文解码（content 字段带
/// 换行，先去空白再解码；畸形/空返回空串不崩）。
/// README 与许可证共用同一口径。
String decodeGithubBase64(String content) {
  final compact = content.replaceAll(RegExp(r'\s+'), '');
  if (compact.isEmpty) return '';
  try {
    return utf8.decode(base64Decode(compact), allowMalformed: true);
  } catch (_) {
    return '';
  }
}
