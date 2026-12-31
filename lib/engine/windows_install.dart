// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// Windows 安装链核心逻辑（纯函数，单元测试覆盖）：
/// 资产分类（exe/msi/msix/zip/7z/portable）、架构判定、
/// 分组排序、静默参数表（未知不猜）、安装分流计划、
/// Authenticode 状态文案、卸载/更新判定。
/// 原生执行在 windows/runner/platform_bridge.cpp。
library;

import 'l10n.dart';
import 'models.dart';

enum WindowsPackageKind {
  exeInstaller,
  portableExe,
  msi,
  msix,
  zipArchive,
  sevenZipArchive,
  otherArchive,
  unknown,
}

enum WindowsArch { x64, arm64, x86, universal, unmarked, other }

bool _token(String lower, String t) =>
    RegExp('(?<![a-z0-9])${RegExp.escape(t)}(?![a-z0-9])').hasMatch(lower);

bool _anyToken(String lower, List<String> ts) =>
    ts.any((t) => _token(lower, t));

const _portableWords = ['portable', 'standalone', 'noinstall', 'no-install'];

WindowsPackageKind classifyWindowsPackage(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.msi')) return WindowsPackageKind.msi;
  if (lower.endsWith('.msix') ||
      lower.endsWith('.msixbundle') ||
      lower.endsWith('.appx') ||
      lower.endsWith('.appxbundle')) {
    return WindowsPackageKind.msix;
  }
  if (lower.endsWith('.zip')) return WindowsPackageKind.zipArchive;
  if (lower.endsWith('.7z')) return WindowsPackageKind.sevenZipArchive;
  if (lower.endsWith('.tar.gz') ||
      lower.endsWith('.tgz') ||
      lower.endsWith('.tar.xz') ||
      lower.endsWith('.rar')) {
    return WindowsPackageKind.otherArchive;
  }
  if (lower.endsWith('.exe')) {
    if (_anyToken(lower, _portableWords)) {
      return WindowsPackageKind.portableExe;
    }
    return WindowsPackageKind.exeInstaller;
  }
  return WindowsPackageKind.unknown;
}

bool isWindowsInstallable(String name) =>
    classifyWindowsPackage(name) != WindowsPackageKind.unknown;

WindowsArch classifyWindowsArch(String name) {
  final lower = name.toLowerCase();
  final arm64 = _anyToken(lower, const ['arm64', 'aarch64']);
  final x64 = _anyToken(lower, const ['x86_64', 'x86-64', 'amd64', 'x64']);
  if (arm64 && x64) return WindowsArch.universal;
  if (_anyToken(lower, const ['universal', 'all-arch', 'fat'])) {
    return WindowsArch.universal;
  }
  if (arm64) return WindowsArch.arm64;
  if (x64) return WindowsArch.x64;
  if (_anyToken(lower, const ['ppc64le', 'riscv64', 's390x', 'loongarch'])) {
    return WindowsArch.other;
  }
  if (_anyToken(lower, const ['win64', 'windows64', '64bit', '64-bit'])) {
    return WindowsArch.x64;
  }
  if (_anyToken(lower, const ['x86', 'i386', 'i686', 'win32', '32bit'])) {
    return WindowsArch.x86;
  }
  return WindowsArch.unmarked;
}

/// 本机架构档位：x64 本机 x64>通用>无标记>x86(可跑)>arm64>其他；
/// arm64 本机 arm64>通用>x64(模拟)>无标记>x86>其他。
int windowsArchRank(String name, {String hostArch = 'x64'}) {
  final arch = classifyWindowsArch(name);
  if (hostArch == 'arm64') {
    return switch (arch) {
      WindowsArch.arm64 => 0,
      WindowsArch.universal => 1,
      WindowsArch.x64 => 2,
      WindowsArch.unmarked => 3,
      WindowsArch.x86 => 4,
      WindowsArch.other => 5,
    };
  }
  return switch (arch) {
    WindowsArch.x64 => 0,
    WindowsArch.universal => 1,
    WindowsArch.unmarked => 2,
    WindowsArch.x86 => 3,
    WindowsArch.arm64 => 4,
    WindowsArch.other => 5,
  };
}

/// 类型档位：安装器 exe/msi 优先（真安装+卸载入口），
/// msix 次之，zip/7z 便携解压，portable exe 最后（无卸载入口）。
int windowsKindRank(String name) => switch (classifyWindowsPackage(name)) {
  WindowsPackageKind.exeInstaller => 0,
  WindowsPackageKind.msi => 0,
  WindowsPackageKind.msix => 1,
  WindowsPackageKind.zipArchive => 2,
  WindowsPackageKind.sevenZipArchive => 2,
  WindowsPackageKind.otherArchive => 3,
  WindowsPackageKind.portableExe => 4,
  WindowsPackageKind.unknown => 5,
};

bool _prerelease(String name) => _anyToken(name.toLowerCase(), const [
  'debug',
  'beta',
  'alpha',
  'nightly',
  'snapshot',
  'preview',
  'canary',
  'dev',
]);

/// Windows 资产分组排序：架构→类型→正式包→体积→名字。
/// 只保留可安装类型；源码/校验文件由上层过滤。
List<ReleaseAsset> sortWindowsAssets(
  List<ReleaseAsset> assets, {
  String hostArch = 'x64',
}) {
  final list = assets.where((a) => isWindowsInstallable(a.name)).toList();
  list.sort((a, b) {
    var by = windowsArchRank(
      a.name,
      hostArch: hostArch,
    ).compareTo(windowsArchRank(b.name, hostArch: hostArch));
    if (by != 0) return by;
    by = windowsKindRank(a.name).compareTo(windowsKindRank(b.name));
    if (by != 0) return by;
    by = (_prerelease(a.name) ? 1 : 0).compareTo(_prerelease(b.name) ? 1 : 0);
    if (by != 0) return by;
    by = (a.size <= 0 ? 1 << 61 : a.size).compareTo(
      b.size <= 0 ? 1 << 61 : b.size,
    );
    if (by != 0) return by;
    return a.name.compareTo(b.name);
  });
  return list;
}

/// 分组标题（详情页资产列表分组展示）。
String windowsKindGroupLabel(WindowsPackageKind kind) => switch (kind) {
  WindowsPackageKind.exeInstaller => tr('安装程序（EXE）', 'Installer (EXE)'),
  WindowsPackageKind.msi => tr('安装程序（MSI）', 'Installer (MSI)'),
  WindowsPackageKind.msix => tr('应用包（MSIX）', 'App package (MSIX)'),
  WindowsPackageKind.zipArchive ||
  WindowsPackageKind.sevenZipArchive ||
  WindowsPackageKind.otherArchive => tr('压缩包（解压使用）', 'Archive (extract)'),
  WindowsPackageKind.portableExe => tr('便携版（免安装）', 'Portable'),
  WindowsPackageKind.unknown => tr('其他', 'Other'),
};

/// 静默参数表：只认能从文件名/类型确证的安装器家族，
/// 未知返回 null（绝不猜参数，改走交互安装）。
/// msi: msiexec /i /qn；nsis: /S；inno: /VERYSILENT；
/// squirrel: --silent；msix: 系统应用安装程序无静默参数。
String? silentArgsFor(String name) {
  final lower = name.toLowerCase();
  final kind = classifyWindowsPackage(name);
  if (kind == WindowsPackageKind.msi) return '/qn /norestart';
  if (kind == WindowsPackageKind.msix) return null;
  if (kind != WindowsPackageKind.exeInstaller) return null;
  if (_anyToken(lower, const ['nsis'])) return '/S';
  if (_anyToken(lower, const ['inno', 'innosetup'])) {
    return '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART';
  }
  if (_anyToken(lower, const ['squirrel'])) return '--silent';
  return null;
}

enum WindowsInstallAction {
  runInstallerElevated, // exe/msi：UAC 提权拉起系统安装器
  openMsix, // msix：系统应用安装程序
  extractArchive, // zip/7z：解压到下载目录同名文件夹并打开
  runPortable, // portable exe：直接运行，不写卸载入口
  openWithSystem, // 未知：系统打开方式
}

class WindowsInstallPlan {
  const WindowsInstallPlan({
    required this.kind,
    required this.action,
    required this.silentArgs,
    required this.needsElevation,
    required this.description,
  });
  final WindowsPackageKind kind;
  final WindowsInstallAction action;
  final String? silentArgs;
  final bool needsElevation;
  final String description;
}

WindowsInstallPlan planWindowsInstall(String name, {bool silent = false}) {
  final kind = classifyWindowsPackage(name);
  final args = silent ? silentArgsFor(name) : null;
  return switch (kind) {
    WindowsPackageKind.exeInstaller ||
    WindowsPackageKind.msi => WindowsInstallPlan(
      kind: kind,
      action: WindowsInstallAction.runInstallerElevated,
      silentArgs: args,
      needsElevation: true,
      description: args != null
          ? tr(
              '以管理员权限静默安装（参数已确证），系统可能弹 UAC 确认',
              'Silent install as administrator (verified parameters); Windows may show a UAC prompt',
            )
          : tr(
              '打开系统安装器，按向导安装；系统可能弹 UAC 确认',
              'Opens the system installer wizard; Windows may show a UAC prompt',
            ),
    ),
    WindowsPackageKind.msix => WindowsInstallPlan(
      kind: kind,
      action: WindowsInstallAction.openMsix,
      silentArgs: null,
      needsElevation: false,
      description: tr(
        '用系统应用安装程序打开，按提示安装',
        'Opens with the system App Installer',
      ),
    ),
    WindowsPackageKind.zipArchive ||
    WindowsPackageKind.sevenZipArchive ||
    WindowsPackageKind.otherArchive => WindowsInstallPlan(
      kind: kind,
      action: WindowsInstallAction.extractArchive,
      silentArgs: null,
      needsElevation: false,
      description: tr(
        '解压到下载文件夹的同名目录并打开，免安装直接运行',
        'Extracts to a folder in Downloads and opens it; no installation needed',
      ),
    ),
    WindowsPackageKind.portableExe => WindowsInstallPlan(
      kind: kind,
      action: WindowsInstallAction.runPortable,
      silentArgs: null,
      needsElevation: false,
      description: tr(
        '便携版直接运行，不写入系统卸载列表',
        'Portable build: runs directly, no uninstall entry is created',
      ),
    ),
    WindowsPackageKind.unknown => WindowsInstallPlan(
      kind: kind,
      action: WindowsInstallAction.openWithSystem,
      silentArgs: null,
      needsElevation: false,
      description: tr('用系统默认方式打开', 'Opens with the system default handler'),
    ),
  };
}

/// Authenticode 状态（原生 WinVerifyTrust 结果）文案：明示不冒充。
String authenticodeLabel(String status, String signer) => switch (status) {
  'signed' =>
    signer.isEmpty
        ? tr('已签名（发布者证书有效）', 'Signed (valid publisher certificate)')
        : tr('已签名：$signer', 'Signed: $signer'),
  'unsigned' => tr(
    '未签名：Windows 可能弹 SmartScreen 拦截，确认来源后点「仍要运行」',
    'Unsigned: SmartScreen may warn; choose "Run anyway" if you trust the source',
  ),
  'invalid' => tr(
    '签名无效或已被篡改，不建议安装',
    'Signature invalid or tampered; installation not recommended',
  ),
  _ => tr('签名状态未知', 'Signature status unknown'),
};

/// 版本比较：点分数字逐段比，缺段补 0；非数字段剥离。
int compareWindowsVersions(String a, String b) {
  List<int> parse(String v) => v
      .replaceFirst(RegExp(r'^[vV]'), '')
      .split(RegExp(r'[.\-+]'))
      .map((s) => int.tryParse(s.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
      .toList();
  final pa = parse(a);
  final pb = parse(b);
  final n = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < n; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// 更新判定：已装版本为空/未知不冒充有更新；tag 严格大于已装才报。
bool windowsHasUpdate({required String installed, required String latestTag}) {
  if (installed.trim().isEmpty || latestTag.trim().isEmpty) return false;
  return compareWindowsVersions(latestTag, installed) > 0;
}

/// 注册表已装应用与仓库关联的弱匹配：名称归一化后与仓库名相等
/// 或互为包含（长度>=4 防短名误关联）。只作候选，强关联靠
/// 安装记录（下载时写入的 repo 绑定）。
String normalizeAppName(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

bool windowsNameMatchesRepo(String displayName, String repoName) {
  final a = normalizeAppName(displayName);
  final b = normalizeAppName(repoName);
  if (a.isEmpty || b.length < 4) return false;
  return a == b || a.contains(b) || b.contains(a);
}
