// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 下载优先带宽口径（2026-12-30 用户定版）：下载吃满
/// 网速、多快跑多快，界面让路不拖慢总速。旧口径界面
/// 活跃时下载聚合限速 60% 已废除——下载永不限速；
/// 界面后台加载（头像竞速多路、预加载等）在下载期间
/// 主动降并发/单路，前台用户请求照常发但不给下载限速。
/// 纯逻辑可测，零新依赖，安卓 9 无新 API。
library;

import 'dart:async';

class NetworkQoS {
  NetworkQoS._();

  static int _uiActive = 0;
  static int _downloadActive = 0;

  static bool get uiActive => _uiActive > 0;

  /// 是否有下载在跑：界面后台加载据此让路。
  static bool get downloadActive => _downloadActive > 0;

  /// 界面后台加载是否应让路（下载期间降并发/单路）。
  static bool get uiShouldYield => downloadActive;

  static void uiBegin() => _uiActive++;
  static void uiEnd() {
    if (_uiActive > 0) _uiActive--;
  }

  static void downloadBegin() => _downloadActive++;
  static void downloadEnd() {
    if (_downloadActive > 0) _downloadActive--;
  }

  /// 下载聚合上限：恒 0 = 不限速（界面活跃也不限）。
  static int downloadCapBps({required bool uiBusy, double observedBps = 0}) =>
      0;

  /// 下载每收到一块调用：永不等待，吃满网速。
  /// 保留入口兼容旧调用点，新代码不再调用。
  static Future<void> paceDownload(int bytes) => Future.value();

  static void resetForTest() {
    _uiActive = 0;
    _downloadActive = 0;
  }
}
