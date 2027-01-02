// 翻译/推荐/登录纯逻辑回归（REUSE-AUDIT-tra.md 对应行）。
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps_windows/engine/translate_recommend_auth/auth_logic.dart';
import 'package:gitapps_windows/engine/translate_recommend_auth/recommend_logic.dart';
import 'package:gitapps_windows/engine/translate_recommend_auth/translate_logic.dart';

void main() {
  group('translate target', () {
    test('显式优先，auto 跟随界面，再回落系统/英文', () {
      expect(resolveTranslateTarget('ja', 'en', 'zh', 'CN'), 'ja');
      expect(resolveTranslateTarget('auto', 'en', 'zh', 'CN'), 'en');
      expect(resolveTranslateTarget('auto', 'zh', 'en'), 'zh-CN');
      expect(resolveTranslateTarget('auto', 'system', 'zh', 'TW'), 'zh-TW');
      expect(resolveTranslateTarget('auto', 'system', 'zh', 'CN'), 'zh-CN');
      expect(resolveTranslateTarget('auto', 'system', 'xx'), 'en');
      expect(resolveTranslateTarget('bogus', 'de', 'en'), 'de');
    });
    test('已是目标语种判定', () {
      expect(isMostlyTarget('这是一个中文简介说明', 'zh-CN'), isTrue);
      expect(isMostlyTarget('A useful desktop app', 'zh-CN'), isFalse);
      expect(isMostlyTarget('A useful desktop app', 'en'), isTrue);
      // 拉丁分不开英德：目标德文不误判为已是德文。
      expect(isMostlyTarget('A useful desktop app', 'de'), isFalse);
      expect(isMostlyTarget('12345 !!!', 'ja'), isTrue);
      expect(detectSourceLanguage('これはテストです'), 'ja');
      expect(detectSourceLanguage('中文说明文字'), 'zh-CN');
    });
  });

  group('translate engine chain', () {
    test('按目标特调与手动顺序尊重', () {
      expect(recommendedTranslateEngineOrder('zh-CN').first, 'bing');
      expect(recommendedTranslateEngineOrder('ja').first, 'google');
      expect(recommendedTranslateEngineOrder('de').first, 'google');
      // 默认顺序 + 目标日文 → 特调链；关掉 google 后 bing 居首。
      final ja = resolveTranslateEngines(
        defaultTranslateEngineOrder,
        ['google'],
        'ja',
      );
      expect(ja.first, 'bing');
      expect(ja, isNot(contains('google')));
      // 手动顺序不被特调覆盖，死线手动排入保留、未知 id 剔除。
      final manual = resolveTranslateEngines(
        ['lingva', 'youdao', 'bogus', 'bing'],
        [],
        'ja',
      );
      expect(manual.take(3), ['lingva', 'youdao', 'bing']);
      expect(manual, isNot(contains('bogus')));
      // 旧默认顺序视为未手动，迁到新链不含死线居前。
      expect(isLegacyDefaultTranslateOrder(legacyDefaultTranslateOrders[0]),
          isTrue);
      expect(
        resolveTranslateEngines(legacyDefaultTranslateOrders[0], [], 'zh-CN'),
        defaultTranslateEngineOrder,
      );
    });
    test('自动换源：上次成功/测速/冷却', () {
      expect(
        orderTranslateEnginesForAutoSwitch(
          ['bing', 'google', 'mozhi'],
          lastSuccessful: 'mozhi',
          coolingDown: {'google'},
        ),
        ['mozhi', 'bing', 'google'],
      );
      expect(
        orderTranslateEnginesForAutoSwitch(
          ['bing', 'google', 'mozhi'],
          latencyMs: {'google': 100, 'bing': 500},
        ),
        ['google', 'bing', 'mozhi'],
      );
    });
    test('节点健康/评分/熔断/分配', () {
      var h = const TranslateNodeHealth();
      h = h.record(ok: true, ms: 1000);
      expect(h.samples, 1);
      expect(h.successRate, 1);
      h = h.record(ok: false, ms: 1000);
      expect(h.consecutiveFail, 1);
      expect(translateCircuitCooldown(1), const Duration(seconds: 90));
      expect(translateCircuitCooldown(99), const Duration(seconds: 900));
      // 观察节点未连续成功 3 次排链尾。
      expect(translateNodeScore('lingva', latencyMs: 10),
          greaterThan(translateNodeScore('bing', latencyMs: 10)));
      expect(pickTranslateNode(['bing', 'google', 'lingva'], {'bing': 2}),
          'google');
      expect(TranslateNodeHealth.fromJson(h.toJson())?.samples, 2);
    });
  });

  group('translate cache & credential guard', () {
    test('缓存键含目标、LRU、空/原文/凭据不入缓存', () {
      final cache = TranslateCache(cap: 2);
      cache.put('zh-CN', ' hello ', const TranslateResult('你好', 'bing'));
      expect(cache.get('zh-CN', 'hello')?.text, '你好');
      expect(cache.get('ja', 'hello'), isNull);
      cache.put('zh-CN', 'a', const TranslateResult('', 'bing'));
      cache.put('zh-CN', 'b', const TranslateResult('b', '原文'));
      expect(cache.length, 1);
      cache.put('zh-CN', 'x', const TranslateResult('x', 'bing'));
      cache.get('zh-CN', 'hello'); // 命中移队尾
      cache.put('zh-CN', 'y', const TranslateResult('y', 'bing'));
      expect(cache.get('zh-CN', 'hello'), isNotNull);
      expect(cache.get('zh-CN', 'x'), isNull);
      expect(translateCacheKey('zh-CN', 'ghp_1234567890abcd'), isNull);
    });
    test('凭据形态拦截与普通文案放行', () {
      expect(looksLikeCredentialText('password manager for teams'), isFalse);
      expect(looksLikeCredentialText('token refresh support'), isFalse);
      expect(looksLikeCredentialText('api_key=abcd1234efgh'), isTrue);
      expect(looksLikeCredentialText('Bearer abcdefgh1234'), isTrue);
      expect(looksLikeCredentialText('设备码: ABCD-1234'), isTrue);
    });
    test('URL 掩码往返', () {
      final m = maskSensitiveForUrlQuery('mail me at a@b.com please');
      expect(m.masked, isNot(contains('a@b.com')));
      expect(restoreMaskedSensitive(m.masked, m.secrets),
          'mail me at a@b.com please');
    });
    test('分片与按钮状态', () {
      expect(chunkText('one two three four five', 7).every((c) => c.length <= 8),
          isTrue);
      expect(
        resolveTranslateButtonState(
          enabled: true,
          activity: const TranslateActivity(pending: 1),
        ),
        TranslateButtonState.translating,
      );
      expect(
        resolveTranslateButtonState(
          enabled: false,
          activity: const TranslateActivity(failed: true),
        ),
        TranslateButtonState.translate,
      );
    });
  });

  group('recommend signals', () {
    test('下载星标强、停留弱、先下载后星标最强', () {
      final star = signalBaseScore(RecoSignal.star);
      final download = signalBaseScore(RecoSignal.downloadComplete);
      final dwell = signalBaseScore(RecoSignal.cardDwell, dwellMs: 5000);
      final detailDwell =
          signalBaseScore(RecoSignal.detailDwell, dwellMs: 20000, scrolled: true);
      expect(star, 4);
      expect(download, 2.5);
      expect(dwell, lessThan(1));
      expect(detailDwell, lessThan(star));
      expect(downloadThenStarScore(), 6.5);
      expect(downloadThenStarScore(),
          greaterThan(signalBaseScore(RecoSignal.installSuccess)));
      expect(signalBaseScore(RecoSignal.downloadFail), 0);
      expect(signalBaseScore(RecoSignal.installFail), 0);
      expect(
        signalBaseScore(RecoSignal.installSuccess,
            downloadAlreadyCredited: true),
        3.5,
      );
      expect(signalReliability(RecoSignal.downloadComplete),
          greaterThan(signalReliability(RecoSignal.cardDwell)));
      expect(signalReliability(RecoSignal.star),
          greaterThan(signalReliability(RecoSignal.impression)));
    });
    test('卸载惩罚分档', () {
      expect(
        uninstallPenalty(installedAge: const Duration(minutes: 5)).item,
        8,
      );
      expect(
        uninstallPenalty(installedAge: const Duration(days: 30)).item,
        4,
      );
      expect(uninstallPenalty(rollbackToOldVersion: true).category, 0);
      expect(
        uninstallPenalty(
          installedAge: const Duration(minutes: 5),
          hasReplacement: true,
        ).category,
        0,
      );
    });
    test('衰减/合成/边际递减/质量新鲜可装', () {
      expect(decayedWeight(10, ageDays: 30, halfLifeDays: 30), closeTo(5, 1e-9));
      expect(combinedWeight(1, 2), closeTo(2.7, 1e-9));
      expect(combinedWeight(6, 2), closeTo(9.2, 1e-9));
      expect(marginalFactor(1), 1);
      expect(marginalFactor(3), closeTo(0.36, 1e-9));
      final qWin = qualityScore(
        stars: 10000,
        downloadCount: 100000,
        forks: 1000,
        description: 'a sufficiently long description here',
        licenseName: 'MIT',
        hasWindowsInstaller: true,
      );
      final qNo = qualityScore(
        stars: 10000,
        downloadCount: 100000,
        forks: 1000,
        description: 'a sufficiently long description here',
        licenseName: 'MIT',
        hasWindowsInstaller: false,
      );
      expect(qWin - qNo, closeTo(0.15, 1e-9));
      expect(installableScore(hasWindowsInstaller: false, installerUnknown: true),
          0.4);
      expect(
        freshnessScore(
          pushedAt: DateTime(2027, 1, 1),
          now: DateTime(2027, 1, 2),
        ),
        greaterThan(0.9),
      );
    });
    test('探索比例与满足压制', () {
      expect(exploreRatio(isCold: true, isMature: false), 0.40);
      expect(exploreRatio(isCold: false, isMature: true), 0.25);
      expect(
        exploreRatio(
          isCold: true,
          isMature: false,
          session: RecoSessionKind.urgentPurpose,
        ),
        0.10,
      );
      final base = candidateScore(
        relevance: 1,
        quality: 1,
        freshness: 1,
        installable: 1,
      );
      final suppressed = candidateScore(
        relevance: 1,
        quality: 1,
        freshness: 1,
        installable: 1,
        satisfaction: 1,
      );
      expect(suppressed, closeTo(base * 0.15, 1e-9));
    });
    test('防茧房重排：同类配额/连续上限/探索落位/不丢候选', () {
      final candidates = [
        for (var i = 0; i < 10; i++)
          RecoCandidatePure(
            key: 'a$i',
            score: 10 - i * 0.1,
            category: 'music',
            author: 'same',
          ),
        for (var i = 0; i < 30; i++)
          RecoCandidatePure(
            key: 'b$i',
            score: 5 - i * 0.1,
            category: 'cat$i',
            author: 'auth$i',
            isExplore: i.isEven,
            quality: 0.8,
          ),
      ];
      final out = rerankDiverse(candidates, exploreRatioValue: 0.3, limit: 20);
      expect(out.length, 20);
      expect(out.map((c) => c.key).toSet().length, out.length);
      // 无 limit 时不丢候选。
      expect(rerankDiverse(candidates).length, candidates.length);
      // 前 20 同类 music 不超过配额 3（守卫放宽只在无异类可选时）。
      expect(
        out.take(20).where((c) => c.category == 'music').length,
        lessThanOrEqualTo(3),
      );
      // 不连续 3 个同类。
      for (var i = 2; i < out.length; i++) {
        expect(
          out[i].category == out[i - 1].category &&
              out[i].category == out[i - 2].category,
          isFalse,
        );
      }
      // 探索位有落位。
      expect(out.take(10).any((c) => c.isExplore), isTrue);
      final guard = diversityGuard(['a', 'a', 'a', 'a', 'b', 'c']);
      expect(guard.entropyGuard, isTrue);
    });
  });

  group('auth credential bundle', () {
    const now = 1000000000000;
    test('过期/临过期/刷新判定', () {
      final cred = GithubCredential.fromOAuthJson(
        {
          'access_token': 'a',
          'refresh_token': 'r',
          'expires_in': 8 * 3600,
          'refresh_token_expires_in': 180 * 24 * 3600,
        },
        nowMs: now,
      );
      expect(cred.hasRefresh, isTrue);
      expect(shouldRefreshCredential(cred, nowMs: now), isFalse);
      expect(
        shouldRefreshCredential(cred, nowMs: cred.expiresAtMs - 60 * 1000),
        isTrue,
      );
      expect(shouldRefreshCredential(cred, nowMs: now, force: true), isTrue);
      // 无 refresh（PAT/旧存档）永不刷；refresh 过期不再刷。
      const pat = GithubCredential(accessToken: 'p');
      expect(shouldRefreshCredential(pat, nowMs: now, force: true), isFalse);
      expect(pat.expiringSoonAt(now + 999999999), isFalse);
      final deadRefresh = GithubCredential(
        accessToken: 'a',
        refreshToken: 'r',
        expiresAtMs: now - 1,
        refreshExpiresAtMs: now - 1,
      );
      expect(shouldRefreshCredential(deadRefresh, nowMs: now, force: true),
          isFalse);
    });
    test('刷新合并与错误定案', () {
      const old = GithubCredential(
        accessToken: 'a1',
        refreshToken: 'r1',
        expiresAtMs: 1,
        refreshExpiresAtMs: 99,
      );
      const noNew = GithubCredential(accessToken: 'a2', expiresAtMs: 2);
      final merged = mergeRefreshedCredential(old, noNew);
      expect(merged.refreshToken, 'r1');
      expect(merged.refreshExpiresAtMs, 99);
      const rotated = GithubCredential(
        accessToken: 'a3',
        refreshToken: 'r3',
        expiresAtMs: 3,
        refreshExpiresAtMs: 100,
      );
      expect(mergeRefreshedCredential(old, rotated).refreshToken, 'r3');
      expect(refreshErrorNeedsRelogin('invalid_grant'), isTrue);
      expect(refreshErrorNeedsRelogin('bad_refresh_token'), isTrue);
      expect(refreshErrorNeedsRelogin('network'), isFalse);
    });
    test('编解码往返且 toString 不泄漏', () {
      const cred = GithubCredential(
        accessToken: 'secret-access',
        refreshToken: 'secret-refresh',
        expiresAtMs: 123,
        refreshExpiresAtMs: 456,
      );
      final back = GithubCredential.decodeFromVault(cred.encodeForVault());
      expect(back?.accessToken, 'secret-access');
      expect(back?.refreshToken, 'secret-refresh');
      expect(back?.expiresAtMs, 123);
      expect(cred.toString(), isNot(contains('secret')));
      expect(GithubCredential.decodeFromVault('plainpat')?.accessToken,
          'plainpat');
      expect(GithubCredential.decodeFromVault(''), isNull);
      expect(GithubCredential.decodeFromVault('{"a":""}'), isNull);
    });
  });

  group('auth device flow pure', () {
    test('通道轮换/退避/等待（无加速线路通道）', () {
      expect(deviceFlowPollChannelOrder('route'),
          ['direct', 'doh']); // 旧加速通道不迁，回落直连序
      expect(nextDeviceFlowPollChannel(['direct', 'doh'], 'doh'), 'direct');
      expect(deviceFlowSlowDownInterval(current: 5, responseInterval: null), 10);
      expect(deviceFlowSlowDownInterval(current: 5, responseInterval: 7), 7);
      expect(
        deviceFlowFailureBackoffInterval(
          baseInterval: 5,
          consecutiveFailures: 1,
          channelCount: 2,
        ),
        5,
      );
      expect(
        deviceFlowFailureBackoffInterval(
          baseInterval: 5,
          consecutiveFailures: 99,
          channelCount: 2,
        ),
        15,
      );
      final now = DateTime(2027);
      expect(
        deviceFlowPollWait(
          intervalSeconds: 5,
          now: now,
          deadline: now.add(const Duration(seconds: 3)),
        ),
        const Duration(seconds: 3),
      );
      expect(
        deviceFlowPollWait(intervalSeconds: 5, now: now, deadline: now),
        Duration.zero,
      );
    });
    test('授权地址白名单与 PAT 净化', () {
      expect(
        buildGithubVerificationUrl(userCode: 'ABCD-1234'),
        'https://github.com/login/device?user_code=ABCD-1234',
      );
      expect(
        buildGithubVerificationUrl(
          verificationUriComplete:
              'https://evil.example/login/device?user_code=ABCD-1234',
          userCode: 'ABCD-1234',
        ),
        'https://github.com/login/device?user_code=ABCD-1234',
      );
      expect(safeGithubVerificationUri('https://github.com/settings'), isNull);
      expect(sanitizePatToken(' ghp_1234567890abcdefghij\n'),
          'ghp_1234567890abcdefghij');
      expect(sanitizePatToken('short'), isNull);
      expect(
        isValidDeviceFlowResponse({'error': 'authorization_pending'},
            start: false),
        isTrue,
      );
      expect(isValidDeviceFlowResponse({'error': 'whatever'}, start: false),
          isFalse);
    });
    test('账号索引去重/置顶/存储键', () {
      final accounts = dedupeGithubAccounts(const [
        GithubAccountRef('Alice'),
        GithubAccountRef('alice'),
        GithubAccountRef('bob'),
      ]);
      expect(accounts.map((a) => a.login), ['Alice', 'bob']);
      expect(
        upsertGithubAccount(accounts, const GithubAccountRef('BOB'))
            .map((a) => a.login),
        ['BOB', 'Alice'],
      );
      expect(githubAccountAlreadyExists(accounts, 'ALICE'), isTrue);
      expect(githubTokenStorageKey('Alice/../x'), 'github_token_alice----x');
      final parsed = parseGithubAccountIndex({
        'active': 'nobody',
        'accounts': [
          {'login': 'alice'},
          {'login': 'ALICE'},
          {'login': ''},
          'junk',
        ],
      });
      expect(parsed.active, 'alice');
      expect(parsed.accounts.length, 1);
    });
    test('重定向剥凭据头', () {
      final cross = redirectHeaderPolicy(
        Uri.parse('https://api.github.com/a'),
        Uri.parse('https://example.com/b'),
      );
      expect(cross.stripAuthorization, isTrue);
      expect(cross.stripAccelKey, isTrue);
      final same = redirectHeaderPolicy(
        Uri.parse('https://api.github.com/a'),
        Uri.parse('https://api.github.com/b'),
      );
      expect(same.stripAuthorization, isFalse);
    });
  });
}
