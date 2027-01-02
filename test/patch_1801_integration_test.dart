// 用户补丁 gitapps-1.8.0.1-fixes 整合回归：
// 已修项不重复、未修项整合、冲突取更优（JobScheduler
// 代替精确闹钟、Ackpine cancel 代替不存在的 abandon、
// 残留分片禁用尾块切分代替整轮放弃）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String read(String path) => File(path).readAsStringSync();

void main() {
  const kt = 'android/app/src/main/kotlin/com/lhjyxy99/gitapps';

  test('MainActivity http 深链入口升级 https', () {
    final main = read('$kt/MainActivity.kt');
    expect(main, contains('normalizeGithubWebUrl'));
    expect(main, contains('uri.buildUpon().scheme("https")'));
    // isGithubWebUrl 只认 https，http 不再原样放行进 WebView。
    expect(main, contains('return scheme == "https" &&'));
    expect(main, isNot(contains('scheme == "http" || scheme == "https"')));
    expect(main, contains('"backgroundHealth"'));
  });

  test('Ackpine 超时显式 cancel 且失败不假称已取消', () {
    final ack = read('$kt/AckpineSilentInstaller.kt');
    // Ackpine 0.27.0 Session 无 abandon()，只有 cancel()。
    expect(ack, isNot(contains('.abandon()')));
    expect(ack, contains('s.cancel()'));
    expect(ack, contains('sessionCancelled'));
    expect(ack, contains('系统安装会话可能未释放'));
    // FileProvider 不回落 file://（此前已修，不回退）。
    expect(ack, isNot(contains('Uri.fromFile')));
  });

  test('后台 JobScheduler 合规调度 + 健康快照 + autoCheck 门控', () {
    final bg = read('$kt/BackgroundUpdate.kt');
    // 精确闹钟需额外权限且 Android 12+ 才有意义；离线无
    // WorkManager AAR，框架 JobScheduler Android 9 可用。
    expect(bg, contains('JobScheduler'));
    expect(bg, isNot(contains('setExactAndAllowWhileIdle')));
    expect(bg, isNot(contains('canScheduleExactAlarms')));
    final manifest = read('android/app/src/main/AndroidManifest.xml');
    expect(manifest, isNot(contains('SCHEDULE_EXACT_ALARM')));
    // 健康标记与快照。
    expect(bg, contains('fun health('));
    expect(bg, contains('markStartBlocked'));
    expect(bg, contains('markTimedOut'));
    expect(bg, contains('clearStartBlocked'));
    // onTimeout 立即收尾。
    expect(bg, contains('override fun onTimeout'));
    expect(bg, contains('stopForeground(STOP_FOREGROUND_REMOVE)'));
    // autoCheckUpdates 关时后台不跑（isEnabled 联动门控）。
    expect(bg, contains('optBoolean("autoCheckUpdates", true)'));
    expect(bg, contains('optBoolean("backgroundAutoUpdate", false)'));
    // Dart 侧健康快照入口与设置页提示。
    expect(read('lib/engine/platform.dart'), contains('backgroundHealth()'));
    expect(read('lib/ui/settings_about.dart'), contains('后台任务状态'));
  });

  test('残留计划外分片删不掉禁用尾块切分不拼错包', () {
    final dl = read('lib/engine/downloader.dart');
    expect(dl, contains('tailSplitDisabled'));
    expect(dl, contains('residualCleared'));
    // 切分前先确认同号残留已删，删不掉放弃切分。
    final splitAt = dl.indexOf('residualCleared');
    final addAt = dl.indexOf('segments.add((start: split');
    expect(splitAt, greaterThan(0));
    expect(addAt, greaterThan(splitAt));
  });

  test('取消下载保持 running 与引导页第 5 分类不回退', () {
    final state = read('lib/engine/state.dart');
    final cancelAt = state.indexOf('bool cancelDownload()');
    expect(cancelAt, greaterThan(0));
    expect(
      state.substring(cancelAt, cancelAt + 1400),
      contains('running: true'),
    );
    final onboarding = read('lib/ui/onboarding.dart');
    expect(onboarding, contains('开发者旗下产品'));
    expect(onboarding, contains('defaultCategory.clamp(0, 4)'));
  });

  test('安卓9兼容：minSdk 28 不抬高', () {
    final gradle = read('android/app/build.gradle.kts');
    expect(gradle, contains('minSdk = 28'));
    // JavaCompile 进程内执行与注释一致，不起 worker daemon。
    expect(gradle, contains('options.isFork = false'));
  });
}
