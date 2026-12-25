// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// 3.2.7 双线代码审查回归测试：文件名穿越、链接仿冒、白名单仿冒、
// x86 挑包、prerelease 版本、识别咬紧不误关联、SHA-256 向量。
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/downloader.dart';
import 'package:gitapps/engine/link_parse.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/recognition_logic.dart';
import 'package:gitapps/engine/search_logic.dart';
import 'package:gitapps/engine/update_logic.dart';

void main() {
  group('safeDownloadFileName 防穿越', () {
    test('路径段被剥掉，不产生分隔符', () {
      for (final raw in [
        '../../etc/passwd.ipa',
        r'..\..\evil.ipa',
        '/data/data/com.x/files/a.ipa',
        'a/b/c.ipa',
      ]) {
        final name = safeDownloadFileName(raw);
        expect(name.contains('/'), isFalse, reason: raw);
        expect(name.contains(r'\'), isFalse, reason: raw);
        expect(name.startsWith('.'), isFalse, reason: raw);
      }
    });
    test('正常名保留，保留后缀不冒充', () {
      expect(safeDownloadFileName('app-v1.2_arm64.ipa'), 'app-v1.2_arm64.ipa');
      expect(safeDownloadFileName('x.ipa.part'), isNot(endsWith('.part')));
      expect(safeDownloadFileName(''), isNotEmpty);
    });
  });

  group('parseRepoLink 主机锚定防仿冒', () {
    test('真链接可解析', () {
      expect(parseRepoLink('https://github.com/lhjyxy/TROOT')?.repo, 'TROOT');
      expect(parseRepoLink('lhjyxy/GitApps')?.owner, 'lhjyxy');
    });
    test('仿冒主机不认', () {
      for (final raw in [
        'https://evilgithub.com/lhjyxy/TROOT',
        'https://github.com.evil.com/lhjyxy/TROOT',
        'https://evil.com/github.com/lhjyxy/TROOT',
        'https://github.com@evil.com/lhjyxy/TROOT',
      ]) {
        expect(parseRepoLink(raw), isNull, reason: raw);
      }
    });
  });

  group('搜索白名单只认 full_name 精确', () {
    Repo r(String full) => Repo(
      name: full.split('/').last,
      fullName: full,
      ownerLogin: full.split('/').first,
    );
    test('仿冒 TROOT 不置顶，真仓置顶', () {
      final items = [r('lhjyxy99/TROOT'), r('lhjyxy/TROOT'), r('a/TROOT')];
      expect(fuzzyRank('TROOT', items).first.fullName, 'lhjyxy/TROOT');
      expect(whitelistPinScore('TROOT', r('lhjyxy99/TROOT')), 0);
    });
    test('单字母不碾压无关结果', () {
      final items = [r('lhjyxy/TROOT'), r('a/t')];
      expect(fuzzyRank('t', items).first.fullName, 'a/t');
    });
  });

  group('挑包架构', () {
    ReleaseAsset asset(String name, {int size = 100}) =>
        ReleaseAsset(name: name, size: size, url: 'https://x/$name');
    test('x86-only 不误归 x86_64，arm64 目标不选它', () {
      expect(isX86OnlyAsset('app-x86.ipa'), isTrue);
      expect(assetArchs('app-x86.ipa'), isNot(contains(TargetArch.x86_64)));
      final result = pickAsset([
        asset('app-x86.ipa'),
        asset('app-arm64-v8a.ipa'),
      ], TargetArch.arm64);
      expect(result.asset?.name, 'app-arm64-v8a.ipa');
    });
    test('最小体积不挑 lite 变体', () {
      final result = pickAsset([
        asset('app-arm64-lite.ipa', size: 10),
        asset('app-arm64-v8a.ipa', size: 100),
      ], TargetArch.arm64);
      expect(result.asset?.name, 'app-arm64-v8a.ipa');
    });
  });

  group('prerelease 版本语义', () {
    test('正式 > rc > beta，同数字段不误报', () {
      expect(
        compareVersions(latestTag: '1.0-rc1', installedVersion: '1.0').verdict,
        VersionVerdict.upToDate,
      );
      expect(
        compareVersions(
          latestTag: '1.0',
          installedVersion: '1.0-beta.2',
        ).verdict,
        VersionVerdict.newer,
      );
      expect(normalizeVersion('v1.2.3-beta.1'), '1.2.3-beta.1');
    });
  });

  group('识别咬紧不误关联', () {
    test('两候选分差太小转待确认', () {
      const app = InstalledApp(
        packageName: 'com.example.other',
        label: 'Other',
        versionName: '1.0',
        versionCode: 1,
      );
      MatchCandidate c(String owner, double conf) =>
          MatchCandidate(owner: owner, repo: 'foo', confidence: conf);
      final ranked = rankCandidates(app, [c('a', 0.66), c('b', 0.64)]);
      expect(verdictFor(app, ranked), 'pending');
    });
    test('空标签不白送分', () {
      const app = InstalledApp(
        packageName: 'com.example.bar',
        label: '',
        versionName: '1.0',
        versionCode: 1,
      );
      const c = MatchCandidate(owner: '', repo: '', confidence: 0.3);
      expect(localBoost(app, c), 0);
    });
  });

  group('Sha256 向量', () {
    test('abc 标准向量', () {
      final h = Sha256()..add('abc'.codeUnits);
      expect(
        h.hexDigest(),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
    });
    test('百万 a 分块喂入向量（防整表移位 O(n²) 卡死回归）', () {
      final h = Sha256();
      // 以非 64 倍数的块大小喂入，覆盖残留拼接路径。
      var remaining = 1000000;
      while (remaining > 0) {
        final n = remaining > 65537 ? 65537 : remaining;
        h.add(List<int>.filled(n, 0x61));
        remaining -= n;
      }
      expect(
        h.hexDigest(),
        'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0',
      );
    });
  });
}
