#include "platform_bridge.h"

#include <windows.h>

#include <commdlg.h>
#include <dpapi.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <softpub.h>
#include <wincrypt.h>
#include <wintrust.h>
#include <cwctype>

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


// ---- Windows install chain: registry library, Authenticode,
// elevated installer launch, uninstall, archive extract,
// taskbar progress, protocol registration. ----

std::wstring RegString(HKEY key, const wchar_t* name) {
  wchar_t buf[2048] = {};
  DWORD size = sizeof(buf);
  DWORD type = 0;
  if (::RegQueryValueExW(key, name, nullptr, &type,
                         reinterpret_cast<BYTE*>(buf), &size) !=
          ERROR_SUCCESS ||
      (type != REG_SZ && type != REG_EXPAND_SZ)) {
    return L"";
  }
  std::wstring out(buf);
  if (type == REG_EXPAND_SZ) {
    wchar_t expanded[4096] = {};
    if (::ExpandEnvironmentStringsW(out.c_str(), expanded, 4096) > 0) {
      out = expanded;
    }
  }
  return out;
}

DWORD RegDword(HKEY key, const wchar_t* name) {
  DWORD value = 0;
  DWORD size = sizeof(value);
  DWORD type = 0;
  if (::RegQueryValueExW(key, name, nullptr, &type,
                         reinterpret_cast<BYTE*>(&value), &size) !=
          ERROR_SUCCESS ||
      type != REG_DWORD) {
    return 0;
  }
  return value;
}

// Enumerate the three Uninstall registry locations (64-bit HKLM,
// WOW6432Node HKLM, HKCU). packageName carries "hive|subkey" so
// uninstall/open can find the entry again; manifestHint carries
// publisher + uninstall string for Dart-side association.
EncodableList InstalledApps() {
  struct Hive {
    HKEY root;
    const wchar_t* path;
    const char* tag;
    REGSAM access;
  };
  const Hive hives[] = {
      {HKEY_LOCAL_MACHINE,
       L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall", "hklm64",
       KEY_READ | KEY_WOW64_64KEY},
      {HKEY_LOCAL_MACHINE,
       L"SOFTWARE\\WOW6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall",
       "hklm32", KEY_READ | KEY_WOW64_32KEY},
      {HKEY_CURRENT_USER,
       L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall", "hkcu",
       KEY_READ},
  };
  EncodableList out;
  for (const Hive& hive : hives) {
    HKEY root = nullptr;
    if (::RegOpenKeyExW(hive.root, hive.path, 0, hive.access, &root) !=
        ERROR_SUCCESS) {
      continue;
    }
    for (DWORD i = 0;; i++) {
      wchar_t sub[512] = {};
      DWORD sub_len = 512;
      if (::RegEnumKeyExW(root, i, sub, &sub_len, nullptr, nullptr, nullptr,
                          nullptr) != ERROR_SUCCESS) {
        break;
      }
      HKEY key = nullptr;
      if (::RegOpenKeyExW(root, sub, 0, hive.access, &key) != ERROR_SUCCESS) {
        continue;
      }
      std::wstring label = RegString(key, L"DisplayName");
      DWORD system_component = RegDword(key, L"SystemComponent");
      std::wstring uninstall = RegString(key, L"UninstallString");
      if (!label.empty() && system_component == 0 && !uninstall.empty()) {
        std::wstring version = RegString(key, L"DisplayVersion");
        std::wstring publisher = RegString(key, L"Publisher");
        std::wstring install_date = RegString(key, L"InstallDate");
        int64_t last_update = 0;
        if (install_date.size() == 8) {
          // YYYYMMDD -> epoch ms approximation via SYSTEMTIME.
          SYSTEMTIME st{};
          st.wYear = static_cast<WORD>(std::stoi(install_date.substr(0, 4)));
          st.wMonth = static_cast<WORD>(std::stoi(install_date.substr(4, 2)));
          st.wDay = static_cast<WORD>(std::stoi(install_date.substr(6, 2)));
          FILETIME ft{};
          if (::SystemTimeToFileTime(&st, &ft)) {
            ULARGE_INTEGER u;
            u.LowPart = ft.dwLowDateTime;
            u.HighPart = ft.dwHighDateTime;
            last_update = static_cast<int64_t>(u.QuadPart / 10000 - 11644473600000LL);
          }
        }
        std::string pkg = std::string(hive.tag) + "|" + WideToUtf8(sub);
        EncodableMap app;
        app[EncodableValue("label")] = EncodableValue(WideToUtf8(label));
        app[EncodableValue("packageName")] = EncodableValue(pkg);
        app[EncodableValue("versionName")] = EncodableValue(WideToUtf8(version));
        app[EncodableValue("versionCode")] = EncodableValue(0);
        app[EncodableValue("signingFingerprint")] = EncodableValue(std::string());
        app[EncodableValue("signingFingerprints")] = EncodableValue(EncodableList{});
        app[EncodableValue("installerKind")] = EncodableValue(std::string("windows-registry"));
        app[EncodableValue("manifestHint")] =
            EncodableValue(WideToUtf8(publisher + L"\n" + uninstall));
        app[EncodableValue("manifestHints")] = EncodableValue(EncodableList{});
        app[EncodableValue("lastUpdateTime")] = EncodableValue(last_update);
        app[EncodableValue("isSystemApp")] = EncodableValue(false);
        out.push_back(EncodableValue(app));
      }
      ::RegCloseKey(key);
    }
    ::RegCloseKey(root);
  }
  return out;
}

bool LaunchElevated(const std::wstring& file, const std::wstring& params) {
  SHELLEXECUTEINFOW sei{};
  sei.cbSize = sizeof(sei);
  sei.fMask = SEE_MASK_NOCLOSEPROCESS;
  sei.lpVerb = L"runas";
  sei.lpFile = file.c_str();
  sei.lpParameters = params.empty() ? nullptr : params.c_str();
  sei.nShow = SW_SHOWNORMAL;
  if (!::ShellExecuteExW(&sei)) {
    // User declined UAC or elevation unavailable: fall back to a
    // plain open so the installer can still run per-user.
    return ShellOpen(file);
  }
  if (sei.hProcess) ::CloseHandle(sei.hProcess);
  return true;
}

// Authenticode via WinVerifyTrust; signer name from the embedded
// PKCS#7 when present. status: signed/unsigned/invalid/unknown.
EncodableMap AuthenticodeInfo(const std::wstring& path) {
  std::string status = "unknown";
  std::string signer;
  WINTRUST_FILE_INFO file_info{};
  file_info.cbStruct = sizeof(file_info);
  file_info.pcwszFilePath = path.c_str();
  GUID action = WINTRUST_ACTION_GENERIC_VERIFY_V2;
  WINTRUST_DATA data{};
  data.cbStruct = sizeof(data);
  data.dwUIChoice = WTD_UI_NONE;
  data.fdwRevocationChecks = WTD_REVOKE_NONE;
  data.dwUnionChoice = WTD_CHOICE_FILE;
  data.pFile = &file_info;
  data.dwStateAction = WTD_STATEACTION_VERIFY;
  LONG rc = ::WinVerifyTrust(nullptr, &action, &data);
  if (rc == ERROR_SUCCESS) {
    status = "signed";
  } else if (rc == TRUST_E_NOSIGNATURE || rc == TRUST_E_SUBJECT_FORM_UNKNOWN ||
             rc == TRUST_E_PROVIDER_UNKNOWN) {
    status = "unsigned";
  } else if (rc == TRUST_E_BAD_DIGEST || rc == TRUST_E_EXPLICIT_DISTRUST ||
             rc == CERT_E_EXPIRED || rc == CERT_E_UNTRUSTEDROOT ||
             rc == CERT_E_CHAINING) {
    status = (rc == TRUST_E_BAD_DIGEST) ? "invalid" : "signed";
  }
  data.dwStateAction = WTD_STATEACTION_CLOSE;
  ::WinVerifyTrust(nullptr, &action, &data);

  HCERTSTORE store = nullptr;
  HCRYPTMSG msg = nullptr;
  if (::CryptQueryObject(CERT_QUERY_OBJECT_FILE, path.c_str(),
                         CERT_QUERY_CONTENT_FLAG_PKCS7_SIGNED_EMBED,
                         CERT_QUERY_FORMAT_FLAG_BINARY, 0, nullptr, nullptr,
                         nullptr, &store, &msg, nullptr)) {
    DWORD size = 0;
    if (::CryptMsgGetParam(msg, CMSG_SIGNER_CERT_INFO_PARAM, 0, nullptr,
                           &size)) {
      std::vector<BYTE> buf(size);
      if (::CryptMsgGetParam(msg, CMSG_SIGNER_CERT_INFO_PARAM, 0, buf.data(),
                             &size)) {
        auto* info = reinterpret_cast<CMSG_SIGNER_INFO*>(buf.data());
        CERT_INFO cert_info{};
        cert_info.Issuer = info->Issuer;
        cert_info.SerialNumber = info->SerialNumber;
        PCCERT_CONTEXT cert = ::CertFindCertificateInStore(
            store, X509_ASN_ENCODING | PKCS_7_ASN_ENCODING, 0,
            CERT_FIND_SUBJECT_CERT, &cert_info, nullptr);
        if (cert) {
          wchar_t name[512] = {};
          if (::CertGetNameStringW(cert, CERT_NAME_SIMPLE_DISPLAY_TYPE, 0,
                                   nullptr, name, 512) > 1) {
            signer = WideToUtf8(name);
          }
          ::CertFreeCertificateContext(cert);
        }
      }
    }
    if (msg) ::CryptMsgClose(msg);
    if (store) ::CertCloseStore(store, 0);
    if (status == "unsigned" && !signer.empty()) status = "signed";
  }
  return EncodableMap{{EncodableValue("status"), EncodableValue(status)},
                      {EncodableValue("signer"), EncodableValue(signer)}};
}

std::wstring QuoteArg(const std::wstring& s) {
  return L"\"" + s + L"\"";
}

// Extract zip via built-in PowerShell Expand-Archive (no third
// party); 7z/other archives open with the system handler.
bool ExtractArchive(const std::wstring& path, std::wstring* out_dir) {
  std::wstring lower = path;
  std::transform(lower.begin(), lower.end(), lower.begin(), ::towlower);
  std::wstring dir = DownloadDir();
  std::wstring base = BaseName(path);
  size_t dot = base.find_last_of(L'.');
  if (dot != std::wstring::npos) base = base.substr(0, dot);
  std::wstring dest = dir + L"\\" + base;
  EnsureDir(dest);
  *out_dir = dest;
  if (lower.size() >= 4 && lower.compare(lower.size() - 4, 4, L".zip") == 0) {
    std::wstring cmd =
        L"-NoProfile -ExecutionPolicy Bypass -Command \"Expand-Archive "
        L"-LiteralPath '" +
        path + L"' -DestinationPath '" + dest + L"' -Force\"";
    SHELLEXECUTEINFOW sei{};
    sei.cbSize = sizeof(sei);
    sei.fMask = SEE_MASK_NOCLOSEPROCESS;
    sei.lpVerb = L"open";
    sei.lpFile = L"powershell.exe";
    sei.lpParameters = cmd.c_str();
    sei.nShow = SW_HIDE;
    if (!::ShellExecuteExW(&sei) || !sei.hProcess) return false;
    ::WaitForSingleObject(sei.hProcess, 120000);
    DWORD code = 1;
    ::GetExitCodeProcess(sei.hProcess, &code);
    ::CloseHandle(sei.hProcess);
    if (code != 0) return false;
    return ShellOpen(dest);
  }
  return ShellOpen(path);
}

bool RegisterProtocol() {
  wchar_t exe[MAX_PATH] = {};
  if (::GetModuleFileNameW(nullptr, exe, MAX_PATH) == 0) return false;
  HKEY key = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, L"Software\\Classes\\gitapps", 0,
                        nullptr, 0, KEY_WRITE, nullptr, &key,
                        nullptr) != ERROR_SUCCESS) {
    return false;
  }
  const wchar_t* desc = L"URL:GitApps Protocol";
  ::RegSetValueExW(key, nullptr, 0, REG_SZ,
                   reinterpret_cast<const BYTE*>(desc),
                   static_cast<DWORD>((wcslen(desc) + 1) * sizeof(wchar_t)));
  const wchar_t* empty = L"";
  ::RegSetValueExW(key, L"URL Protocol", 0, REG_SZ,
                   reinterpret_cast<const BYTE*>(empty), sizeof(wchar_t));
  HKEY cmd_key = nullptr;
  bool ok = false;
  if (::RegCreateKeyExW(key, L"shell\\open\\command", 0, nullptr, 0,
                        KEY_WRITE, nullptr, &cmd_key, nullptr) ==
      ERROR_SUCCESS) {
    std::wstring cmd = QuoteArg(exe) + L" " + QuoteArg(L"%1");
    ok = ::RegSetValueExW(
             cmd_key, nullptr, 0, REG_SZ,
             reinterpret_cast<const BYTE*>(cmd.c_str()),
             static_cast<DWORD>((cmd.size() + 1) * sizeof(wchar_t))) ==
         ERROR_SUCCESS;
    ::RegCloseKey(cmd_key);
  }
  ::RegCloseKey(key);
  return ok;
}


}  // namespace

PlatformBridge::PlatformBridge(flutter::BinaryMessenger* messenger, HWND window)
    : window_(window) {
  channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "com.lhjyxy99.gitapps/platform",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<EncodableValue>& call,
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
        } else if (m == "authenticodeInfo") {
          result->Success(EncodableValue(
              AuthenticodeInfo(Utf8ToWide(ArgString(args, "path")))));
        } else if (m == "installWindowsPackage") {
          std::wstring path = Utf8ToWide(ArgString(args, "path"));
          std::string action = ArgString(args, "action");
          std::wstring silent = Utf8ToWide(ArgString(args, "silentArgs"));
          bool ok = false;
          std::string error;
          if (action == "runInstallerElevated") {
            std::wstring lower = path;
            std::transform(lower.begin(), lower.end(), lower.begin(),
                           ::towlower);
            if (lower.size() >= 4 &&
                lower.compare(lower.size() - 4, 4, L".msi") == 0) {
              std::wstring params = L"/i " + QuoteArg(path);
              if (!silent.empty()) params += L" " + silent;
              ok = LaunchElevated(L"msiexec.exe", params);
            } else {
              ok = LaunchElevated(path, silent);
            }
          } else if (action == "extractArchive") {
            std::wstring out_dir;
            ok = ExtractArchive(path, &out_dir);
            if (!ok) error = "extract_failed";
          } else {
            ok = ShellOpen(path);
          }
          if (!ok && error.empty()) error = "launch_failed";
          result->Success(EncodableValue(InstallResult(ok, error)));
        } else if (m == "uninstallWindowsApp") {
          std::wstring cmd = Utf8ToWide(ArgString(args, "uninstallString"));
          bool ok = false;
          if (!cmd.empty()) {
            // Uninstall strings are full command lines; run via cmd
            // elevated so quoted paths and arguments survive intact.
            ok = LaunchElevated(L"cmd.exe", L"/c " + cmd);
          }
          result->Success(EncodableValue(InstallResult(
              ok, ok ? "" : "uninstall_launch_failed")));
        } else if (m == "registerProtocol") {
          result->Success(EncodableValue(RegisterProtocol()));
        } else if (m == "taskbarProgress") {
          // ITaskbarList3 progress on the main window; value<0 clears.
          double value = -1;
          if (args) {
            const auto* map = std::get_if<EncodableMap>(args);
            if (map) {
              auto it = map->find(EncodableValue(std::string("value")));
              if (it != map->end()) {
                if (const auto* d = std::get_if<double>(&it->second)) {
                  value = *d;
                }
              }
            }
          }
          bool ok = false;
          ITaskbarList3* taskbar = nullptr;
          if (window_ &&
              SUCCEEDED(::CoCreateInstance(CLSID_TaskbarList, nullptr,
                                           CLSCTX_INPROC_SERVER,
                                           IID_PPV_ARGS(&taskbar))) &&
              taskbar) {
            if (SUCCEEDED(taskbar->HrInit())) {
              if (value < 0) {
                ok = SUCCEEDED(taskbar->SetProgressState(window_, TBPF_NOPROGRESS));
              } else {
                ULONGLONG done = static_cast<ULONGLONG>(value * 1000);
                ok = SUCCEEDED(taskbar->SetProgressValue(window_, done, 1000));
              }
            }
            taskbar->Release();
          }
          result->Success(EncodableValue(ok));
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
        } else if (m == "installedApps") {
          result->Success(EncodableValue(InstalledApps()));
        } else if (m == "installerApps" ||
                   m == "installedSigningFingerprints") {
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
