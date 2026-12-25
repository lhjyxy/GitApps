// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/repo_explore.dart';

void main() {
  test('分支解析：默认分支置顶、受保护与 sha 真取、畸形跳过', () {
    final branches = parseBranches([
      {
        'name': 'dev',
        'commit': {'sha': 'abcdef123456'},
        'protected': false,
      },
      {'name': ''},
      'junk',
      {
        'name': 'main',
        'commit': {'sha': '1234567abcdef'},
        'protected': true,
      },
    ], defaultBranch: 'main');
    expect(branches.map((b) => b.name), ['main', 'dev']);
    expect(branches.first.protectedBranch, isTrue);
    expect(branches.first.sha, '1234567abcdef');
  });

  test('SBOM 解析：排除根包与自身、生态/许可证真取', () {
    final deps = parseSbomDeps({
      'sbom': {
        'packages': [
          {'name': 'lhjyxy/GitApps', 'SPDXID': 'SPDXRef-Package-0'},
          {'name': 'doc', 'SPDXID': 'SPDXRef-DOCUMENT'},
          {
            'name': 'http',
            'versionInfo': '1.2.0',
            'licenseConcluded': 'BSD-3-Clause',
            'externalRefs': [
              {'referenceLocator': 'pkg:pub/http@1.2.0'},
            ],
          },
          {'name': 'http', 'versionInfo': '1.2.0'},
        ],
      },
    }, selfFullName: 'lhjyxy/GitApps');
    // 第二条 http 无生态视为不同条目保留，首条生态/许可证真取。
    expect(deps.first.name, 'http');
    expect(deps.first.ecosystem, 'pub');
    expect(deps.first.licenseName, 'BSD-3-Clause');
    expect(deps.any((d) => d.name.contains('GitApps')), isFalse);
  });

  test('清单解析：pubspec/package.json/Cargo/go.mod/Gradle', () {
    final pub = parseManifestDeps('pubspec.yaml', '''
name: demo
dependencies:
  flutter:
    sdk: flutter
  http: ^1.2.0
  prism_ui:
    path: ../prism
dev_dependencies:
  flutter_test:
    sdk: flutter
  test: ^1.0.0
''');
    expect(pub.map((d) => d.name), containsAll(['http', 'prism_ui', 'test']));
    expect(pub.any((d) => d.name == 'flutter'), isFalse);

    final npm = parseManifestDeps(
      'package.json',
      '{"dependencies":{"react":"^18.0.0"},"devDependencies":{"vite":"^5.0.0"}}',
    );
    expect(npm.map((d) => d.name), containsAll(['react', 'vite']));

    final cargo = parseManifestDeps('Cargo.toml', '''
[dependencies]
serde = { version = "1.0", features = ["derive"] }
tokio = "1.35"
''');
    expect(cargo.firstWhere((d) => d.name == 'serde').version, '1.0');

    final go = parseManifestDeps('go.mod', '''
module demo
require (
  github.com/gin-gonic/gin v1.9.1
)
require github.com/spf13/cobra v1.8.0
''');
    expect(go.length, 2);

    final gradle = parseManifestDeps(
      'build.gradle.kts',
      'dependencies { implementation("androidx.core:core-ktx:1.13.1") }',
    );
    expect(gradle.single.name, 'androidx.core:core-ktx');
    expect(gradle.single.version, '1.13.1');
  });

  test('isFork 三态：主仓库 false / 分支 true / 未知 null 往返不丢', () {
    Repo make(bool? isFork) => Repo(
      name: 'sing-box',
      fullName: 'SagerNet/sing-box',
      ownerLogin: 'SagerNet',
      isFork: isFork,
    );
    // 本身就是主仓库：false，详情页据此不显示「主仓库与其他分支」。
    expect(Repo.fromCacheJson(make(false).toJson()).isFork, isFalse);
    expect(Repo.fromCacheJson(make(true).toJson()).isFork, isTrue);
    // 未知保持 null，不冒充主仓库也不冒充分支。
    expect(Repo.fromCacheJson(make(null).toJson()).isFork, isNull);
    expect(make(null).copyWith(isFork: true).isFork, isTrue);
  });
}
