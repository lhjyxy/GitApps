// lhjyxy99
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/l10n.dart';

void main() {
  setUp(() => L10n.setting = 'zh');
  tearDown(() => L10n.setting = 'system');
  test('formatCount 分级与去 .0', () {
    expect(formatCount(0), '0');
    expect(formatCount(999), '999');
    expect(formatCount(1000), '1k');
    expect(formatCount(6400), '6.4k');
    expect(formatCount(10000), '1万');
    expect(formatCount(26000), '2.6万');
    expect(formatCount(123456789), '1.2亿');
  });
}
