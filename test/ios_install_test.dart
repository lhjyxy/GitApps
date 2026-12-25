// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// iOS 纯逻辑单测：资产识别/挑包、五种方式决策链（组合设计
// 28 种情况的主要分支）、协议 URL 编码、安装/续签记录、IPA 预检。
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/ios_install.dart';
import 'package:gitapps/engine/ios_records.dart';
import 'package:gitapps/engine/models.dart' hide InstallRecord;

ReleaseAsset asset(String name, {int size = 1000}) =>
    ReleaseAsset(name: name, size: size, url: 'https://example.com/$name');

void main() {
  group('资产识别', () {
    test('只认 .ipa/.tipa（大小写不敏感）', () {
      expect(isIosAsset('App.ipa'), isTrue);
      expect(isIosAsset('App.TIPA'), isTrue);
      expect(isIosAsset('App.apk'), isFalse);
      expect(isIosAsset('App.app.zip'), isFalse);
      expect(isIosAsset('source.zip'), isFalse);
      expect(isIosAsset('App.dmg'), isFalse);
      expect(isIosAsset('App.ipa.sha256'), isFalse);
    });

    test('分类枚举', () {
      expect(classifyIosAsset('a.ipa'), IosAssetKind.ipa);
      expect(classifyIosAsset('a.tipa'), IosAssetKind.tipa);
      expect(classifyIosAsset('a.app.zip'), IosAssetKind.appZip);
      expect(classifyIosAsset('a.apk'), IosAssetKind.apk);
      expect(classifyIosAsset('a.tar.gz'), IosAssetKind.other);
    });
  });

  group('pickIosAsset 挑包', () {
    test('优先正式 arm64，排除 debug/simulator', () {
      final r = pickIosAsset([
        asset('app-debug-arm64.ipa'),
        asset('app-simulator.ipa'),
        asset('app-arm64.ipa'),
        asset('app-universal.ipa'),
      ]);
      expect(r.found, isTrue);
      expect(r.asset!.name, 'app-arm64.ipa');
      expect(r.candidates, 4);
    });

    test('无 arm64 时通用优先于无标记', () {
      final r = pickIosAsset([asset('app.ipa'), asset('app-universal.ipa')]);
      expect(r.asset!.name, 'app-universal.ipa');
    });

    test('正式包优先于 debug（即使 debug 是 arm64）', () {
      final r = pickIosAsset([
        asset('app-debug-arm64.ipa'),
        asset('app-universal.ipa'),
      ]);
      expect(r.asset!.name, 'app-universal.ipa');
    });

    test('默认 ipa 优先于 tipa，巨魔路线反过来', () {
      final assets = [asset('app.tipa'), asset('app.ipa')];
      expect(pickIosAsset(assets).asset!.name, 'app.ipa');
      expect(
        pickIosAsset(assets, preferTrollStore: true).asset!.name,
        'app.tipa',
      );
    });

    test('只有 APK：明确无 iOS 包', () {
      final r = pickIosAsset([asset('app-arm64.apk'), asset('notes.txt')]);
      expect(r.found, isFalse);
      expect(r.onlyApk, isTrue);
      expect(r.reason, contains('没有 iOS 安装包'));
    });

    test('只有 .app.zip：需解压说明类，不冒充可装', () {
      final r = pickIosAsset([asset('App.app.zip')]);
      expect(r.found, isFalse);
      expect(r.needsUnzip, isTrue);
      expect(r.appZipAsset!.name, 'App.app.zip');
      expect(r.reason, contains('解压'));
    });

    test('只有模拟器/旧架构包：不乱下', () {
      final r = pickIosAsset([
        asset('app-simulator.ipa'),
        asset('app-armv7.ipa'),
      ]);
      expect(r.found, isFalse);
      expect(r.candidates, 2);
      expect(r.reason, contains('模拟器'));
    });

    test('空资产列表', () {
      final r = pickIosAsset(const []);
      expect(r.found, isFalse);
      expect(r.onlyApk, isFalse);
    });

    test('同档体积小优先、体积 0 排后、结果稳定', () {
      final r = pickIosAsset([
        asset('b-arm64.ipa', size: 0),
        asset('a-arm64.ipa', size: 500),
        asset('c-arm64.ipa', size: 300),
      ]);
      expect(r.asset!.name, 'c-arm64.ipa');
    });
  });

  group('chooseInstallMethod 决策链', () {
    test('情况1：iOS 16 已装巨魔 → 巨魔，降级含分享', () {
      final d = chooseInstallMethod(
        const InstallContext(iosVersion: '16.5', hasTrollStore: true),
      );
      expect(d.method, InstallMethod.trollStore);
      expect(d.fallbacks, contains(InstallMethod.share));
      expect(d.warnings.join(), contains('放大器'));
    });

    test('情况2：iOS 16 没装巨魔无其他 → 分享+巨魔引导', () {
      final d = chooseInstallMethod(
        const InstallContext(iosVersion: '16.5', hasTrollStore: false),
      );
      expect(d.method, InstallMethod.share);
      expect(d.setupHints.join(), contains('巨魔'));
    });

    test('情况3：免费账号有电脑未配对 → 应用内安装+配对引导', () {
      final d = chooseInstallMethod(
        const InstallContext(iosVersion: '17.4', hasComputer: true),
      );
      expect(d.method, InstallMethod.inApp);
      expect(d.readyToInstall, isFalse);
      expect(d.setupHints.join(), contains('配对'));
      expect(d.warnings.join(), contains('7 天'));
    });

    test('情况4：已配对已登录回环就绪 → 应用内安装可直接执行', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '17.4',
          isPaired: true,
          loopbackReady: true,
          isLoggedInAppleId: true,
        ),
      );
      expect(d.method, InstallMethod.inApp);
      expect(d.readyToInstall, isTrue);
    });

    test('情况5：无电脑未配对无证书 → 分享+借电脑配对引导', () {
      final d = chooseInstallMethod(const InstallContext(iosVersion: '17.4'));
      expect(d.method, InstallMethod.share);
      expect(d.setupHints.join(), contains('配对'));
      expect(d.fallbacks, isNot(contains(InstallMethod.inApp)));
    });

    test('情况6：已配对但回环未就绪 → 应用内安装+回环三分支引导', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '17.4',
          isPaired: true,
          isLoggedInAppleId: true,
        ),
      );
      expect(d.method, InstallMethod.inApp);
      expect(d.setupHints.join(), contains('LocalDevVPN'));
      expect(d.setupHints.join(), contains('WireGuard'));
    });

    test('情况7：免费名额满 → 容器运行，降级含证书/分享', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '17.4',
          isPaired: true,
          loopbackReady: true,
          isLoggedInAppleId: true,
          freeSlotsFull: true,
        ),
      );
      expect(d.method, InstallMethod.container);
      expect(d.fallbacks, contains(InstallMethod.share));
      expect(d.warnings.join(), contains('名额已满'));
    });

    test('情况8：付费账号名额满也不受限 → 应用内安装', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '17.4',
          isPaired: true,
          loopbackReady: true,
          isLoggedInAppleId: true,
          isPaidDeveloperAccount: true,
          freeSlotsFull: true,
        ),
      );
      expect(d.method, InstallMethod.inApp);
    });

    test('情况9：有有效证书 iOS 16+ → 证书安装优先于应用内', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '17.4',
          hasCertificate: true,
          isPaired: true,
          loopbackReady: true,
          isLoggedInAppleId: true,
        ),
      );
      expect(d.method, InstallMethod.certificate);
      expect(d.fallbacks.first, InstallMethod.inApp);
    });

    test('情况9b：iOS 15 有证书但证书方式需 16+ → 不选证书', () {
      final d = chooseInstallMethod(
        const InstallContext(iosVersion: '15.7', hasCertificate: true),
      );
      expect(d.method, isNot(InstallMethod.certificate));
      expect(d.fallbacks, isNot(contains(InstallMethod.certificate)));
    });

    test('情况10：证书过期 → 降级并警告换证', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '17.4',
          hasCertificate: true,
          certificateExpiredOrRevoked: true,
          isPaired: true,
          loopbackReady: true,
          isLoggedInAppleId: true,
        ),
      );
      expect(d.method, InstallMethod.inApp);
      expect(d.warnings.join(), contains('证书已过期'));
    });

    test('情况11：已越狱（高版本）→ 巨魔/越狱安装', () {
      final d = chooseInstallMethod(
        const InstallContext(iosVersion: '17.4', isJailbroken: true),
      );
      expect(d.method, InstallMethod.trollStore);
    });

    test('情况13：不愿输 Apple ID → 不走应用内安装', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '17.4',
          hasComputer: true,
          willingToLoginAppleId: false,
        ),
      );
      expect(d.method, InstallMethod.share);
      expect(d.fallbacks, isNot(contains(InstallMethod.inApp)));
    });

    test('情况16：带扩展+名额满 → 不自动选容器，警告权限', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '17.4',
          freeSlotsFull: true,
          ipaHasExtensions: true,
          ipaNeedsPush: true,
        ),
      );
      expect(d.method, InstallMethod.share);
      expect(d.fallbacks, isNot(contains(InstallMethod.container)));
      expect(d.warnings.join(), contains('扩展'));
    });

    test('情况16b：带扩展+已装巨魔 → 巨魔保权限', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '16.5',
          hasTrollStore: true,
          ipaHasExtensions: true,
        ),
      );
      expect(d.method, InstallMethod.trollStore);
    });

    test('情况18：存储不足 → 分享（复制直链）', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '16.5',
          hasTrollStore: true,
          hasEnoughStorage: false,
        ),
      );
      expect(d.method, InstallMethod.share);
      expect(d.reason, contains('存储空间不足'));
    });

    test('情况26：检测到 SideStore → 分享跳转+弱检测警告', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '17.4',
          detectedTools: {SideloadTool.sideStore},
        ),
      );
      expect(d.method, InstallMethod.share);
      expect(d.warnings.join(), contains('不保证'));
    });

    test('已装 LiveContainer 且无其他路线 → 容器运行', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '17.4',
          detectedTools: {SideloadTool.liveContainer},
        ),
      );
      expect(d.method, InstallMethod.container);
      expect(d.readyToInstall, isTrue);
    });

    test('iOS 14 无巨魔 → 分享（应用内/证书/容器均未解锁）', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '14.8',
          hasComputer: true,
          hasCertificate: true,
        ),
      );
      expect(d.method, InstallMethod.share);
      expect(d.fallbacks, isEmpty);
    });

    test('巨魔版本范围：17.0 可、17.1 自报有巨魔也不选', () {
      expect(trollStoreSupportsIos('14.0'), isTrue);
      expect(trollStoreSupportsIos('17.0'), isTrue);
      expect(trollStoreSupportsIos('17.0.1'), isFalse);
      expect(trollStoreSupportsIos('13.7'), isFalse);
      final d = chooseInstallMethod(
        const InstallContext(iosVersion: '17.1', hasTrollStore: true),
      );
      expect(d.method, isNot(InstallMethod.trollStore));
    });

    test('用户偏好可用时优先', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '17.4',
          hasCertificate: true,
          userPreference: InstallMethod.share,
        ),
      );
      expect(d.method, InstallMethod.share);
      expect(d.reason, contains('偏好'));
      expect(d.fallbacks, contains(InstallMethod.certificate));
    });

    test('用户偏好不可用时降级并说明，不假成功', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '17.4',
          userPreference: InstallMethod.certificate,
        ),
      );
      expect(d.method, InstallMethod.share);
      expect(d.warnings.join(), contains('证书安装'));
      expect(d.warnings.join(), contains('不可用'));
    });

    test('降级链不含已选方式且分享殿后', () {
      final d = chooseInstallMethod(
        const InstallContext(
          iosVersion: '16.5',
          hasTrollStore: true,
          hasCertificate: true,
          isPaired: true,
          loopbackReady: true,
          isLoggedInAppleId: true,
        ),
      );
      expect(d.method, InstallMethod.trollStore);
      expect(d.fallbacks, [
        InstallMethod.certificate,
        InstallMethod.inApp,
        InstallMethod.container,
        InstallMethod.share,
      ]);
    });
  });

  group('协议 URL 构造与编码', () {
    const plain = 'https://example.com/app.ipa';
    const withQuery = 'https://example.com/app.ipa?token=a b&x=1=2';

    test('五种协议基本形态', () {
      expect(
        trollStoreUrl(plain),
        'apple-magnifier://install?url=https%3A%2F%2Fexample.com%2Fapp.ipa',
      );
      expect(sideStoreUrl(plain), startsWith('sidestore://install?url='));
      expect(altStoreUrl(plain), startsWith('altstore://install?url='));
      expect(
        altStoreClassicUrl(plain),
        startsWith('altstore-classic://install?url='),
      );
      expect(
        liveContainerUrl(plain),
        startsWith('livecontainer://install?url='),
      );
      // Feather 是路径式，不是 ?url=
      expect(featherUrl(plain), startsWith('feather://install/https%3A'));
      expect(featherUrl(plain), isNot(contains('?url=')));
    });

    test('直链含查询参数整体编码，不串参数', () {
      for (final url in [
        trollStoreUrl(withQuery),
        sideStoreUrl(withQuery),
        altStoreUrl(withQuery),
        liveContainerUrl(withQuery),
        featherUrl(withQuery),
      ]) {
        expect(url, contains('%3Ftoken%3D'));
        expect(url, contains('%26x%3D1%3D2'));
        expect(url, contains('a%20b'));
        // 编码后不应再出现未编码的 & 把参数串出去。
        expect(url.contains('&'), isFalse, reason: url);
      }
    });

    test('编码可逆：解码还原直链', () {
      final url = sideStoreUrl(withQuery);
      final encoded = url.split('?url=').last;
      expect(Uri.decodeComponent(encoded), withQuery);
    });

    test('无公开协议工具返回 null，不编造 scheme', () {
      expect(installUrlForTool(SideloadTool.eSign, plain), isNull);
      expect(installUrlForTool(SideloadTool.gBox, plain), isNull);
      expect(installUrlForTool(SideloadTool.scarlet, plain), isNull);
      expect(installUrlForTool(SideloadTool.feather, plain), featherUrl(plain));
    });

    test('非法直链抛 ArgumentError', () {
      expect(() => trollStoreUrl(''), throwsArgumentError);
      expect(
        () => sideStoreUrl('ftp://example.com/a.ipa'),
        throwsArgumentError,
      );
      expect(() => featherUrl('not a url'), throwsArgumentError);
    });
  });

  group('安装/续签记录', () {
    final installed = DateTime.utc(2026, 12, 25, 10);

    IosInstallRecord record({
      InstallMethod method = InstallMethod.inApp,
      DateTime? expiresAt,
      bool withDefault = false,
    }) => withDefault
        ? IosInstallRecord.withDefaultExpiry(
            repoFullName: 'lhjyxy/GitApps',
            version: 'v1.5.1.4',
            method: method,
            bundleId: 'com.lhjyxy99.gitapps',
            installedAt: installed,
          )
        : IosInstallRecord(
            repoFullName: 'lhjyxy/GitApps',
            version: 'v1.5.1.4',
            method: method,
            bundleId: 'com.lhjyxy99.gitapps',
            installedAt: installed,
            expiresAt: expiresAt,
          );

    test('默认到期：免费7天/付费1年/证书1年/巨魔永久/分享未知', () {
      expect(
        IosInstallRecord.defaultExpiry(
          method: InstallMethod.inApp,
          installedAt: installed,
        ),
        installed.add(const Duration(days: 7)),
      );
      expect(
        IosInstallRecord.defaultExpiry(
          method: InstallMethod.inApp,
          installedAt: installed,
          isPaidDeveloperAccount: true,
        ),
        installed.add(const Duration(days: 365)),
      );
      expect(
        IosInstallRecord.defaultExpiry(
          method: InstallMethod.certificate,
          installedAt: installed,
        ),
        installed.add(const Duration(days: 365)),
      );
      expect(
        IosInstallRecord.defaultExpiry(
          method: InstallMethod.trollStore,
          installedAt: installed,
        ),
        isNull,
      );
      expect(
        IosInstallRecord.defaultExpiry(
          method: InstallMethod.share,
          installedAt: installed,
        ),
        isNull,
      );
    });

    test('状态：正常/临期7天内/已过期/永久/未知', () {
      final r = record(withDefault: true); // 7 天到期
      expect(r.statusAt(installed), RecordExpiryStatus.expiringSoon);
      expect(
        r.statusAt(installed.add(const Duration(days: 6))),
        RecordExpiryStatus.expiringSoon,
      );
      expect(
        r.statusAt(installed.add(const Duration(days: 7))),
        RecordExpiryStatus.expired,
      );
      final cert = record(method: InstallMethod.certificate, withDefault: true);
      expect(cert.statusAt(installed), RecordExpiryStatus.ok);
      expect(
        cert.statusAt(installed.add(const Duration(days: 360))),
        RecordExpiryStatus.expiringSoon,
      );
      final troll = record(method: InstallMethod.trollStore, withDefault: true);
      expect(
        troll.statusAt(installed.add(const Duration(days: 3650))),
        RecordExpiryStatus.permanent,
      );
      final share = record(method: InstallMethod.share, withDefault: true);
      expect(share.statusAt(installed), RecordExpiryStatus.unknown);
    });

    test('巨魔即使误填到期时间也按永久', () {
      final r = record(method: InstallMethod.trollStore, expiresAt: installed);
      expect(r.isPermanent, isTrue);
      expect(
        r.statusAt(installed.add(const Duration(days: 1))),
        RecordExpiryStatus.permanent,
      );
      expect(r.reminderAt(), isNull);
    });

    test('剩余天数向上取整、过期为非正', () {
      final r = record(withDefault: true);
      expect(r.daysRemainingAt(installed), 7);
      expect(
        r.daysRemainingAt(installed.add(const Duration(days: 6, hours: 12))),
        1,
      );
      expect(r.daysRemainingAt(installed.add(const Duration(days: 8))), -1);
      expect(
        record(method: InstallMethod.trollStore).daysRemainingAt(installed),
        isNull,
      );
    });

    test('续签提醒：7天签名提前2天、1年提前7天', () {
      final free = record(withDefault: true);
      expect(free.reminderLead, const Duration(days: 2));
      expect(free.reminderAt(), installed.add(const Duration(days: 5)));
      expect(
        free.shouldRemindAt(installed.add(const Duration(days: 4))),
        isFalse,
      );
      expect(
        free.shouldRemindAt(installed.add(const Duration(days: 5))),
        isTrue,
      );
      expect(
        free.shouldRemindAt(installed.add(const Duration(days: 30))),
        isTrue,
      );
      final cert = record(method: InstallMethod.certificate, withDefault: true);
      expect(cert.reminderLead, const Duration(days: 7));
      expect(cert.reminderAt(), installed.add(const Duration(days: 358)));
    });

    test('提醒提前量超过有效期时不早于安装时间', () {
      final r = record(withDefault: true);
      expect(r.reminderAt(lead: const Duration(days: 30)), installed);
    });

    test('JSON 序列化往返', () {
      final r = record(withDefault: true);
      final back = IosInstallRecord.fromJson(
        r.toJson().cast<String, dynamic>(),
      );
      expect(back, r);
      expect(back.method, InstallMethod.inApp);
      final troll = record(method: InstallMethod.trollStore, withDefault: true);
      final trollBack = IosInstallRecord.fromJson(
        troll.toJson().cast<String, dynamic>(),
      );
      expect(trollBack, troll);
      expect(trollBack.expiresAt, isNull);
    });

    test('畸形 JSON 宽容解析不崩溃', () {
      final r = IosInstallRecord.fromJson(const {
        'repoFullName': 42,
        'method': 'nonsense',
        'installedAt': 'not-a-date',
        'expiresAt': 123,
      });
      expect(r.repoFullName, '');
      expect(r.method, InstallMethod.share);
      expect(r.expiresAt, isNull);
      expect(r.statusAt(installed), RecordExpiryStatus.unknown);
    });

    test('按紧急程度排序：过期>临期>正常>未知>永久', () {
      final expired = record(
        expiresAt: installed.subtract(const Duration(days: 1)),
      );
      final soon = record(withDefault: true);
      final ok = record(method: InstallMethod.certificate, withDefault: true);
      final unknown = record(method: InstallMethod.share);
      final permanent = record(method: InstallMethod.trollStore);
      final sorted = sortedByUrgency([
        permanent,
        unknown,
        ok,
        soon,
        expired,
      ], now: installed);
      expect(sorted, [expired, soon, ok, unknown, permanent]);
    });
  });

  group('IPA 预检', () {
    test('正常包可装无原因', () {
      final r = preflightIpa(
        info: const IpaInfo(minimumOsVersion: '15.0', architectures: ['arm64']),
        deviceIosVersion: '17.4',
        method: InstallMethod.inApp,
      );
      expect(r.verdict, PreflightVerdict.installable);
      expect(r.canInstall, isTrue);
      expect(r.reasons, isEmpty);
    });

    test('最低系统高于设备 → 不可装并说明', () {
      final r = preflightIpa(
        info: const IpaInfo(minimumOsVersion: '18.0', architectures: ['arm64']),
        deviceIosVersion: '17.4',
      );
      expect(r.verdict, PreflightVerdict.blocked);
      expect(r.canInstall, isFalse);
      expect(r.reasons.join(), contains('18.0'));
    });

    test('最低系统等于设备 → 可装', () {
      final r = preflightIpa(
        info: const IpaInfo(minimumOsVersion: '17.4', architectures: ['arm64']),
        deviceIosVersion: '17.4',
      );
      expect(r.verdict, PreflightVerdict.installable);
    });

    test('加密包 → 不可装', () {
      final r = preflightIpa(
        info: const IpaInfo(
          minimumOsVersion: '15.0',
          architectures: ['arm64'],
          isEncrypted: true,
        ),
        deviceIosVersion: '17.4',
      );
      expect(r.verdict, PreflightVerdict.blocked);
      expect(r.reasons.join(), contains('加密'));
    });

    test('模拟器/32位架构 → 不可装；通用包含 arm64 可装', () {
      expect(
        preflightIpa(
          info: const IpaInfo(
            minimumOsVersion: '15.0',
            architectures: ['x86_64'],
          ),
          deviceIosVersion: '17.4',
        ).verdict,
        PreflightVerdict.blocked,
      );
      expect(
        preflightIpa(
          info: const IpaInfo(
            minimumOsVersion: '15.0',
            architectures: ['armv7'],
          ),
          deviceIosVersion: '17.4',
        ).verdict,
        PreflightVerdict.blocked,
      );
      expect(
        preflightIpa(
          info: const IpaInfo(
            minimumOsVersion: '15.0',
            architectures: ['arm64', 'x86_64'],
          ),
          deviceIosVersion: '17.4',
        ).verdict,
        PreflightVerdict.installable,
      );
    });

    test('未知字段 → 警告不假报可装', () {
      final r = preflightIpa(info: const IpaInfo(), deviceIosVersion: '17.4');
      expect(r.verdict, PreflightVerdict.warning);
      expect(r.canInstall, isTrue);
      expect(r.reasons.length, 2);
    });

    test('带扩展：容器不可装、应用内警告、巨魔无警告', () {
      const info = IpaInfo(
        minimumOsVersion: '15.0',
        architectures: ['arm64'],
        extensionCount: 2,
        needsPush: true,
      );
      expect(
        preflightIpa(
          info: info,
          deviceIosVersion: '17.4',
          method: InstallMethod.container,
        ).verdict,
        PreflightVerdict.blocked,
      );
      final inApp = preflightIpa(
        info: info,
        deviceIosVersion: '17.4',
        method: InstallMethod.inApp,
      );
      expect(inApp.verdict, PreflightVerdict.warning);
      expect(inApp.reasons.join(), contains('2 个扩展'));
      expect(
        preflightIpa(
          info: info,
          deviceIosVersion: '16.5',
          method: InstallMethod.trollStore,
        ).verdict,
        PreflightVerdict.installable,
      );
    });

    test('多问题取最严重档且原因全列', () {
      final r = preflightIpa(
        info: const IpaInfo(
          minimumOsVersion: '18.0',
          architectures: ['arm64'],
          isEncrypted: true,
          extensionCount: 1,
        ),
        deviceIosVersion: '17.4',
        method: InstallMethod.inApp,
      );
      expect(r.verdict, PreflightVerdict.blocked);
      expect(r.reasons.length, 3);
    });
  });

  group('版本号工具', () {
    test('解析与比较', () {
      expect(parseIosVersion('17.0.1'), [17, 0, 1]);
      expect(parseIosVersion(''), isEmpty);
      expect(parseIosVersion('abc'), isEmpty);
      expect(compareIosVersions('17.0', '17.0.0'), 0);
      expect(compareIosVersions('16.5', '17.0'), lessThan(0));
      expect(compareIosVersions('17.4', '16.5'), greaterThan(0));
      expect(compareIosVersions('x', '17.0'), isNull);
      expect(iosVersionAtLeast('15.0', '15.0'), isTrue);
      expect(iosVersionAtLeast('14.8', '15.0'), isFalse);
      expect(iosVersionAtLeast('', '15.0'), isFalse);
    });

    test('InstallMethod id 往返与未知回退', () {
      for (final m in InstallMethod.values) {
        expect(InstallMethod.fromId(m.id), m);
      }
      expect(InstallMethod.fromId(null), InstallMethod.share);
      expect(InstallMethod.fromId('???'), InstallMethod.share);
    });
  });
}
