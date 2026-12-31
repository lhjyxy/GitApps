#include "platform_bridge.h"

#include <windows.h>

#include <commdlg.h>
#include <dpapi.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shlwapi.h>

#include <algorithm>
#include <cstdint>
#include <fstream>
#include <string>
#include <vector>

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

std::wstring Utf8ToWide(const std::string& s) {
  if (s.empty()) return std::wstring();
  int n = ::MultiByteToWideChar(CP_UTF8, 0, s.data(),
                                static_cast<int>(s.size()), nullptr, 0);
  std::wstring w(static_cast<size_t>(n), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()),
                        w.data(), n);
  return w;
}

std::string WideToUtf8(const std::wstring& w) {
  if (w.empty()) return std::string();
  int n = ::WideCharToMultiByte(CP_UTF8, 0, w.data(),
                                static_cast<int>(w.size()), nullptr, 0,
                                nullptr, nullptr);
  std::string s(static_cast<size_t>(n), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()),
                        s.data(), n, nullptr, nullptr);
  return s;
}

std::wstring KnownFolder(REFKNOWNFOLDERID id) {
  PWSTR path = nullptr;
  std::wstring out;
  if (SUCCEEDED(::SHGetKnownFolderPath(id, KF_FLAG_CREATE, nullptr, &path)) &&
      path) {
    out = path;
  }
  if (path) ::CoTaskMemFree(path);
  return out;
}

bool EnsureDir(const std::wstring& dir) {
  return ::SHCreateDirectoryExW(nullptr, dir.c_str(), nullptr) == ERROR_SUCCESS ||
         ::GetLastError() == ERROR_ALREADY_EXISTS;
}

std::wstring SupportDir() {
  std::wstring base = KnownFolder(FOLDERID_RoamingAppData);
  if (base.empty()) return L"";
  std::wstring dir = base + L"\\GitApps";
  EnsureDir(dir);
  return dir;
}

std::wstring DownloadDir() {
  std::wstring base = KnownFolder(FOLDERID_Downloads);
  if (base.empty()) return L"";
  std::wstring dir = base + L"\\GitApps";
  EnsureDir(dir);
  return dir;
}

std::string ArgString(const EncodableValue* args, const char* key) {
  if (!args) return "";
  const auto* map = std::get_if<EncodableMap>(args);
  if (!map) return "";
  auto it = map->find(EncodableValue(std::string(key)));
  if (it == map->end()) return "";
  const auto* s = std::get_if<std::string>(&it->second);
  return s ? *s : "";
}

bool ArgBool(const EncodableValue* args, const char* key) {
  if (!args) return false;
  const auto* map = std::get_if<EncodableMap>(args);
  if (!map) return false;
  auto it = map->find(EncodableValue(std::string(key)));
  if (it == map->end()) return false;
  const auto* b = std::get_if<bool>(&it->second);
  return b && *b;
}

bool ShellOpen(const std::wstring& target) {
  if (target.empty()) return false;
  HINSTANCE r = ::ShellExecuteW(nullptr, L"open", target.c_str(), nullptr,
                                nullptr, SW_SHOWNORMAL);
  return reinterpret_cast<intptr_t>(r) > 32;
}

std::wstring BaseName(const std::wstring& path) {
  size_t pos = path.find_last_of(L"\\/");
  return pos == std::wstring::npos ? path : path.substr(pos + 1);
}

// Secure store: DPAPI (per-user) encrypted blob per key under
// supportDir/secure/. Equivalent role to Android Keystore storage.
std::wstring SecurePath(const std::string& key) {
  std::wstring dir = SupportDir() + L"\\secure";
  EnsureDir(dir);
  std::string safe = key;
  for (char& c : safe) {
    if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
          (c >= '0' && c <= '9') || c == '_' || c == '-')) {
      c = '_';
    }
  }
  return dir + L"\\" + Utf8ToWide(safe) + L".bin";
}

bool SecureStore(const std::string& key, const std::string& value) {
  DATA_BLOB in{static_cast<DWORD>(value.size()),
               reinterpret_cast<BYTE*>(const_cast<char*>(value.data()))};
  DATA_BLOB out{};
  if (!::CryptProtectData(&in, L"GitApps", nullptr, nullptr, nullptr, 0,
                          &out)) {
    return false;
  }
  std::ofstream f(SecurePath(key), std::ios::binary | std::ios::trunc);
  bool ok = f.good();
  if (ok) {
    f.write(reinterpret_cast<const char*>(out.pbData), out.cbData);
    ok = f.good();
  }
  ::LocalFree(out.pbData);
  return ok;
}

EncodableValue SecureRead(const std::string& key) {
  std::ifstream f(SecurePath(key), std::ios::binary);
  if (!f.good()) return EncodableValue();
  std::vector<char> data((std::istreambuf_iterator<char>(f)),
                         std::istreambuf_iterator<char>());
  if (data.empty()) return EncodableValue();
  DATA_BLOB in{static_cast<DWORD>(data.size()),
               reinterpret_cast<BYTE*>(data.data())};
  DATA_BLOB out{};
  if (!::CryptUnprotectData(&in, nullptr, nullptr, nullptr, nullptr, 0,
                            &out)) {
    return EncodableValue();
  }
  std::string value(reinterpret_cast<const char*>(out.pbData), out.cbData);
  ::LocalFree(out.pbData);
  return EncodableValue(value);
}

EncodableMap InstallResult(bool ok, const std::string& error) {
  return EncodableMap{{EncodableValue("ok"), EncodableValue(ok)},
                      {EncodableValue("error"), EncodableValue(error)}};
}

}  // namespace

PlatformBridge::PlatformBridge(flutter::BinaryMessenger* messenger) {
  channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "com.lhjyxy99.gitapps/platform",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        const std::string& m = call.method_name();
        const EncodableValue* args = call.arguments();

        if (m == "supportDir") {
          result->Success(EncodableValue(WideToUtf8(SupportDir())));
        } else if (m == "downloadDir") {
          result->Success(EncodableValue(WideToUtf8(DownloadDir())));
        } else if (m == "systemLocales") {
          wchar_t buf[LOCALE_NAME_MAX_LENGTH] = {};
          EncodableList list;
          if (::GetUserDefaultLocaleName(buf, LOCALE_NAME_MAX_LENGTH) > 0) {
            list.push_back(EncodableValue(WideToUtf8(buf)));
          }
          result->Success(EncodableValue(list));
        } else if (m == "openUrl" || m == "openUrlChooser") {
          result->Success(
              EncodableValue(ShellOpen(Utf8ToWide(ArgString(args, "url")))));
        } else if (m == "openFile" || m == "installApk" ||
                   m == "openApkWith" || m == "installWithPackage") {
          // Windows installer assets (EXE/MSI/MSIX/ZIP) open with the
          // system handler; the OS installer UI is the confirmation.
          result->Success(
              EncodableValue(ShellOpen(Utf8ToWide(ArgString(args, "path")))));
        } else if (m == "openDownloadDir") {
          result->Success(EncodableValue(ShellOpen(DownloadDir())));
        } else if (m == "openExtracted" || m == "shareExtracted") {
          result->Success(
              EncodableValue(ShellOpen(Utf8ToWide(ArgString(args, "uri")))));
        } else if (m == "shareText" || m == "shareFile") {
          // No system share sheet contract on desktop Win32; report
          // false so Dart falls back to copy-path/copy-link UI.
          result->Success(EncodableValue(false));
        } else if (m == "secureStore") {
          result->Success(EncodableValue(
              SecureStore(ArgString(args, "key"), ArgString(args, "value"))));
        } else if (m == "secureRead") {
          result->Success(SecureRead(ArgString(args, "key")));
        } else if (m == "secureDelete") {
          result->Success(EncodableValue(
              ::DeleteFileW(SecurePath(ArgString(args, "key")).c_str()) != 0));
        } else if (m == "pickDownloadFolder") {
          BROWSEINFOW bi{};
          bi.lpszTitle = L"GitApps";
          bi.ulFlags = BIF_RETURNONLYFSDIRS | BIF_NEWDIALOGSTYLE;
          PIDLIST_ABSOLUTE pidl = ::SHBrowseForFolderW(&bi);
          if (!pidl) {
            result->Success(EncodableValue());
            return;
          }
          wchar_t path[MAX_PATH] = {};
          bool ok = ::SHGetPathFromIDListW(pidl, path) != FALSE;
          ::CoTaskMemFree(pidl);
          if (!ok) {
            result->Success(EncodableValue());
            return;
          }
          std::wstring wpath(path);
          result->Success(EncodableValue(EncodableMap{
              {EncodableValue("uri"), EncodableValue(WideToUtf8(wpath))},
              {EncodableValue("label"), EncodableValue(WideToUtf8(wpath))}}));
        } else if (m == "exportDownloadedFile") {
          std::wstring src = Utf8ToWide(ArgString(args, "path"));
          std::string mode = ArgString(args, "mode");
          std::wstring dest_dir = mode == "custom"
                                      ? Utf8ToWide(ArgString(args, "treeUri"))
                                      : DownloadDir();
          std::wstring dest = dest_dir + L"\\" + BaseName(src);
          bool ok = !dest_dir.empty() &&
                    ::CopyFileW(src.c_str(), dest.c_str(), FALSE) != 0;
          result->Success(EncodableValue(EncodableMap{
              {EncodableValue("ok"), EncodableValue(ok)},
              {EncodableValue("location"),
               EncodableValue(ok ? WideToUtf8(dest) : std::string())},
              {EncodableValue("error"),
               EncodableValue(ok ? std::string() : std::string("copy_failed"))}}));
        } else if (m == "deleteExportedFile") {
          std::string mode = ArgString(args, "mode");
          std::wstring dir = mode == "custom"
                                 ? Utf8ToWide(ArgString(args, "treeUri"))
                                 : DownloadDir();
          std::wstring target =
              dir + L"\\" + BaseName(Utf8ToWide(ArgString(args, "name")));
          result->Success(
              EncodableValue(::DeleteFileW(target.c_str()) != 0));
        } else if (m == "exportBackup") {
          wchar_t path[MAX_PATH] = {};
          std::wstring name = Utf8ToWide(ArgString(args, "fileName"));
          wcsncpy_s(path, name.c_str(), _TRUNCATE);
          OPENFILENAMEW ofn{};
          ofn.lStructSize = sizeof(ofn);
          ofn.lpstrFile = path;
          ofn.nMaxFile = MAX_PATH;
          ofn.lpstrFilter = L"JSON\0*.json\0All\0*.*\0";
          ofn.Flags = OFN_OVERWRITEPROMPT | OFN_PATHMUSTEXIST;
          if (!::GetSaveFileNameW(&ofn)) {
            result->Success(EncodableValue(false));
            return;
          }
          std::ofstream f(path, std::ios::binary | std::ios::trunc);
          std::string content = ArgString(args, "content");
          f.write(content.data(), static_cast<std::streamsize>(content.size()));
          result->Success(EncodableValue(f.good()));
        } else if (m == "importBackup") {
          wchar_t path[MAX_PATH] = {};
          OPENFILENAMEW ofn{};
          ofn.lStructSize = sizeof(ofn);
          ofn.lpstrFile = path;
          ofn.nMaxFile = MAX_PATH;
          ofn.lpstrFilter = L"JSON\0*.json\0All\0*.*\0";
          ofn.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST;
          if (!::GetOpenFileNameW(&ofn)) {
            result->Success(EncodableValue());
            return;
          }
          std::ifstream f(path, std::ios::binary);
          if (!f.good()) {
            result->Success(EncodableValue());
            return;
          }
          std::string content((std::istreambuf_iterator<char>(f)),
                              std::istreambuf_iterator<char>());
          result->Success(EncodableValue(content));
        } else if (m == "vibratorInfo") {
          result->Success(EncodableValue(EncodableMap{
              {EncodableValue("hasVibrator"), EncodableValue(false)},
              {EncodableValue("hasAmplitudeControl"), EncodableValue(false)}}));
        } else if (m == "networkBucket") {
          result->Success(EncodableValue(std::string("other")));
        } else if (m == "webViewVersion") {
          // Built-in WebView2 browser is not wired yet; empty means
          // "unknown" in Dart, never a fabricated version.
          result->Success(EncodableValue(EncodableMap{
              {EncodableValue("packageName"), EncodableValue(std::string())},
              {EncodableValue("versionName"), EncodableValue(std::string())}}));
        } else if (m == "installedApps" || m == "installerApps" ||
                   m == "installedSigningFingerprints") {
          // Registry-based installed-app enumeration is the next batch;
          // empty list is truthful for the probe (library shows empty,
          // discovery/search/download do not depend on it).
          result->Success(EncodableValue(EncodableList{}));
        } else if (m == "installMethodStatus") {
          EncodableMap map;
          for (const char* k :
               {"root", "rootPermission", "shizukuInstalled",
                "shizukuRunning", "shizukuPermission", "dhizukuInstalled",
                "dhizukuActive", "dhizukuPermission"}) {
            map[EncodableValue(std::string(k))] = EncodableValue(false);
          }
          result->Success(EncodableValue(map));
        } else if (m == "rootInstall" || m == "shizukuInstall" ||
                   m == "dhizukuInstall" || m == "requestInstallPermission") {
          result->Success(EncodableValue(InstallResult(
              false, "not supported on Windows; use system installer")));
        } else if (m == "backgroundHealth") {
          result->Success(EncodableValue(EncodableMap{}));
        } else if (m == "isBatteryExempt") {
          result->Success(EncodableValue(true));
        } else if (m == "cleanupShareTemp" || m == "deleteShareTemp") {
          result->Success(m == "cleanupShareTemp"
                              ? EncodableValue(0)
                              : EncodableValue(false));
        } else if (m == "initialUrl" || m == "takePendingImportText" ||
                   m == "apkPackageInfo" || m == "appIcon" ||
                   m == "extractApk") {
          result->Success(EncodableValue());
        } else if (m == "vibrate" || m == "openApp" || m == "uninstallApp" ||
                   m == "openQqGroup" || m == "openBatterySettings" ||
                   m == "openDefaultLinkSettings" ||
                   m == "preloadGithubWeb" ||
                   m == "setBackgroundAutoUpdate") {
          (void)ArgBool(args, "enabled");
          result->Success(EncodableValue(false));
        } else if (m == "networkMeteredOrWeak") {
          result->Success(EncodableValue(false));
        } else if (m == "setGithubWebPreloadPaused") {
          result->Success(EncodableValue(true));
        } else {
          result->NotImplemented();
        }
      });
}

PlatformBridge::~PlatformBridge() = default;
