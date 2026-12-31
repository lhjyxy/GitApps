// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 仓库探索：分支 / Fork 主仓与同源分支 / 用到的开源项目。
/// 数据全部来自 GitHub 官方 API 匿名只读（不带 Token、不经后端/镜像）：
/// branches、forks、仓库详情 parent/source、dependency-graph SBOM；
/// SBOM 不可用（未开启依赖图/需授权）时回退解析仓库根目录常见
/// 依赖清单文件（pubspec/package.json/Cargo/go.mod/Gradle 等）。
/// 解析全部安全口径：畸形条目跳过，不强转、不编造。
library;

import 'models.dart';

/// 一条 Git 分支。
class RepoBranch {
  const RepoBranch({
    required this.name,
    this.sha = '',
    this.protectedBranch = false,
  });

  final String name;
  final String sha;
  final bool protectedBranch;
}

/// Fork 网络：本仓是否别人的分支（fork）、直接主仓 parent、
/// 源头主仓 source、同源其他分支（forks 列表，按星标序）。
class RepoForkNetwork {
  const RepoForkNetwork({
    required this.isFork,
    this.parent,
    this.source,
    this.forks = const [],
    this.forksTotal = 0,
  });

  final bool isFork;
  final Repo? parent;
  final Repo? source;
  final List<Repo> forks;
  final int forksTotal;
}

/// 一条开源依赖（用到的开源项目）。
class OpenSourceDep {
  const OpenSourceDep({
    required this.name,
    this.version = '',
    this.ecosystem = '',
    this.licenseName = '',
    this.source = '',
  });

  final String name;
  final String version;

  /// 生态：pub/npm/cargo/go/maven/pypi/composer/gem 等（可空）。
  final String ecosystem;
  final String licenseName;

  /// 来源标注：SBOM 或清单文件名，如 pubspec.yaml。
  final String source;
}

/// 解析 GitHub branches 列表 JSON（已解码）。
List<RepoBranch> parseBranches(Object? raw, {String defaultBranch = ''}) {
  if (raw is! List) return const [];
  final branches = <RepoBranch>[];
  for (final item in raw) {
    final map = safeMap(item);
    if (map == null) continue;
    final name = safeStr(map['name']);
    if (name.isEmpty) continue;
    final commit = safeMap(map['commit']);
    branches.add(
      RepoBranch(
        name: name,
        sha: safeStr(commit?['sha']),
        protectedBranch: safeBool(map['protected']),
      ),
    );
  }
  // 默认分支置顶，其余保持 GitHub 返回序。
  branches.sort((a, b) {
    if (a.name == defaultBranch) return -1;
    if (b.name == defaultBranch) return 1;
    return 0;
  });
  return branches;
}

/// 解析 dependency-graph SBOM（SPDX JSON，已解码）。
/// 排除文档根包与仓库自身包；name/version/license/purl 生态尽量真取。
List<OpenSourceDep> parseSbomDeps(Object? raw, {String selfFullName = ''}) {
  final root = safeMap(raw);
  final sbom = safeMap(root?['sbom']) ?? root;
  final packages = sbom?['packages'];
  if (packages is! List) return const [];
  final deps = <OpenSourceDep>[];
  final seen = <String>{};
  for (final item in packages) {
    final map = safeMap(item);
    if (map == null) continue;
    final spdxId = safeStr(map['SPDXID']);
    if (spdxId == 'SPDXRef-DOCUMENT') continue;
    var name = safeStr(map['name']);
    if (name.isEmpty) continue;
    if (selfFullName.isNotEmpty &&
        name.toLowerCase() == selfFullName.toLowerCase()) {
      continue;
    }
    var ecosystem = '';
    final refs = map['externalRefs'];
    if (refs is List) {
      for (final ref in refs) {
        final refMap = safeMap(ref);
        final locator = safeStr(refMap?['referenceLocator']);
        if (locator.startsWith('pkg:')) {
          // pkg:npm/%40scope/name@1.0.0 → 生态 npm，名称尽量还原。
          final rest = locator.substring(4);
          final slash = rest.indexOf('/');
          if (slash > 0) ecosystem = rest.substring(0, slash);
        }
      }
    }
    var license = safeStr(map['licenseConcluded']);
    if (license == 'NOASSERTION' || license == 'NONE') license = '';
    final version = safeStr(map['versionInfo']);
    final key = '${ecosystem.toLowerCase()}|${name.toLowerCase()}|$version';
    if (!seen.add(key)) continue;
    deps.add(
      OpenSourceDep(
        name: name,
        version: version,
        ecosystem: ecosystem,
        licenseName: license,
        source: 'SBOM',
      ),
    );
  }
  deps.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return deps;
}

/// 常见依赖清单文件名（仓库根目录），SBOM 不可用时逐个尝试。
const manifestFiles = <String>[
  'pubspec.yaml',
  'package.json',
  'Cargo.toml',
  'go.mod',
  'requirements.txt',
  'pyproject.toml',
  'composer.json',
  'Gemfile',
  'build.gradle.kts',
  'build.gradle',
  'gradle/libs.versions.toml',
  'pom.xml',
];

/// 解析单个依赖清单文本，返回真依赖条目；不支持/解析不出返回空。
List<OpenSourceDep> parseManifestDeps(String fileName, String content) {
  final base = fileName.split('/').last;
  final deps = switch (base) {
    'pubspec.yaml' => _parsePubspec(content),
    'package.json' || 'composer.json' => _parseJsonDeps(content, base),
    'Cargo.toml' || 'pyproject.toml' => _parseTomlDeps(content, base),
    'go.mod' => _parseGoMod(content),
    'requirements.txt' => _parseRequirements(content),
    'Gemfile' => _parseGemfile(content),
    'build.gradle' || 'build.gradle.kts' => _parseGradle(content),
    'libs.versions.toml' => _parseVersionCatalog(content),
    'pom.xml' => _parsePom(content),
    _ => const <OpenSourceDep>[],
  };
  final seen = <String>{};
  return [
    for (final dep in deps)
      if (dep.name.isNotEmpty &&
          seen.add('${dep.ecosystem}|${dep.name.toLowerCase()}'))
        OpenSourceDep(
          name: dep.name,
          version: dep.version,
          ecosystem: dep.ecosystem,
          licenseName: dep.licenseName,
          source: fileName,
        ),
  ];
}

List<OpenSourceDep> _parsePubspec(String content) {
  final deps = <OpenSourceDep>[];
  var inDeps = false;
  for (final line in content.split('\n')) {
    if (RegExp(r'^(dependencies|dev_dependencies):').hasMatch(line)) {
      inDeps = true;
      continue;
    }
    if (inDeps && RegExp(r'^\S').hasMatch(line)) inDeps = false;
    if (!inDeps) continue;
    final match = RegExp(r'^  ([A-Za-z0-9_]+):\s*(.*)$').firstMatch(line);
    if (match == null) continue;
    final name = match.group(1)!;
    if (name == 'flutter' || name == 'flutter_test') continue;
    var version = match.group(2)!.trim();
    if (version.startsWith('{') || version.isEmpty) version = '';
    deps.add(OpenSourceDep(name: name, version: version, ecosystem: 'pub'));
  }
  return deps;
}

List<OpenSourceDep> _parseJsonDeps(String content, String base) {
  // 不引 JSON 全量解析依赖：按 "dependencies": { ... } 区块提取键值，
  // 畸形即空，不冒充。
  final deps = <OpenSourceDep>[];
  final ecosystem = base == 'composer.json' ? 'composer' : 'npm';
  for (final section in [
    'dependencies',
    'devDependencies',
    'require',
    'require-dev',
  ]) {
    final start = content.indexOf('"$section"');
    if (start < 0) continue;
    final brace = content.indexOf('{', start);
    if (brace < 0) continue;
    var depth = 0;
    var end = -1;
    for (var i = brace; i < content.length; i++) {
      if (content[i] == '{') depth++;
      if (content[i] == '}') {
        depth--;
        if (depth == 0) {
          end = i;
          break;
        }
      }
    }
    if (end < 0) continue;
    final block = content.substring(brace, end);
    for (final match in RegExp(
      r'"([^"]+)"\s*:\s*"([^"]*)"',
    ).allMatches(block)) {
      final name = match.group(1)!;
      if (name == 'php' || name.startsWith('ext-')) continue;
      deps.add(
        OpenSourceDep(
          name: name,
          version: match.group(2)!,
          ecosystem: ecosystem,
        ),
      );
    }
  }
  return deps;
}

List<OpenSourceDep> _parseTomlDeps(String content, String base) {
  final deps = <OpenSourceDep>[];
  final ecosystem = base == 'Cargo.toml' ? 'cargo' : 'pypi';
  var section = '';
  var inDepsArray = false;

  void addPyDep(String spec) {
    // PEP 508: name[extra]>=1.0 ; marker —— 取名与版本约束。
    final m = RegExp(r'^([A-Za-z0-9_.-]+)(\[[^\]]*\])?\s*(.*)$')
        .firstMatch(spec.trim());
    if (m == null) return;
    final name = m.group(1)!;
    if (name.toLowerCase() == 'python') return;
    var version = (m.group(3) ?? '').split(';').first.trim();
    deps.add(OpenSourceDep(name: name, version: version, ecosystem: ecosystem));
  }

  void extractArrayItems(String text) {
    for (final match in RegExp("\"([^\"]+)\"|'([^']+)'").allMatches(text)) {
      addPyDep(match.group(1) ?? match.group(2) ?? '');
    }
  }

  for (final line in content.split('\n')) {
    final trimmed = line.trim();
    if (inDepsArray) {
      extractArrayItems(trimmed);
      if (trimmed.contains(']')) inDepsArray = false;
      continue;
    }
    if (trimmed.startsWith('[')) {
      section = trimmed;
      continue;
    }
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    if (base == 'Cargo.toml') {
      final inDeps =
          section == '[dependencies]' ||
          section == '[dev-dependencies]' ||
          section == '[build-dependencies]' ||
          section.contains('dependencies]');
      if (!inDeps) continue;
      final kv = RegExp(r'^([A-Za-z0-9_.-]+)\s*=\s*(.+)$').firstMatch(trimmed);
      if (kv == null) continue;
      final versionMatch = RegExp(r'version\s*=\s*"([^"]*)"')
          .firstMatch(kv.group(2)!);
      final plain = RegExp(r'^"([^"]*)"').firstMatch(kv.group(2)!);
      deps.add(
        OpenSourceDep(
          name: kv.group(1)!,
          version: versionMatch?.group(1) ?? plain?.group(1) ?? '',
          ecosystem: ecosystem,
        ),
      );
      continue;
    }
    // pyproject（审查 BUG-004）：[project] 只解析 dependencies
    // 数组，name/version/description 等元数据不当依赖；
    // [project.optional-dependencies] 各组数组同理；
    // [tool.poetry.dependencies] 按键值解析。
    if (section == '[project]' &&
        RegExp(r'^dependencies\s*=').hasMatch(trimmed)) {
      final afterEq = trimmed.substring(trimmed.indexOf('=') + 1);
      extractArrayItems(afterEq);
      if (!afterEq.contains(']')) inDepsArray = true;
      continue;
    }
    if (section == '[project.optional-dependencies]' && trimmed.contains('=')) {
      final afterEq = trimmed.substring(trimmed.indexOf('=') + 1);
      extractArrayItems(afterEq);
      if (afterEq.contains('[') && !afterEq.contains(']')) {
        inDepsArray = true;
      }
      continue;
    }
    if (section == '[tool.poetry.dependencies]' ||
        section == '[tool.poetry.group.dev.dependencies]') {
      final kv = RegExp(r'^([A-Za-z0-9_.-]+)\s*=\s*(.+)$').firstMatch(trimmed);
      if (kv == null) continue;
      final name = kv.group(1)!;
      if (name.toLowerCase() == 'python') continue;
      final versionMatch = RegExp(r'version\s*=\s*"([^"]*)"')
          .firstMatch(kv.group(2)!);
      final plain = RegExp(r'^"([^"]*)"').firstMatch(kv.group(2)!);
      deps.add(
        OpenSourceDep(
          name: name,
          version: versionMatch?.group(1) ?? plain?.group(1) ?? '',
          ecosystem: ecosystem,
        ),
      );
    }
  }
  return deps;
}

List<OpenSourceDep> _parseGoMod(String content) {
  final deps = <OpenSourceDep>[];
  var inRequire = false;
  for (final line in content.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.startsWith('require (')) {
      inRequire = true;
      continue;
    }
    if (inRequire && trimmed == ')') inRequire = false;
    final target = inRequire
        ? trimmed
        : (trimmed.startsWith('require ') ? trimmed.substring(8).trim() : '');
    if (target.isEmpty) continue;
    final parts = target.split(RegExp(r'\s+'));
    if (parts.length >= 2 && parts[0].contains('.')) {
      deps.add(
        OpenSourceDep(name: parts[0], version: parts[1], ecosystem: 'go'),
      );
    }
  }
  return deps;
}

List<OpenSourceDep> _parseRequirements(String content) {
  final deps = <OpenSourceDep>[];
  for (final line in content.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#') || trimmed.startsWith('-')) {
      continue;
    }
    final match = RegExp(r'^([A-Za-z0-9_.-]+)\s*(.*)$')
        .firstMatch(trimmed.split(';').first.trim());
    if (match == null) continue;
    deps.add(
      OpenSourceDep(
        name: match.group(1)!,
        version: match.group(2)!.trim(),
        ecosystem: 'pypi',
      ),
    );
  }
  return deps;
}

List<OpenSourceDep> _parseGemfile(String content) {
  return [
    for (final match in RegExp(
      r"""^\s*gem\s+['"]([^'"]+)['"](?:\s*,\s*['"]([^'"]*)['"])?""",
      multiLine: true,
    ).allMatches(content))
      OpenSourceDep(
        name: match.group(1)!,
        version: match.group(2) ?? '',
        ecosystem: 'gem',
      ),
  ];
}

List<OpenSourceDep> _parseGradle(String content) {
  final deps = <OpenSourceDep>[];
  // implementation("group:artifact:version") / implementation 'g:a:v'
  for (final match in RegExp(
    r"""(?:implementation|api|compileOnly|runtimeOnly|testImplementation|androidTestImplementation|kapt|ksp)\s*\(?\s*['"]([A-Za-z0-9_.-]+):([A-Za-z0-9_.-]+)(?::([^'"]+))?['"]""",
  ).allMatches(content)) {
    deps.add(
      OpenSourceDep(
        name: '${match.group(1)}:${match.group(2)}',
        version: match.group(3) ?? '',
        ecosystem: 'maven',
      ),
    );
  }
  return deps;
}

List<OpenSourceDep> _parseVersionCatalog(String content) {
  final deps = <OpenSourceDep>[];
  var inLibraries = false;
  for (final line in content.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.startsWith('[')) {
      inLibraries = trimmed == '[libraries]';
      continue;
    }
    if (!inLibraries) continue;
    final module = RegExp(r'module\s*=\s*"([^"]+)"').firstMatch(trimmed);
    final group = RegExp(r'group\s*=\s*"([^"]+)"').firstMatch(trimmed);
    final name = RegExp(r'name\s*=\s*"([^"]+)"').firstMatch(trimmed);
    final version = RegExp(r'version(?:\.ref)?\s*=\s*"([^"]+)"')
        .firstMatch(trimmed);
    final full =
        module?.group(1) ??
        (group != null && name != null
            ? '${group.group(1)}:${name.group(1)}'
            : '');
    if (full.isEmpty) continue;
    deps.add(
      OpenSourceDep(
        name: full,
        version: version?.group(1) ?? '',
        ecosystem: 'maven',
      ),
    );
  }
  return deps;
}

List<OpenSourceDep> _parsePom(String content) {
  final deps = <OpenSourceDep>[];
  for (final block in RegExp(
    r'<dependency>(.*?)</dependency>',
    dotAll: true,
  ).allMatches(content)) {
    final inner = block.group(1)!;
    String tag(String name) =>
        RegExp('<$name>([^<]+)</$name>').firstMatch(inner)?.group(1)?.trim() ??
        '';
    final group = tag('groupId');
    final artifact = tag('artifactId');
    if (artifact.isEmpty) continue;
    deps.add(
      OpenSourceDep(
        name: group.isEmpty ? artifact : '$group:$artifact',
        version: tag('version'),
        ecosystem: 'maven',
      ),
    );
  }
  return deps;
}
