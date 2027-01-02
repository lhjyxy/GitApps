// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// Windows 下载资产挑选纯逻辑（逐函数审阅见
/// REUSE-AUDIT-download.md）。
///
/// 口径（任务定版，覆盖旧 windows_install.dart 的
/// exe=msi 同级、zip 不验平台标记、异架构仍可被选中的
/// 旧排序）：只认 Windows 包，优先级
/// Setup exe > msi/msix > 普通 exe（便携 exe 次之）>
/// windows zip；绝不认 apk 及其它平台包。架构按本机
/// 自动匹配（x64 / arm64），与本机不兼容的架构包只在
/// 列表里垫底展示，绝不被 [pickBestWindowsAsset] 选中。
library;

/// 本机架构（只分 x64 / arm64 两档；x86 本机不在支持面）。
enum WindowsHostArch { x64, arm64 }

/// 把 PROCESSOR_ARCHITECTURE 等环境值归一为本机架构：
/// AMD64/x64 → x64，ARM64/aarch64 → arm64；无法识别时
/// 用 [fallback]（默认 x64，桌面存量机型绝大多数）。
WindowsHostArch windowsHostArchFromValue(
  String? raw, {
  WindowsHostArch fallback = WindowsHostArch.x64,
}) {
  final v = (raw ?? '').trim().toLowerCase();
  if (v == 'arm64' || v == 'aarch64') return WindowsHostArch.arm64;
  if (v == 'amd64' || v == 'x64' || v == 'x86_64' || v == 'em64t') {
    return WindowsHostArch.x64;
  }
  return fallback;
}

/// 下载资产最小模型：只留挑选/下载需要的字段。旧
/// models.dart:ReleaseAsset 的 contentType/updatedAt/
/// downloadCount 与挑选无关，未迁（见审计）。
class WindowsAsset {
  const WindowsAsset({
    required this.name,
    required this.url,
    this.size = 0,
    this.digest = '',
  });

  final String name;
  final String url;
  final int size;

  /// GitHub asset digest（如 sha256:…），下载后强校验用。
  final String digest;
}

/// Windows 包类型（挑选优先级即枚举顺序分组）。
enum WindowsPackageKind {
  setupExe,
  msi,
  msix,
  exe,
  portableExe,
  windowsZip,
  rejected,
}

/// 资产架构标记。
enum WindowsArch { x64, arm64, x86, universal, unmarked, other }

/// 拒绝原因（界面可据此明示为什么没这个包，不静默吞）。
enum WindowsAssetRejection {
  none,
  androidPackage,
  nonWindowsPlatform,
  archiveWithoutWindowsMarker,
  unsupportedArchive,
  checksumOrSource,
  unknownType,
}

bool _token(String lower, String t) =>
    RegExp('(?<![a-z0-9])${RegExp.escape(t)}(?![a-z0-9])').hasMatch(lower);

bool _anyToken(String lower, List<String> ts) =>
    ts.any((t) => _token(lower, t));

const _portableWords = ['portable', 'standalone', 'noinstall', 'no-install'];

/// 明确的非 Windows 平台标记：带这些词的资产哪怕是
/// zip/exe 也不认（app-linux-x64.zip、app-macos.zip）。
const _nonWindowsWords = [
  'linux',
  'macos',
  'mac-os',
  'darwin',
  'osx',
  'android',
  'ios',
  'ubuntu',
  'debian',
  'fedora',
  'freebsd',
  'openbsd',
];

/// zip 的 Windows 证据标记：exe/msi/msix 本身即 Windows
/// 包，zip 不是——无 windows/win/msvc/mingw/架构标记的
/// 裸 zip 无法确证是 Windows 包，不认（旧实现一律认，
/// 会把源码包/其它平台包当便携版下载）。
bool _zipHasWindowsMarker(String lower) => _anyToken(lower, const [
  'windows',
  'win64',
  'win32',
  'win',
  'msvc',
  'mingw',
  'x64',
  'x86_64',
  'x86-64',
  'amd64',
  'arm64',
  'aarch64',
]);

/// Setup 安装器识别：文件名含 setup/installer 词根
/// （含 FooSetup.exe 这类驼峰粘连，故不用词界 token；
/// setuptools 之类以 setup 开头跟字母的词根不算）。
bool _isSetupName(String lower) =>
    RegExp(r'(?<![a-z])setup(?![a-z])').hasMatch(lower) ||
    lower.contains('setup.') ||
    _token(lower, 'installer') ||
    _token(lower, 'install');

/// 资产分类 + 拒绝原因。只认 Setup/msi/msix/exe/
/// windows zip；apk/aab、其它平台包、7z/rar/tar 等
/// 压缩包、校验/源码文件一律 rejected。
({WindowsPackageKind kind, WindowsAssetRejection rejection})
classifyWindowsAsset(String name) {
  final lower = name.toLowerCase().trim();
  ({WindowsPackageKind kind, WindowsAssetRejection rejection}) reject(
    WindowsAssetRejection r,
  ) => (kind: WindowsPackageKind.rejected, rejection: r);
  ({WindowsPackageKind kind, WindowsAssetRejection rejection}) ok(
    WindowsPackageKind k,
  ) => (kind: k, rejection: WindowsAssetRejection.none);

  if (lower.endsWith('.apk') ||
      lower.endsWith('.aab') ||
      lower.endsWith('.apks') ||
      lower.endsWith('.xapk')) {
    return reject(WindowsAssetRejection.androidPackage);
  }
  if (lower.endsWith('.dmg') ||
      lower.endsWith('.pkg') ||
      lower.endsWith('.deb') ||
      lower.endsWith('.rpm') ||
      lower.endsWith('.appimage') ||
      lower.endsWith('.ipa') ||
      lower.endsWith('.flatpak') ||
      lower.endsWith('.snap')) {
    return reject(WindowsAssetRejection.nonWindowsPlatform);
  }
  if (_anyToken(lower, _nonWindowsWords)) {
    return reject(WindowsAssetRejection.nonWindowsPlatform);
  }
  if (lower.endsWith('.sha256') ||
      lower.endsWith('.sha512') ||
      lower.endsWith('.md5') ||
      lower.endsWith('.sig') ||
      lower.endsWith('.asc') ||
      lower.endsWith('.txt') ||
      lower.endsWith('.json') ||
      lower.endsWith('.xml') ||
      lower.endsWith('.yml') ||
      lower.endsWith('.yaml') ||
      lower.endsWith('.md') ||
      lower.endsWith('.pdb') ||
      _anyToken(lower, const ['source', 'sources', 'src', 'symbols'])) {
    return reject(WindowsAssetRejection.checksumOrSource);
  }
  if (lower.endsWith('.msi')) return ok(WindowsPackageKind.msi);
  if (lower.endsWith('.msix') ||
      lower.endsWith('.msixbundle') ||
      lower.endsWith('.appx') ||
      lower.endsWith('.appxbundle')) {
    return ok(WindowsPackageKind.msix);
  }
  if (lower.endsWith('.exe')) {
    if (_anyToken(lower, _portableWords)) {
      return ok(WindowsPackageKind.portableExe);
    }
    if (_isSetupName(lower)) return ok(WindowsPackageKind.setupExe);
    return ok(WindowsPackageKind.exe);
  }
  if (lower.endsWith('.zip')) {
    return _zipHasWindowsMarker(lower)
        ? ok(WindowsPackageKind.windowsZip)
        : reject(WindowsAssetRejection.archiveWithoutWindowsMarker);
  }
  if (lower.endsWith('.7z') ||
      lower.endsWith('.rar') ||
      lower.endsWith('.tar.gz') ||
      lower.endsWith('.tgz') ||
      lower.endsWith('.tar.xz') ||
      lower.endsWith('.tar.bz2') ||
      lower.endsWith('.tar')) {
    return reject(WindowsAssetRejection.unsupportedArchive);
  }
  return reject(WindowsAssetRejection.unknownType);
}

WindowsPackageKind classifyWindowsPackage(String name) =>
    classifyWindowsAsset(name).kind;

bool isWindowsDownloadable(String name) =>
    classifyWindowsPackage(name) != WindowsPackageKind.rejected;

/// 架构标记判定（旧 windows_install.dart:classifyWindowsArch
/// 保留并补 win-arm64 / arm64ec 归 arm64）。
WindowsArch classifyWindowsArch(String name) {
  final lower = name.toLowerCase();
  final arm64 = _anyToken(lower, const ['arm64', 'aarch64', 'arm64ec']);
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

/// 与本机是否兼容：x64 本机跑不了 arm64/其它架构包；
/// arm64 本机可模拟 x64/x86（Windows on ARM 官方能力），
/// 只排除其它架构。通用/无标记视为可跑。
bool isArchCompatible(WindowsArch arch, WindowsHostArch host) => switch (host) {
  WindowsHostArch.x64 => arch != WindowsArch.arm64 && arch != WindowsArch.other,
  WindowsHostArch.arm64 => arch != WindowsArch.other,
};

/// 本机架构档位（越小越优先）：本机原生 > 通用 >
/// 可模拟/无标记 > 不兼容垫底。
int windowsArchRank(String name, {required WindowsHostArch hostArch}) {
  final arch = classifyWindowsArch(name);
  if (hostArch == WindowsHostArch.arm64) {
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

/// 类型档位：Setup > msi > msix > exe > 便携 exe >
/// windows zip（msi/msix 同档，msi 先）。
int windowsKindRank(String name) => switch (classifyWindowsPackage(name)) {
  WindowsPackageKind.setupExe => 0,
  WindowsPackageKind.msi => 1,
  WindowsPackageKind.msix => 2,
  WindowsPackageKind.exe => 3,
  WindowsPackageKind.portableExe => 4,
  WindowsPackageKind.windowsZip => 5,
  WindowsPackageKind.rejected => 6,
};

bool _isPrereleaseName(String name) => _anyToken(name.toLowerCase(), const [
  'debug',
  'beta',
  'alpha',
  'nightly',
  'snapshot',
  'preview',
  'canary',
  'dev',
]);

/// Windows 资产排序：兼容 → 类型 → 架构 → 正式包 →
/// 体积（未知垫底）→ 名字。rejected 资产不进列表；
/// 不兼容架构保留垫底供界面明示，不冒充可装。
List<WindowsAsset> sortWindowsAssets(
  List<WindowsAsset> assets, {
  WindowsHostArch hostArch = WindowsHostArch.x64,
}) {
  final list = assets.where((a) => isWindowsDownloadable(a.name)).toList();
  int compat(WindowsAsset a) =>
      isArchCompatible(classifyWindowsArch(a.name), hostArch) ? 0 : 1;
  list.sort((a, b) {
    var by = compat(a).compareTo(compat(b));
    if (by != 0) return by;
    by = windowsKindRank(a.name).compareTo(windowsKindRank(b.name));
    if (by != 0) return by;
    by = windowsArchRank(
      a.name,
      hostArch: hostArch,
    ).compareTo(windowsArchRank(b.name, hostArch: hostArch));
    if (by != 0) return by;
    by = (_isPrereleaseName(a.name) ? 1 : 0).compareTo(
      _isPrereleaseName(b.name) ? 1 : 0,
    );
    if (by != 0) return by;
    by = (a.size <= 0 ? 1 << 61 : a.size).compareTo(
      b.size <= 0 ? 1 << 61 : b.size,
    );
    if (by != 0) return by;
    return a.name.compareTo(b.name);
  });
  return list;
}

/// 自动挑选最优资产：排序后第一个与本机兼容者；
/// 只有不兼容包（如 x64 本机只有 arm64 包）或无
/// Windows 包时返回 null，绝不拿 apk/异架构包凑数。
WindowsAsset? pickBestWindowsAsset(
  List<WindowsAsset> assets, {
  WindowsHostArch hostArch = WindowsHostArch.x64,
}) {
  for (final asset in sortWindowsAssets(assets, hostArch: hostArch)) {
    if (isArchCompatible(classifyWindowsArch(asset.name), hostArch)) {
      return asset;
    }
  }
  return null;
}

/// 静默参数表（旧 silentArgsFor 保留）：只认能从文件名/
/// 类型确证的安装器家族，未知返回 null（绝不猜参数，
/// 改走交互安装）。msix/zip/便携无静默参数。
String? silentArgsFor(String name) {
  final lower = name.toLowerCase();
  final kind = classifyWindowsPackage(name);
  if (kind == WindowsPackageKind.msi) return '/qn /norestart';
  if (kind != WindowsPackageKind.setupExe && kind != WindowsPackageKind.exe) {
    return null;
  }
  if (_anyToken(lower, const ['nsis'])) return '/S';
  if (_anyToken(lower, const ['inno', 'innosetup'])) {
    return '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART';
  }
  if (_anyToken(lower, const ['squirrel'])) return '--silent';
  return null;
}

enum WindowsInstallAction {
  runInstallerElevated,
  openMsix,
  extractArchive,
  runPortable,
  openWithSystem,
}

/// 安装分流计划（旧 planWindowsInstall 去 l10n 文案：
/// 纯逻辑只给动作/参数/是否提权，文案归 UI 层）。
class WindowsInstallPlan {
  const WindowsInstallPlan({
    required this.kind,
    required this.action,
    required this.silentArgs,
    required this.needsElevation,
  });
  final WindowsPackageKind kind;
  final WindowsInstallAction action;
  final String? silentArgs;
  final bool needsElevation;
}

WindowsInstallPlan planWindowsInstall(String name, {bool silent = false}) {
  final kind = classifyWindowsPackage(name);
  final args = silent ? silentArgsFor(name) : null;
  return switch (kind) {
    WindowsPackageKind.setupExe ||
    WindowsPackageKind.exe ||
    WindowsPackageKind.msi => WindowsInstallPlan(
      kind: kind,
      action: WindowsInstallAction.runInstallerElevated,
      silentArgs: args,
      needsElevation: true,
    ),
    WindowsPackageKind.msix => WindowsInstallPlan(
      kind: kind,
      action: WindowsInstallAction.openMsix,
      silentArgs: null,
      needsElevation: false,
    ),
    WindowsPackageKind.windowsZip => WindowsInstallPlan(
      kind: kind,
      action: WindowsInstallAction.extractArchive,
      silentArgs: null,
      needsElevation: false,
    ),
    WindowsPackageKind.portableExe => WindowsInstallPlan(
      kind: kind,
      action: WindowsInstallAction.runPortable,
      silentArgs: null,
      needsElevation: false,
    ),
    WindowsPackageKind.rejected => WindowsInstallPlan(
      kind: kind,
      action: WindowsInstallAction.openWithSystem,
      silentArgs: null,
      needsElevation: false,
    ),
  };
}

/// Authenticode 状态归一（旧 authenticodeLabel 去文案）：
/// 原生 WinVerifyTrust 结果字符串 → 枚举，未知不冒充已签。
enum AuthenticodeStatus { signed, unsigned, invalid, unknown }

AuthenticodeStatus authenticodeStatusOf(String status) => switch (status) {
  'signed' => AuthenticodeStatus.signed,
  'unsigned' => AuthenticodeStatus.unsigned,
  'invalid' => AuthenticodeStatus.invalid,
  _ => AuthenticodeStatus.unknown,
};
