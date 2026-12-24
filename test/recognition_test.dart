import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/recognition_logic.dart';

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
}
