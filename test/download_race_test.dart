// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 竞速选线：10 条竞速、速度排序、备选保留、探针复用。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/downloader.dart';

void main() {
  test('竞速选最快，同速直连优先', () {
    final ranked = rankRaceResults(const [
      RaceResult('direct', 1000, [1]),
      RaceResult('mirrorA', 5000, [1]),
      RaceResult('mirrorB', 1000, [1]),
    ]);
    expect(ranked.map((r) => r.url), ['mirrorA', 'direct', 'mirrorB']);
  });

  test('竞速后未测线路保留作备选不丢弃', () {
    final urls = [for (var i = 0; i < 150; i++) 'u$i'];
    final out = reorderByRace(urls, const [
      RaceResult('u3', 9000, [1]),
      RaceResult('u0', 1000, [1]),
    ]);
    expect(out.length, 150);
    expect(out.take(2), ['u3', 'u0']);
    expect(out.toSet().length, 150);
  });

  test('竞速参数：10 条、128KB、限时快速', () {
    expect(raceLineCount, 10);
    expect(raceChunkBytes, inInclusiveRange(64 * 1024, 256 * 1024));
    expect(raceTimeout.inMilliseconds, lessThanOrEqualTo(4000));
  });

  test('竞速复用与清缓存：种子最长前缀、换线复用、下次下载清空', () {
    final src = File('lib/engine/downloader.dart').readAsStringSync();
    final api = File('lib/engine/api.dart').readAsStringSync();
    // 下次下载清空上次竞速缓存（引擎+Api 两层）。
    expect(src.contains('_raceSeed = null;\n    _raceResults = const [];'), isTrue);
    expect(src.contains('_raceProgress = const [];'), isTrue);
    expect(api.contains('onRaceSnapshot?.call'), isTrue); // 并行每任务独立引擎，快照按任务回传
    // 种子取字节最长前缀，换备选线仍复用（不绑胜出 url）。
    expect(src.contains('b.bytes.length.compareTo(a.bytes.length)'), isTrue);
    expect(src.contains('seed.url == url'), isFalse);
    expect(src.contains('seed.seedUsable('), isTrue);
    expect(src.contains('expectedDigest: expectedDigest'), isTrue);
    expect(src.contains('probeEtag: probe.etag'), isTrue);
  });
}
