import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:gitapps/engine/update_logic.dart';

void main() {
  test('arch auto default resolves by host', () {
    expect(AppSettings().targetArch, TargetArch.auto);
    expect(TargetArch.auto.resolve('windows_x64'), TargetArch.x86_64);
    expect(TargetArch.auto.resolve('windows_arm64'), TargetArch.arm64);
    expect(TargetArch.arm64.resolve('windows_x64'), TargetArch.arm64);
    expect(TargetArch.fromId(null), TargetArch.auto);
    expect(TargetArch.fromId('arm64-v8a'), TargetArch.arm64);
  });
  test('sidebar default left, old archive migrates, manual right kept', () {
    expect(AppSettings().landscapeDockSide, 'left');
    expect(AppSettings.fromJson({'landscapeDockSide': 'right'}).landscapeDockSide, 'left');
    final s = AppSettings()..landscapeDockSide = 'right';
    expect(AppSettings.fromJson(s.toJson()).landscapeDockSide, 'right');
  });
}
