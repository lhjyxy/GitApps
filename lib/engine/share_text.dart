// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 系统分享文本构造（纯逻辑可单测）：应用名+仓库链接+简介。
library;

import 'models.dart';

/// 详情页分享：应用名、简介（有才带）、仓库链接。
String repoShareText(Repo repo) {
  final url = repo.htmlUrl.isNotEmpty
      ? repo.htmlUrl
      : 'https://github.com/${repo.fullName}';
  final desc = repo.description.trim();
  return [repo.repoName, if (desc.isNotEmpty) desc, url].join('\n');
}

/// 已安装应用分享链接：应用名+版本+包名，关联仓库时带链接。
String installedShareText(InstalledApp app, {String? linkedFullName}) {
  final lines = [
    app.label,
    if (app.versionName.isNotEmpty) 'v${app.versionName}',
    app.packageName,
    if (linkedFullName != null && linkedFullName.isNotEmpty)
      'https://github.com/$linkedFullName',
  ];
  return lines.join('\n');
}
