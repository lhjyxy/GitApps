// GitApps · 作者 lhjyxy99（雪鉴憬潜）
// 预览版3 闪退/兼容回归：IPA 流式解析、深链、玻璃降级、
// 安装方式 id、错误日志。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/diagnostics.dart';
import 'package:gitapps/engine/ios_install.dart';
import 'package:gitapps/engine/link_parse.dart';
import 'package:gitapps/engine/platform.dart';

/// 构造最小 zip（stored）：Payload/Test.app/Info.plist + 一个
/// 大文件条目（稀疏填充，验证不整包入内存也能解析）。
Uint8List buildIpa({int fillerBytes = 0}) {
  final plist = utf8.encode(
    '<?xml version="1.0"?><plist><dict>'
    '<key>CFBundleIdentifier</key><string>com.example.test</string>'
    '<key>CFBundleShortVersionString</key><string>2.3.4</string>'
    '<key>CFBundleVersion</key><string>42</string>'
    '<key>MinimumOSVersion</key><string>15.0</string>'
    '</dict></plist>',
  );
  final entries = <(String, Uint8List)>[
    ('Payload/Test.app/Info.plist', Uint8List.fromList(plist)),
    if (fillerBytes > 0) ('Payload/Test.app/big.bin', Uint8List(fillerBytes)),
    ('Payload/Test.app/PlugIns/Ext.appex/Info.plist', Uint8List(0)),
  ];
  final out = BytesBuilder();
  final central = BytesBuilder();
  for (final (name, data) in entries) {
    final nameBytes = utf8.encode(name);
    final offset = out.length;
    final local = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint32(18, data.length, Endian.little)
      ..setUint32(22, data.length, Endian.little)
      ..setUint16(26, nameBytes.length, Endian.little);
    out
      ..add(local.buffer.asUint8List())
      ..add(nameBytes)
      ..add(data);
    final cd = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint32(20, data.length, Endian.little)
      ..setUint32(24, data.length, Endian.little)
      ..setUint16(28, nameBytes.length, Endian.little)
      ..setUint32(42, offset, Endian.little);
    central
      ..add(cd.buffer.asUint8List())
      ..add(nameBytes);
  }
  final cdBytes = central.takeBytes();
  final eocd = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, entries.length, Endian.little)
    ..setUint16(10, entries.length, Endian.little)
    ..setUint32(12, cdBytes.length, Endian.little)
    ..setUint32(16, out.length, Endian.little);
  out
    ..add(cdBytes)
    ..add(eocd.buffer.asUint8List());
  return out.takeBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('IPA 流式解析：大文件条目不整包入内存仍解析正确', () async {
    final dir = await Directory.systemTemp.createTemp('ipa_test');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/test.ipa');
    await file.writeAsBytes(buildIpa(fillerBytes: 8 * 1024 * 1024));
    final info = await PlatformBridge.instance.ipaPackageInfo(file.path);
    expect(info, isNotNull);
    expect(info!.packageName, 'com.example.test');
    expect(info.versionName, '2.3.4');
    expect(info.versionCode, 42);
    expect(info.minOsVersion, '15.0');
    expect(info.hasExtensions, isTrue);
  });

  test('IPA 畸形文件返回 null 不崩', () async {
    final dir = await Directory.systemTemp.createTemp('ipa_bad');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/bad.ipa');
    await file.writeAsBytes(List.filled(1024, 7));
    expect(await PlatformBridge.instance.ipaPackageInfo(file.path), isNull);
    expect(
      await PlatformBridge.instance.ipaPackageInfo('${dir.path}/none.ipa'),
      isNull,
    );
  });

  test('深链解析：home/search/repo/check-updates/renew/file', () {
    expect(parseAppDeepLink('gitapps://home')?.kind, AppDeepLinkKind.home);
    final search = parseAppDeepLink('gitapps://search?q=foo%20bar');
    expect(search?.kind, AppDeepLinkKind.search);
    expect(search?.value, 'foo bar');
    expect(
      parseAppDeepLink('gitapps://repo/lhjyxy/GitApps')?.value,
      'lhjyxy/GitApps',
    );
    expect(
      parseAppDeepLink('gitapps://repo/repo:lhjyxy/GitApps')?.value,
      'lhjyxy/GitApps',
    );
    expect(
      parseAppDeepLink('gitapps://check-updates')?.kind,
      AppDeepLinkKind.checkUpdates,
    );
    expect(parseAppDeepLink('gitapps://renew')?.kind, AppDeepLinkKind.renew);
    expect(
      parseAppDeepLink('file:///tmp/a.ipa')?.kind,
      AppDeepLinkKind.ipaFile,
    );
    expect(
      parseAppDeepLink('file:///tmp/a.json')?.kind,
      AppDeepLinkKind.jsonFile,
    );
    expect(parseAppDeepLink('unknown://x'), isNull);
    expect(parseAppDeepLink('gitapps://nope'), isNull);
  });

  test('玻璃有效档：系统上限降级不改用户档语义', () {
    const nominal = nominalSystemState;
    expect(effectiveGlassTier(3, nominal), 3);
    expect(
      effectiveGlassTier(3, (
        thermalState: 'serious',
        lowPowerMode: false,
        reduceTransparency: false,
        reduceMotion: false,
      )),
      1,
    );
    expect(
      effectiveGlassTier(2, (
        thermalState: 'nominal',
        lowPowerMode: true,
        reduceTransparency: false,
        reduceMotion: false,
      )),
      1,
    );
    expect(
      effectiveGlassTier(3, (
        thermalState: 'critical',
        lowPowerMode: false,
        reduceTransparency: false,
        reduceMotion: false,
      )),
      0,
    );
    expect(
      effectiveGlassTier(1, (
        thermalState: 'nominal',
        lowPowerMode: false,
        reduceTransparency: true,
        reduceMotion: false,
      )),
      0,
    );
    expect(effectiveGlassTier(0, nominal), 0);
  });

  test('安装方式 id 统一且旧别名可认', () {
    expect(InstallMethod.inApp.id, 'inApp');
    expect(InstallMethod.trollStore.id, 'trollStore');
    expect(InstallMethod.fromId('inApp'), InstallMethod.inApp);
    expect(InstallMethod.fromId('in_app'), InstallMethod.inApp);
    expect(InstallMethod.fromId('trollStore'), InstallMethod.trollStore);
    expect(InstallMethod.fromId('troll_store'), InstallMethod.trollStore);
    expect(InstallMethod.fromId('certificate'), InstallMethod.certificate);
  });

  test('错误日志环形封顶', () {
    final log = AppErrorLog.instance..clear();
    for (var i = 0; i < 40; i++) {
      log.record('test', 'error $i');
    }
    expect(log.entries.length, AppErrorLog.maxEntries);
    expect(log.entries.first.message, 'error 39');
    log.clear();
    expect(log.entries, isEmpty);
  });
}
