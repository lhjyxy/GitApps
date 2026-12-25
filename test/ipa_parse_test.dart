// GitApps iOS · 作者 lhjyxy99
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/platform.dart';

Uint8List storedZip(Map<String, List<int>> files) {
  final out = BytesBuilder();
  final central = BytesBuilder();
  for (final e in files.entries) {
    final name = utf8.encode(e.key);
    final offset = out.length;
    void u16(BytesBuilder b, int v) =>
        b.add([(v) & 0xff, (v >> 8) & 0xff]);
    void u32(BytesBuilder b, int v) =>
        b.add([v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff]);
    u32(out, 0x04034b50); u16(out, 20); u16(out, 0); u16(out, 0);
    u16(out, 0); u16(out, 0); u32(out, 0);
    u32(out, e.value.length); u32(out, e.value.length);
    u16(out, name.length); u16(out, 0);
    out.add(name); out.add(e.value);
    u32(central, 0x02014b50); u16(central, 20); u16(central, 20);
    u16(central, 0); u16(central, 0); u16(central, 0); u16(central, 0);
    u32(central, 0); u32(central, e.value.length); u32(central, e.value.length);
    u16(central, name.length); u16(central, 0); u16(central, 0);
    u16(central, 0); u16(central, 0); u32(central, 0); u32(central, offset);
    central.add(name);
  }
  final cdOffset = out.length;
  out.add(central.toBytes());
  void u16(int v) => out.add([v & 0xff, (v >> 8) & 0xff]);
  void u32(int v) =>
      out.add([v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff]);
  u32(0x06054b50); u16(0); u16(0); u16(files.length); u16(files.length);
  u32(central.length); u32(cdOffset); u16(0);
  return out.toBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('IPA Info.plist 解析 bundle id/版本/最低系统', () async {
    final plist = utf8.encode('''<?xml version="1.0"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.example.app</string>
<key>CFBundleShortVersionString</key><string>2.3.4</string>
<key>CFBundleVersion</key><string>56</string>
<key>MinimumOSVersion</key><string>15.0</string>
</dict></plist>''');
    final dir = await Directory.systemTemp.createTemp('gitapps_ipa_');
    final file = File('${dir.path}/app.ipa');
    await file.writeAsBytes(storedZip({
      'Payload/App.app/Info.plist': plist,
      'Payload/App.app/PlugIns/Widget.appex/Info.plist': plist,
    }));
    final info = await PlatformBridge.instance.ipaPackageInfo(file.path);
    expect(info?.packageName, 'com.example.app');
    expect(info?.versionName, '2.3.4');
    expect(info?.versionCode, 56);
    expect(info?.minOsVersion, '15.0');
    expect(info?.hasExtensions, isTrue);
    await dir.delete(recursive: true);
  });
}
