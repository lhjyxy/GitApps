import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/windows_install.dart';

ReleaseAsset asset(String name, [int size = 100]) =>
    ReleaseAsset(name: name, size: size, url: 'https://example.com/$name');

void main() {
  group('classifyWindowsPackage', () {
    test('types', () {
      expect(
        classifyWindowsPackage('App-Setup-x64.exe'),
        WindowsPackageKind.exeInstaller,
      );
      expect(
        classifyWindowsPackage('App-portable.exe'),
        WindowsPackageKind.portableExe,
      );
      expect(classifyWindowsPackage('App.msi'), WindowsPackageKind.msi);
      expect(classifyWindowsPackage('App.msix'), WindowsPackageKind.msix);
      expect(
        classifyWindowsPackage('App-win64.zip'),
        WindowsPackageKind.zipArchive,
      );
      expect(
        classifyWindowsPackage('App-win64.7z'),
        WindowsPackageKind.sevenZipArchive,
      );
      expect(classifyWindowsPackage('App.apk'), WindowsPackageKind.unknown);
    });
  });

  group('sortWindowsAssets', () {
    test('x64 installer first, arm last, apk dropped', () {
      final sorted = sortWindowsAssets([
        asset('App-arm64.exe'),
        asset('App-x64.zip'),
        asset('App.apk'),
        asset('App-x64-setup.exe'),
        asset('App-x86-setup.exe'),
        asset('App-portable-x64.exe'),
      ]).map((a) => a.name).toList();
      expect(sorted.first, 'App-x64-setup.exe');
      expect(sorted, isNot(contains('App.apk')));
      expect(sorted.last, 'App-arm64.exe');
      expect(
        sorted.indexOf('App-x64.zip'),
        lessThan(sorted.indexOf('App-x86-setup.exe')),
      );
    });
    test('arm64 host prefers arm64', () {
      final sorted = sortWindowsAssets([
        asset('App-x64-setup.exe'),
        asset('App-arm64-setup.exe'),
      ], hostArch: 'arm64');
      expect(sorted.first.name, 'App-arm64-setup.exe');
    });
  });

  group('silentArgsFor unknown not guessed', () {
    test('known families only', () {
      expect(silentArgsFor('App.msi'), '/qn /norestart');
      expect(silentArgsFor('App-nsis.exe'), '/S');
      expect(silentArgsFor('App-inno-setup.exe'), contains('/VERYSILENT'));
      expect(silentArgsFor('App-Setup.exe'), isNull);
      expect(silentArgsFor('App.msix'), isNull);
      expect(silentArgsFor('App-portable.exe'), isNull);
    });
  });

  group('planWindowsInstall', () {
    test('routing', () {
      expect(
        planWindowsInstall('a-setup.exe').action,
        WindowsInstallAction.runInstallerElevated,
      );
      expect(planWindowsInstall('a-setup.exe').needsElevation, isTrue);
      expect(
        planWindowsInstall('a.msix').action,
        WindowsInstallAction.openMsix,
      );
      expect(
        planWindowsInstall('a-win.zip').action,
        WindowsInstallAction.extractArchive,
      );
      expect(
        planWindowsInstall('a-portable.exe').action,
        WindowsInstallAction.runPortable,
      );
      expect(
        planWindowsInstall('a-setup.exe', silent: true).silentArgs,
        isNull,
      );
    });
  });

  group('versions and update', () {
    test('compare', () {
      expect(compareWindowsVersions('v1.2.0', '1.10.0'), lessThan(0));
      expect(compareWindowsVersions('1.0', '1.0.0'), 0);
      expect(windowsHasUpdate(installed: '1.0.0', latestTag: 'v1.1.0'), isTrue);
      expect(windowsHasUpdate(installed: '', latestTag: 'v1.1.0'), isFalse);
      expect(
        windowsHasUpdate(installed: '2.0.0', latestTag: 'v1.1.0'),
        isFalse,
      );
    });
  });

  group('name match', () {
    test('normalized', () {
      expect(windowsNameMatchesRepo('Clash Verge', 'clash-verge-rev'), isTrue);
      expect(windowsNameMatchesRepo('Foo', 'foo'), isFalse);
      expect(windowsNameMatchesRepo('Notepad++', 'rustdesk'), isFalse);
    });
  });

  test('authenticode labels explicit', () {
    expect(authenticodeLabel('unsigned', ''), isNotEmpty);
    expect(authenticodeLabel('signed', 'ACME'), contains('ACME'));
    expect(authenticodeLabel('invalid', ''), isNotEmpty);
  });
}
