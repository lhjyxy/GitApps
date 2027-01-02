// Reviewed minimal model (see REUSE-AUDIT.md): Windows installed
// identity only; Android signing/manifest fields dropped.
class InstalledApp {
  const InstalledApp({
    required this.label,
    required this.packageName,
    this.versionName = '',
    this.installerKind = 'unknown',
    this.manifestHint = '',
    this.lastUpdateTime = 0,
  });
  final String label;
  final String packageName; // registry/shortcut/portable identity
  final String versionName;
  final String installerKind; // windows-registry/-shortcut/-portable
  final String manifestHint; // publisher/target/repo hint
  final int lastUpdateTime;
}
