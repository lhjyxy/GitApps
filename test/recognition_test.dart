import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/api.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/recognition_logic.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:gitapps/engine/state.dart';

void main() {
  const app = InstalledApp(
    label: 'Duck Detector',
    packageName: 'com.eltavine.duckdetector',
  );
  test('包名尾段与仓库名精确匹配加权并自动关联', () {
    const c = MatchCandidate(
      owner: 'eltavine',
      repo: 'Duck-Detector',
      confidence: 0.45,
    );
    expect(localBoost(app, c), greaterThanOrEqualTo(0.25));
    expect(verdictFor(app, [c]), 'auto');
  });
  test('领先第二名足够多时减少待确认', () {
    const top = MatchCandidate(owner: 'a', repo: 'x', confidence: 0.58);
    const second = MatchCandidate(owner: 'b', repo: 'y', confidence: 0.20);
    expect(verdictFor(app, rankCandidates(app, [second, top])), 'auto');
  });
  test('低置信仍未识别，不假关联', () {
    const c = MatchCandidate(owner: 'a', repo: 'zzz', confidence: 0.2);
    expect(verdictFor(app, [c]), 'none');
  });

  test('manifestHint 发对象不发字符串，脏可选字段省略', () {
    final body = buildExternalMatchBody(const [
      InstalledApp(
        label: 'Termux',
        packageName: 'com.termux',
        signingFingerprint: 'bad',
        installerKind: 'weird',
        manifestHint: 'termux/termux-app',
      ),
      InstalledApp(
        label: '',
        packageName: 'com.example.x',
        manifestHint: 'github=x/y',
      ),
    ]);
    final candidates = body['candidates'] as List;
    final first = candidates[0] as Map;
    expect(first['manifestHint'], {'owner': 'termux', 'repo': 'termux-app'});
    expect(first.containsKey('signingFingerprint'), isFalse);
    expect(first.containsKey('installerKind'), isFalse);
    final second = candidates[1] as Map;
    expect(second['appLabel'], 'com.example.x');
    expect(second.containsKey('manifestHint'), isFalse);
  });
  test('manifest 精确指向强证据自动关联', () {
    const hinted = InstalledApp(
      label: 'Whatever',
      packageName: 'com.example.whatever',
      manifestHint: 'https://github.com/foo/bar',
    );
    const c = MatchCandidate(owner: 'foo', repo: 'bar', confidence: 0.2);
    expect(manifestFullName(hinted), 'foo/bar');
    expect(hasStrongRecognitionEvidence(hinted, c), isTrue);
    expect(verdictFor(hinted, [c]), 'auto');
  });

  test('包名作者段加尾段加标签三精确强证据', () {
    const c = MatchCandidate(
      owner: 'eltavine',
      repo: 'duckdetector',
      confidence: 0.3,
    );
    const named = InstalledApp(
      label: 'duckdetector',
      packageName: 'com.eltavine.duckdetector',
    );
    expect(hasStrongRecognitionEvidence(named, c), isTrue);
    expect(verdictFor(named, [c]), 'auto');
  });

  test('搜索引擎单同名只待确认不自动关联', () {
    const repo = Repo(
      name: 'Duck Detector',
      fullName: 'someone/duck-detector',
      ownerLogin: 'someone',
    );
    final c = searchCandidate(app, repo);
    expect(c.confidence, greaterThanOrEqualTo(0.40));
    expect(verdictFor(app, [c]), 'pending');
  });

  test('识别搜索查询含软件名包名尾段作者段', () {
    final queries = recognitionSearchQueries(app);
    expect(queries.first, 'Duck Detector');
    expect(queries, contains('duckdetector'));
    expect(queries, contains('eltavine duckdetector'));
  });

  test('识别排序真仓库压过同名大仓库', () {
    const real = Repo(
      name: 'Duck-Detector',
      fullName: 'eltavine/Duck-Detector',
      ownerLogin: 'eltavine',
      stars: 10,
    );
    const big = Repo(
      name: 'duck-detector',
      fullName: 'famous/duck-detector',
      ownerLogin: 'famous',
      stars: 99999,
      hasIosInstaller: true,
    );
    expect(
      rankRecognitionRepos(app, [big, real]).first.fullName,
      real.fullName,
    );
  });

  test('候选合并去重保留高分与描述', () {
    final merged = mergeCandidates(app, const [
      MatchCandidate(owner: 'eltavine', repo: 'Duck-Detector', confidence: 0.4),
      MatchCandidate(
        owner: 'eltavine',
        repo: 'duck-detector',
        confidence: 0.8,
        source: 'search',
        description: 'desc',
      ),
    ]);
    expect(merged.length, 1);
    expect(merged.first.description, 'desc');
  });

  test('版本与下载详情名称双相同自动关联，仅版本相同不自动', () {
    const gitapps = InstalledApp(
      label: 'GitApps',
      packageName: 'com.lhjyxy99.gitapps',
      versionName: '1.5.1.2',
    );
    // 历史含当前版本 + 仓库名与应用名相同（后端 62% 也自动）。
    const byRepoName = MatchCandidate(
      owner: 'lhjyxy',
      repo: 'GitApps',
      confidence: 0.62,
      latestTag: 'v1.5.1.3',
      historyTags: ['v1.5.1.3', 'v1.5.1.2'],
    );
    expect(hasVersionNameStrongEvidence(gitapps, byRepoName), isTrue);
    // 默认关（lhj 定版）：双相同只进待确认，不自动关联。
    expect(verdictFor(gitapps, [byRepoName]), 'pending');
    expect(
      verdictFor(gitapps, [byRepoName], versionNameAutoAssociate: true),
      'auto',
    );
    // 资产文件名剥版本/架构后与应用名相同。
    const byAsset = MatchCandidate(
      owner: 'someone',
      repo: 'mirror-repo',
      confidence: 0.3,
      historyTags: ['1.5.1.2'],
      assetNames: ['GitApps-v1.5.1.2-arm64-v8a.ipa'],
    );
    expect(hasVersionNameStrongEvidence(gitapps, byAsset), isTrue);
    expect(verdictFor(gitapps, [byAsset]), 'pending');
    expect(
      verdictFor(gitapps, [byAsset], versionNameAutoAssociate: true),
      'auto',
    );
    // Release 名称与应用名相同。
    const byReleaseName = MatchCandidate(
      owner: 'someone',
      repo: 'mirror-repo',
      confidence: 0.3,
      latestTag: 'v1.5.1.2',
      releaseNames: ['GitApps 1.5.1.2'],
    );
    expect(hasVersionNameStrongEvidence(gitapps, byReleaseName), isTrue);
    // 仅版本号相同、名称不同：不自动，防版本巧合误关联。
    const versionOnly = MatchCandidate(
      owner: 'other',
      repo: 'OtherApp',
      confidence: 0.45,
      historyTags: ['v1.5.1.2'],
      assetNames: ['OtherApp-v1.5.1.2.ipa'],
    );
    expect(hasVersionNameStrongEvidence(gitapps, versionOnly), isFalse);
    expect(verdictFor(gitapps, [versionOnly]), isNot('auto'));
    // 仅名称相同、版本不同：不算强证据。
    const nameOnly = MatchCandidate(
      owner: 'lhjyxy',
      repo: 'GitApps',
      confidence: 0.62,
      latestTag: 'v9.9.9',
      historyTags: ['v9.9.9'],
    );
    expect(hasVersionNameStrongEvidence(gitapps, nameOnly), isFalse);
    // 同前缀不同名（GitAppsPro）不误认。
    const prefix = MatchCandidate(
      owner: 'other',
      repo: 'GitAppsPro',
      confidence: 0.62,
      historyTags: ['v1.5.1.2'],
      assetNames: ['GitAppsPro-v1.5.1.2.ipa'],
    );
    expect(hasVersionNameStrongEvidence(gitapps, prefix), isFalse);
    // 多个候选都双相同（fork 镜像 Release）且分差小：待确认不自动。
    const fork = MatchCandidate(
      owner: 'fork',
      repo: 'GitApps',
      confidence: 0.60,
      historyTags: ['v1.5.1.2'],
    );
    expect(
      verdictFor(
        gitapps,
        rankCandidates(gitapps, [fork, byRepoName]),
        versionNameAutoAssociate: true,
      ),
      'pending',
    );
    // 开关默认关且持久化往返：旧数据无字段也关，打开才开。
    expect(AppSettings().versionNameAutoAssociate, isFalse);
    expect(AppSettings.fromJson({}).versionNameAutoAssociate, isFalse);
    expect(
      AppSettings.fromJson(AppSettings(versionNameAutoAssociate: true).toJson())
          .versionNameAutoAssociate,
      isTrue,
    );
  });

  test('候选新字段持久化往返与旧 JSON 兼容', () {
    const c = MatchCandidate(
      owner: 'lhjyxy',
      repo: 'GitApps',
      confidence: 0.62,
      stars: 12,
      downloads: 3456,
      latestTag: 'v1.5.1.3',
      historyTags: ['v1.5.1.3', 'v1.5.1.2'],
      releaseNames: ['GitApps 1.5.1.3'],
      assetNames: ['GitApps-v1.5.1.3.ipa'],
    );
    final restored = MatchCandidate.fromJson(c.toJson());
    expect(restored.downloads, 3456);
    expect(restored.latestTag, 'v1.5.1.3');
    expect(restored.historyTags, ['v1.5.1.3', 'v1.5.1.2']);
    expect(restored.releaseNames, ['GitApps 1.5.1.3']);
    expect(restored.assetNames, ['GitApps-v1.5.1.3.ipa']);
    // 旧版本 JSON 没有新字段：兼容为空/0，不崩。
    final old = MatchCandidate.fromJson(const {
      'owner': 'a',
      'repo': 'b',
      'confidence': 0.5,
      'stars': 3,
      'description': 'd',
    });
    expect(old.downloads, 0);
    expect(old.latestTag, '');
    expect(old.historyTags, isEmpty);
    expect(old.assetNames, isEmpty);
  });

  test('搜索候选直接带星标下载量最新版，合并保留元信息', () {
    const repo = Repo(
      name: 'GitApps',
      fullName: 'lhjyxy/GitApps',
      ownerLogin: 'lhjyxy',
      stars: 12,
      downloadCount: 3456,
      latestTag: 'v1.5.1.3',
    );
    const gitapps = InstalledApp(
      label: 'GitApps',
      packageName: 'com.lhjyxy99.gitapps',
      versionName: '1.5.1.2',
    );
    final searched = searchCandidate(gitapps, repo);
    expect(searched.stars, 12);
    expect(searched.downloads, 3456);
    expect(searched.latestTag, 'v1.5.1.3');
    final merged = mergeCandidates(gitapps, [
      searched,
      const MatchCandidate(
        owner: 'lhjyxy',
        repo: 'GitApps',
        confidence: 0.62,
        historyTags: ['v1.5.1.2'],
        assetNames: ['GitApps-v1.5.1.2.ipa'],
      ),
    ]);
    expect(merged.length, 1);
    expect(merged.first.downloads, 3456);
    expect(merged.first.historyTags, contains('v1.5.1.2'));
    expect(merged.first.assetNames, contains('GitApps-v1.5.1.2.ipa'));
    expect(verdictFor(gitapps, merged), 'pending');
    expect(verdictFor(gitapps, merged, versionNameAutoAssociate: true), 'auto');
  });

  test('GitApps 自身确定性关联自家仓库，不靠识别', () {
    final state = AppState(supportDir: '/tmp', downloadDir: '/tmp');
    const self = InstalledApp(
      label: 'GitApps',
      packageName: AppState.selfPackage,
    );
    expect(state.linkedFullName(self), AppState.selfRepo);
    // 旧版留下的 skipped（候选自家仓库 62%）必须被覆盖：
    // 跳过确认不是解除关联。
    state.matches[AppState.selfPackage] = const MatchRecord(
      packageName: AppState.selfPackage,
      status: 'skipped',
      fullName: AppState.selfRepo,
      confidence: 0.62,
      candidates: [
        MatchCandidate(owner: 'lhjyxy', repo: 'GitApps', confidence: 0.62),
      ],
    );
    state.ensureSelfAssociation();
    expect(state.matches[AppState.selfPackage]?.status, 'confirmed');
    expect(
      state.installRecords[AppState.selfPackage]?.fullName,
      AppState.selfRepo,
    );
    // 跳过/确认到别的仓库/手动关联到别的仓库都不许带偏自身。
    state.skipMatch(AppState.selfPackage);
    expect(state.matches[AppState.selfPackage]?.status, 'confirmed');
    state.confirmMatch(
      AppState.selfPackage,
      const MatchCandidate(owner: 'other', repo: 'Repo', confidence: 0.9),
    );
    expect(state.linkedFullName(self), AppState.selfRepo);
    state.linkManually(AppState.selfPackage, 'other/Repo');
    expect(state.linkedFullName(self), AppState.selfRepo);
    expect(state.matches[AppState.selfPackage]?.status, 'confirmed');
    // 清除识别后仍确定性关联。
    state.clearRecognition();
    expect(state.linkedFullName(self), AppState.selfRepo);
    // 用户明确解除后尊重墓碑，不强行关联。
    state.unlinkMatch(AppState.selfPackage);
    expect(state.linkedFullName(self), isNull);
    state.ensureSelfAssociation();
    expect(state.linkedFullName(self), isNull);
    // 解除后跳过不复活；手动关联自家仓库是明确重新关联。
    state.skipMatch(AppState.selfPackage);
    expect(state.linkedFullName(self), isNull);
    state.linkManually(AppState.selfPackage, AppState.selfRepo);
    expect(state.linkedFullName(self), AppState.selfRepo);
    expect(state.matches[AppState.selfPackage]?.status, 'confirmed');
  });

  test('手动重新识别认回已解除的自身关联，自动识别不复活墓碑', () async {
    final state = AppState(supportDir: '/tmp', downloadDir: '/tmp');
    const self = InstalledApp(
      label: 'GitApps',
      packageName: AppState.selfPackage,
    );
    state.unlinkMatch(AppState.selfPackage);
    await state.recognizeInstalled(force: false);
    expect(state.linkedFullName(self), isNull);
    await state.recognizeInstalled(force: true);
    expect(state.linkedFullName(self), AppState.selfRepo);
    expect(state.matches[AppState.selfPackage]?.status, 'confirmed');
  });

  test('LocalSend 型尾段带 _app 后缀三精确自动关联', () {
    const localsend = InstalledApp(
      label: 'LocalSend',
      packageName: 'org.localsend.localsend_app',
      versionName: '1.17.0',
    );
    const c = MatchCandidate(
      owner: 'localsend',
      repo: 'localsend',
      confidence: 0.45,
    );
    expect(hasStrongRecognitionEvidence(localsend, c), isTrue);
    expect(verdictFor(localsend, [c]), 'auto');
    // 同名 fork 作者段对不上不算强证据，防误关联。
    const fork = MatchCandidate(
      owner: 'someone',
      repo: 'localsend',
      confidence: 0.45,
    );
    expect(hasStrongRecognitionEvidence(localsend, fork), isFalse);
  });
}
