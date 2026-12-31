// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 安装包自动清理判定（纯逻辑可单测）。
///
/// 口径（用户定版）：「安装完成后删除安装包」默认开启、
/// 数据管理里可关闭；更新与下载安装都适用，分享提取的
/// 临时包同选项控制。删包只认「确认装好」：静默安装返回
/// 成功、或待确认安装经已装列表核实真装上（含自更新新版
/// 首次启动确认）。失败/取消/校验未过/只下载不安装一律
/// 保留可重试；老版本存量包不追溯删除，只在之后真装好
/// 时按选项删，或用户手动清理。
library;

/// 分享临时包宽限期：系统分享面板没有可靠的「对方已读完
/// 文件」回调，选完目标就删会让慢速读取/上传的接收方
/// 失败。故分享后不立即删：回前台/下次启动时只清超过
/// 宽限期的临时文件，分享取消同样到期清。保存到下载
/// 目录的是用户文件，永不走临时清理。
const shareTempGraceMs = 60 * 60 * 1000;

/// 是否删除已确认装好的下载包。
/// [confirmedInstalled] 必须来自真实确认（静默成功返回 /
/// 待确认核实装上），拉起安装器本身不算确认。
/// [inDownloadDir] 只删本软件下载目录里的包，用户别处的
/// 本地文件不碰（同名也不误删）。
bool shouldDeleteInstalledPackage({
  required bool enabled,
  required bool confirmedInstalled,
  required bool inDownloadDir,
}) => enabled && confirmedInstalled && inDownloadDir;

/// 分享临时文件是否到期可清。选项关时不清（用户选择保留）；
/// 未到期不清，防接收方还没读完。
bool shareTempCleanupDue({
  required bool enabled,
  required int fileModifiedMs,
  required int nowMs,
  int graceMs = shareTempGraceMs,
}) => enabled && fileModifiedMs > 0 && nowMs - fileModifiedMs >= graceMs;

/// 路径是否位于下载目录内（防同名误删别处文件）。
bool isPathInDir(String path, String dir) {
  String norm(String p) {
    var s = p.replaceAll('\\', '/');
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  final d = norm(dir);
  final p = norm(path);
  return d.isNotEmpty &&
      p.startsWith('$d/') &&
      !p.substring(d.length + 1).contains('/');
}
