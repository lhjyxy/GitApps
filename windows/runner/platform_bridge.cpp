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
#include <dwmapi.h>
#include <ole2.h>
#include <propkey.h>
#include <propvarutil.h>
#include <shobjidl.h>
#include <wrl/client.h>
#include "resource.h"

#include <algorithm>
#include <cstdint>
#include <fstream>
#include <string>
#include <set>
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
  std::set<std::wstring> seen;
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
      std::wstring dedupe = label + L"|" + RegString(key, L"DisplayVersion") +
                            L"|" + uninstall;
      std::transform(dedupe.begin(), dedupe.end(), dedupe.begin(), ::towlower);
      if (!label.empty() && system_component == 0 && !uninstall.empty() &&
          seen.insert(dedupe).second) {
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
  // Start Menu + Desktop shortcuts (.lnk): portable / per-user
  // apps often have no Uninstall entry. Resolve target exe via
  // IShellLink; dedupe against registry labels and each other.
  {
    std::set<std::wstring> seen_labels;
    for (const auto& v : out) {
      const auto* m = std::get_if<EncodableMap>(&v);
      if (!m) continue;
      auto it = m->find(EncodableValue(std::string("label")));
      if (it != m->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          std::wstring w = Utf8ToWide(*s);
          std::transform(w.begin(), w.end(), w.begin(), ::towlower);
          seen_labels.insert(w);
        }
      }
    }
    const KNOWNFOLDERID* folders[] = {&FOLDERID_Programs,
                                       &FOLDERID_CommonPrograms,
                                       &FOLDERID_Desktop,
                                       &FOLDERID_PublicDesktop};
    std::vector<std::wstring> stack;
    for (const KNOWNFOLDERID* id : folders) {
      std::wstring dir = KnownFolder(*id);
      if (!dir.empty()) stack.push_back(dir);
    }
    int scanned = 0;
    while (!stack.empty() && scanned < 4000) {
      std::wstring dir = stack.back();
      stack.pop_back();
      WIN32_FIND_DATAW fd{};
      HANDLE h = ::FindFirstFileW((dir + L"\\*").c_str(), &fd);
      if (h == INVALID_HANDLE_VALUE) continue;
      do {
        std::wstring name = fd.cFileName;
        if (name == L"." || name == L"..") continue;
        std::wstring path = dir + L"\\" + name;
        if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
          stack.push_back(path);
          continue;
        }
        scanned++;
        std::wstring lower = name;
        std::transform(lower.begin(), lower.end(), lower.begin(), ::towlower);
        if (lower.size() < 4 ||
            lower.compare(lower.size() - 4, 4, L".lnk") != 0) {
          continue;
        }
        std::wstring label = name.substr(0, name.size() - 4);
        std::wstring label_key = label;
        std::transform(label_key.begin(), label_key.end(), label_key.begin(),
                       ::towlower);
        if (label_key.find(L"uninstall") != std::wstring::npos ||
            !seen_labels.insert(label_key).second) {
          continue;
        }
        std::wstring target;
        Microsoft::WRL::ComPtr<IShellLinkW> link;
        if (SUCCEEDED(::CoCreateInstance(CLSID_ShellLink, nullptr,
                                         CLSCTX_INPROC_SERVER,
                                         IID_PPV_ARGS(&link)))) {
          Microsoft::WRL::ComPtr<IPersistFile> file;
          if (SUCCEEDED(link.As(&file)) &&
              SUCCEEDED(file->Load(path.c_str(), STGM_READ))) {
            wchar_t buf[MAX_PATH] = {};
            WIN32_FIND_DATAW tfd{};
            if (SUCCEEDED(link->GetPath(buf, MAX_PATH, &tfd, 0))) {
              target = buf;
            }
          }
        }
        std::wstring target_lower = target;
        std::transform(target_lower.begin(), target_lower.end(),
                       target_lower.begin(), ::towlower);
        if (target_lower.size() < 4 ||
            target_lower.compare(target_lower.size() - 4, 4, L".exe") != 0) {
          continue;
        }
        EncodableMap app;
        app[EncodableValue("label")] = EncodableValue(WideToUtf8(label));
        app[EncodableValue("packageName")] =
            EncodableValue(std::string("shortcut|") + WideToUtf8(path));
        app[EncodableValue("versionName")] = EncodableValue(std::string());
        app[EncodableValue("versionCode")] = EncodableValue(0);
        app[EncodableValue("signingFingerprint")] =
            EncodableValue(std::string());
        app[EncodableValue("signingFingerprints")] =
            EncodableValue(EncodableList{});
        app[EncodableValue("installerKind")] =
            EncodableValue(std::string("windows-shortcut"));
        app[EncodableValue("manifestHint")] =
            EncodableValue(WideToUtf8(target));
        app[EncodableValue("manifestHints")] = EncodableValue(EncodableList{});
        app[EncodableValue("lastUpdateTime")] = EncodableValue(int64_t{0});
        app[EncodableValue("isSystemApp")] = EncodableValue(false);
        out.push_back(EncodableValue(app));
      } while (::FindNextFileW(h, &fd));
      ::FindClose(h);
    }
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



// ---- Jump List (taskbar right-click tasks) ----
// AppUserModelID must match main.cpp (process) and the installer
// shortcuts (installer/gitapps.iss [Icons] AppUserModelID), or the
// shell attaches the list to a different taskbar button and the
// tasks never show. Task arguments are "--tab=<name>"; cold start
// reads them in InitialUrlFromCommandLine, a running instance gets
// them through the single-instance WM_COPYDATA forward, both end
// up as "gitapps://tab/<name>" for Dart. Every failure is silent:
// a missing jump list must never block startup or navigation.
constexpr const wchar_t* kAppUserModelId = L"lhjyxy99.GitApps";

struct JumpTask {
  const wchar_t* tab;        // --tab=<tab>
  std::wstring title;        // PKEY_Title shown in the list
  std::wstring description;  // tooltip
};

// Titles come from Dart (app language) via "updateJumpList"; the
// native defaults only cover the window before Dart first calls
// (and Dart failing to call at all): Chinese system -> Chinese,
// anything else -> English, matching the app's own fallback.
std::vector<JumpTask> DefaultJumpTasks() {
  wchar_t locale[LOCALE_NAME_MAX_LENGTH] = {};
  bool zh = ::GetUserDefaultLocaleName(locale, LOCALE_NAME_MAX_LENGTH) > 0 &&
            (locale[0] == L'z' && locale[1] == L'h');
  if (zh) {
    return {{L"discover", L"发现", L"打开发现页"},
            {L"search", L"搜索", L"打开搜索页"},
            {L"library", L"应用库", L"打开应用库"},
            {L"settings", L"设置", L"打开设置"}};
  }
  return {{L"discover", L"Discover", L"Open Discover"},
          {L"search", L"Search", L"Open Search"},
          {L"library", L"Library", L"Open Library"},
          {L"settings", L"Settings", L"Open Settings"}};
}

bool UpdateJumpList(const std::vector<JumpTask>& tasks) {
  using Microsoft::WRL::ComPtr;
  wchar_t exe[MAX_PATH] = {};
  if (::GetModuleFileNameW(nullptr, exe, MAX_PATH) == 0) return false;

  ComPtr<ICustomDestinationList> dest;
  if (FAILED(::CoCreateInstance(CLSID_DestinationList, nullptr,
                                CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dest))) ||
      !dest) {
    return false;
  }
  if (FAILED(dest->SetAppID(kAppUserModelId))) return false;

  UINT min_slots = 0;
  ComPtr<IObjectArray> removed;
  if (FAILED(dest->BeginList(&min_slots, IID_PPV_ARGS(&removed)))) {
    return false;
  }
  // Respect tasks the user removed from the list: the shell reports
  // them here and re-adding them on every launch would fight the
  // user. Match on the --tab= argument, titles may be localized.
  std::vector<std::wstring> removed_args;
  if (removed) {
    UINT count = 0;
    if (SUCCEEDED(removed->GetCount(&count))) {
      for (UINT i = 0; i < count; i++) {
        ComPtr<IShellLinkW> link;
        if (FAILED(removed->GetAt(i, IID_PPV_ARGS(&link))) || !link) {
          continue;
        }
        wchar_t args[MAX_PATH] = {};
        if (SUCCEEDED(link->GetArguments(args, MAX_PATH)) && args[0]) {
          removed_args.emplace_back(args);
        }
      }
    }
  }

  ComPtr<IObjectCollection> collection;
  if (FAILED(::CoCreateInstance(CLSID_EnumerableObjectCollection, nullptr,
                                CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&collection))) ||
      !collection) {
    dest->AbortList();
    return false;
  }

  for (const auto& task : tasks) {
    std::wstring args = std::wstring(L"--tab=") + task.tab;
    if (std::find(removed_args.begin(), removed_args.end(), args) !=
        removed_args.end()) {
      continue;
    }
    ComPtr<IShellLinkW> link;
    if (FAILED(::CoCreateInstance(CLSID_ShellLink, nullptr,
                                  CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&link))) ||
        !link) {
      continue;
    }
    link->SetPath(exe);
    link->SetArguments(args.c_str());
    link->SetDescription(task.description.c_str());
    link->SetIconLocation(exe, 0);
    // The visible label is PKEY_Title on the link's property store;
    // without it the shell shows the exe name for every task.
    ComPtr<IPropertyStore> store;
    if (SUCCEEDED(link.As(&store)) && store) {
      PROPVARIANT title;
      if (SUCCEEDED(::InitPropVariantFromString(task.title.c_str(),
                                                &title))) {
        store->SetValue(PKEY_Title, title);
        store->Commit();
        ::PropVariantClear(&title);
      }
    }
    collection->AddObject(link.Get());
  }

  ComPtr<IObjectArray> array;
  if (FAILED(collection.As(&array)) || !array ||
      FAILED(dest->AddUserTasks(array.Get())) ||
      FAILED(dest->CommitList())) {
    dest->AbortList();
    return false;
  }
  return true;
}

// ---- Tray / drag-drop / protocol forwarding / registry icon ----
flutter::MethodChannel<EncodableValue>* g_channel = nullptr;
HWND g_window = nullptr;
constexpr UINT kTrayMessage = WM_APP + 1;
constexpr UINT kTrayId = 1;

std::string NormalizeIncomingUrl(std::string url) {
  // Jump List task argument ("--tab=search", possibly inside a
  // forwarded command line): whitelist the four task tabs, turn
  // into the internal route Dart switches tabs on. Unknown tabs
  // return empty so callers drop them instead of misrouting a
  // stray argument into the repo-link opener.
  size_t tab_pos = url.find("--tab=");
  if (tab_pos != std::string::npos &&
      (tab_pos == 0 || url[tab_pos - 1] == ' ' ||
       url[tab_pos - 1] == '"')) {
    std::string name;
    for (size_t i = tab_pos + 6; i < url.size(); i++) {
      char c = url[i];
      if ((c >= 'a' && c <= 'z') || c == '-') {
        name += c;
      } else {
        break;
      }
    }
    if (name == "discover" || name == "search" || name == "library" ||
        name == "settings") {
      return "gitapps://tab/" + name;
    }
    return "";
  }
  const std::string prefix = "gitapps://";
  if (url.rfind(prefix, 0) == 0) {
    std::string rest = url.substr(prefix.size());
    if (rest.rfind("tab/", 0) == 0) return url;
    if (rest.rfind("github.com/", 0) == 0) return "https://" + rest;
    if (rest.find('/') != std::string::npos) return "https://github.com/" + rest;
    return url;
  }
  return url;
}

std::string InitialUrlFromCommandLine() {
  int argc = 0;
  LPWSTR* argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  std::string found;
  if (argv) {
    for (int i = 1; i < argc; i++) {
      std::string arg = WideToUtf8(argv[i]);
      if (arg.rfind("gitapps://", 0) == 0 ||
          arg.rfind("https://github.com/", 0) == 0 ||
          arg.rfind("--tab=", 0) == 0) {
        found = NormalizeIncomingUrl(arg);
        if (!found.empty()) break;
      }
    }
    ::LocalFree(argv);
  }
  return found;
}

void TrayAdd(HWND hwnd) {
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = hwnd;
  nid.uID = kTrayId;
  nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  nid.uCallbackMessage = kTrayMessage;
  nid.hIcon = ::LoadIconW(::GetModuleHandleW(nullptr),
                          MAKEINTRESOURCEW(IDI_APP_ICON));
  wcsncpy_s(nid.szTip, L"GitApps", _TRUNCATE);
  ::Shell_NotifyIconW(NIM_ADD, &nid);
}

bool RunHidden(const std::wstring& cmd) {
  STARTUPINFOW si{}; si.cb = sizeof(si); si.dwFlags = STARTF_USESHOWWINDOW;
  si.wShowWindow = SW_HIDE;
  PROCESS_INFORMATION pi{};
  std::wstring mutable_cmd = cmd;
  if (!::CreateProcessW(nullptr, mutable_cmd.data(), nullptr, nullptr, FALSE,
                        CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi))
    return false;
  ::WaitForSingleObject(pi.hProcess, 15000);
  DWORD code = 1; ::GetExitCodeProcess(pi.hProcess, &code);
  ::CloseHandle(pi.hThread); ::CloseHandle(pi.hProcess);
  return code == 0;
}
bool SetBackgroundTask(bool enabled) {
  if (!enabled)
    return RunHidden(L"schtasks /Delete /TN GitAppsUpdateCheck /F") || true;
  wchar_t exe[MAX_PATH]{}; ::GetModuleFileNameW(nullptr, exe, MAX_PATH);
  std::wstring cmd = L"schtasks /Create /TN GitAppsUpdateCheck /SC DAILY /ST 09:00 /F /TR \"" ;
  cmd += exe; cmd += L" --background-check\"";
  return RunHidden(cmd);
}
bool ShowTrayNotification(HWND hwnd, const std::wstring& title,
                          const std::wstring& body) {
  if (!hwnd) return false;
  NOTIFYICONDATAW nid{}; nid.cbSize = sizeof(nid); nid.hWnd = hwnd;
  nid.uID = kTrayId; nid.uFlags = NIF_INFO; nid.dwInfoFlags = NIIF_INFO;
  wcsncpy_s(nid.szInfoTitle, title.c_str(), _TRUNCATE);
  wcsncpy_s(nid.szInfo, body.c_str(), _TRUNCATE);
  return ::Shell_NotifyIconW(NIM_MODIFY, &nid) != 0;
}
void TrayRemove(HWND hwnd) {
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = hwnd;
  nid.uID = kTrayId;
  ::Shell_NotifyIconW(NIM_DELETE, &nid);
}

void RestoreWindow(HWND hwnd) {
  ::ShowWindow(hwnd, SW_RESTORE);
  ::SetForegroundWindow(hwnd);
}

// Open a registry Uninstall subkey from "hive|subkey" packageName.
HKEY OpenUninstallKey(const std::string& package_name) {
  size_t bar = package_name.find('|');
  if (bar == std::string::npos) return nullptr;
  std::string tag = package_name.substr(0, bar);
  std::wstring sub = Utf8ToWide(package_name.substr(bar + 1));
  HKEY root = HKEY_CURRENT_USER;
  REGSAM access = KEY_READ;
  std::wstring path =
      L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\" + sub;
  if (tag == "hklm64") {
    root = HKEY_LOCAL_MACHINE;
    access |= KEY_WOW64_64KEY;
  } else if (tag == "hklm32") {
    root = HKEY_LOCAL_MACHINE;
    access |= KEY_WOW64_32KEY;
    path = L"SOFTWARE\\WOW6432Node\\Microsoft\\Windows\\CurrentVersion\\"
           L"Uninstall\\" + sub;
  } else if (tag != "hkcu") {
    return nullptr;
  }
  HKEY key = nullptr;
  if (::RegOpenKeyExW(root, path.c_str(), 0, access, &key) != ERROR_SUCCESS) {
    return nullptr;
  }
  return key;
}

// Registry DisplayIcon -> 32bpp BMP bytes (Flutter Image.memory
// decodes BMP). Empty on any failure, never a fake icon.
EncodableValue RegistryAppIcon(const std::string& package_name) {
  HKEY key = OpenUninstallKey(package_name);
  if (!key) return EncodableValue();
  std::wstring display_icon = RegString(key, L"DisplayIcon");
  ::RegCloseKey(key);
  if (display_icon.empty()) return EncodableValue();
  int icon_index = 0;
  size_t comma = display_icon.find_last_of(L',');
  if (comma != std::wstring::npos) {
    std::wstring tail = display_icon.substr(comma + 1);
    wchar_t* end = nullptr;
    long parsed = ::wcstol(tail.c_str(), &end, 10);
    if (end != tail.c_str()) {
      icon_index = static_cast<int>(parsed);
      display_icon = display_icon.substr(0, comma);
    }
  }
  if (display_icon.size() >= 2 && display_icon.front() == L'"' &&
      display_icon.back() == L'"') {
    display_icon = display_icon.substr(1, display_icon.size() - 2);
  }
  HICON icon = nullptr;
  if (::ExtractIconExW(display_icon.c_str(), icon_index, &icon, nullptr, 1) !=
          1 ||
      !icon) {
    return EncodableValue();
  }
  ICONINFO info{};
  EncodableValue result;
  if (::GetIconInfo(icon, &info) && info.hbmColor) {
    BITMAP bm{};
    if (::GetObjectW(info.hbmColor, sizeof(bm), &bm) && bm.bmWidth > 0 &&
        bm.bmHeight > 0) {
      int w = bm.bmWidth;
      int h = bm.bmHeight;
      BITMAPINFOHEADER header{};
      header.biSize = sizeof(header);
      header.biWidth = w;
      header.biHeight = -h;
      header.biPlanes = 1;
      header.biBitCount = 32;
      header.biCompression = BI_RGB;
      std::vector<uint8_t> pixels(static_cast<size_t>(w) * h * 4);
      HDC dc = ::GetDC(nullptr);
      int lines = ::GetDIBits(dc, info.hbmColor, 0, h, pixels.data(),
                              reinterpret_cast<BITMAPINFO*>(&header),
                              DIB_RGB_COLORS);
      ::ReleaseDC(nullptr, dc);
      if (lines == h) {
        std::vector<uint8_t> bmp;
        uint32_t file_size = 14 + sizeof(header) +
                             static_cast<uint32_t>(pixels.size());
        auto push16 = [&](uint16_t v) {
          bmp.push_back(static_cast<uint8_t>(v & 0xff));
          bmp.push_back(static_cast<uint8_t>(v >> 8));
        };
        auto push32 = [&](uint32_t v) {
          for (int i = 0; i < 4; i++) {
            bmp.push_back(static_cast<uint8_t>((v >> (8 * i)) & 0xff));
          }
        };
        bmp.push_back('B');
        bmp.push_back('M');
        push32(file_size);
        push16(0);
        push16(0);
        push32(14 + sizeof(header));
        const uint8_t* hb = reinterpret_cast<const uint8_t*>(&header);
        bmp.insert(bmp.end(), hb, hb + sizeof(header));
        bmp.insert(bmp.end(), pixels.begin(), pixels.end());
        result = EncodableValue(bmp);
      }
    }
  }
  if (info.hbmColor) ::DeleteObject(info.hbmColor);
  if (info.hbmMask) ::DeleteObject(info.hbmMask);
  ::DestroyIcon(icon);
  return result;
}

bool CopyTextToClipboard(const std::wstring& text) {
  if (!::OpenClipboard(nullptr)) return false;
  ::EmptyClipboard();
  size_t bytes = (text.size() + 1) * sizeof(wchar_t);
  HGLOBAL mem = ::GlobalAlloc(GMEM_MOVEABLE, bytes);
  bool ok = false;
  if (mem) {
    void* dst = ::GlobalLock(mem);
    if (dst) {
      memcpy(dst, text.c_str(), bytes);
      ::GlobalUnlock(mem);
      ok = ::SetClipboardData(CF_UNICODETEXT, mem) != nullptr;
    }
    if (!ok) ::GlobalFree(mem);
  }
  ::CloseClipboard();
  return ok;
}

void NotifyDragHover(bool hovering) {
  if (g_channel) {
    g_channel->InvokeMethod("dragHover",
                            std::make_unique<EncodableValue>(hovering));
  }
}

class DropTarget : public IDropTarget {
 public:
  ULONG STDMETHODCALLTYPE AddRef() override { return ++refs_; }
  ULONG STDMETHODCALLTYPE Release() override {
    ULONG r = --refs_;
    if (r == 0) delete this;
    return r;
  }
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
    if (riid == IID_IUnknown || riid == IID_IDropTarget) {
      *ppv = static_cast<IDropTarget*>(this);
      AddRef();
      return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
  }
  HRESULT STDMETHODCALLTYPE DragEnter(IDataObject*, DWORD, POINTL,
                                      DWORD* effect) override {
    NotifyDragHover(true);
    *effect = DROPEFFECT_COPY;
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE DragOver(DWORD, POINTL, DWORD* effect) override {
    *effect = DROPEFFECT_COPY;
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE DragLeave() override {
    NotifyDragHover(false);
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE Drop(IDataObject* data, DWORD, POINTL,
                                 DWORD* effect) override {
    NotifyDragHover(false);
    *effect = DROPEFFECT_COPY;
    FORMATETC fmt{CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
    STGMEDIUM medium{};
    if (SUCCEEDED(data->GetData(&fmt, &medium))) {
      HDROP drop = static_cast<HDROP>(medium.hGlobal);
      UINT count = ::DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
      EncodableList files;
      for (UINT i = 0; i < count; i++) {
        wchar_t path[MAX_PATH] = {};
        if (::DragQueryFileW(drop, i, path, MAX_PATH) > 0) {
          files.push_back(EncodableValue(WideToUtf8(path)));
        }
      }
      ::ReleaseStgMedium(&medium);
      if (g_channel && !files.empty()) {
        g_channel->InvokeMethod("incomingFiles",
                                std::make_unique<EncodableValue>(files));
      }
    }
    return S_OK;
  }

 private:
  ULONG refs_ = 1;
};
DropTarget* g_drop_target = nullptr;

}  // namespace

PlatformBridge::PlatformBridge(flutter::BinaryMessenger* messenger, HWND window)
    : window_(window) {
  g_window = window;
  TrayAdd(window);
  // Jump List with system-language titles now; Dart re-sends with
  // app-language titles after init ("updateJumpList"). Silent on
  // failure by design.
  UpdateJumpList(DefaultJumpTasks());
  ::OleInitialize(nullptr);
  g_drop_target = new DropTarget();
  if (FAILED(::RegisterDragDrop(window, g_drop_target))) {
    ::DragAcceptFiles(window, TRUE);
  }
  channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "com.lhjyxy99.gitapps/platform",
      &flutter::StandardMethodCodec::GetInstance());
  g_channel = channel_.get();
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
        } else if (m == "openFile" || m == "installWithPackage") {
          // Windows installer assets (EXE/MSI/MSIX/ZIP) open with the
          // system handler; the OS installer UI is the confirmation.
          result->Success(
              EncodableValue(ShellOpen(Utf8ToWide(ArgString(args, "path")))));
        } else if (m == "openDownloadDir") {
          result->Success(EncodableValue(ShellOpen(DownloadDir())));
        } else if (m == "openExtracted" || m == "shareExtracted") {
          result->Success(
              EncodableValue(ShellOpen(Utf8ToWide(ArgString(args, "uri")))));
        } else if (m == "shareText") {
          // Desktop equivalent: copy to clipboard, Dart shows copied UI.
          result->Success(EncodableValue(
              CopyTextToClipboard(Utf8ToWide(ArgString(args, "text")))));
        } else if (m == "shareFile") {
          result->Success(EncodableValue(
              CopyTextToClipboard(Utf8ToWide(ArgString(args, "path")))));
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
        } else if (m == "setTitleBarDark") {
          BOOL dark = ArgBool(args, "dark") ? TRUE : FALSE;
          bool ok = window_ && SUCCEEDED(::DwmSetWindowAttribute(
                                   window_, DWMWA_USE_IMMERSIVE_DARK_MODE,
                                   &dark, sizeof(dark)));
          // Win11 caption/text colors; ignored (error) on older Windows.
          COLORREF caption = dark ? RGB(32, 32, 32) : RGB(243, 243, 243);
          COLORREF text = dark ? RGB(255, 255, 255) : RGB(0, 0, 0);
          if (window_) {
            ::DwmSetWindowAttribute(window_, 35, &caption, sizeof(caption));
            ::DwmSetWindowAttribute(window_, 36, &text, sizeof(text));
          }
          result->Success(EncodableValue(ok));
        } else if (m == "registerProtocol") {
          result->Success(EncodableValue(RegisterProtocol()));
        } else if (m == "updateJumpList") {
          // Titles in the app language; missing/empty keys keep the
          // native default for that task. Failure stays silent
          // (false), Dart never surfaces it.
          auto tasks = DefaultJumpTasks();
          for (auto& task : tasks) {
            std::string title =
                ArgString(args, WideToUtf8(task.tab).c_str());
            if (!title.empty()) {
              task.title = Utf8ToWide(title);
              task.description = task.title;
            }
          }
          result->Success(EncodableValue(UpdateJumpList(tasks)));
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
        } else if (m == "vibratorInfoRemoved") {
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
        } else if (m == "initialUrl") {
          std::string url = InitialUrlFromCommandLine();
          result->Success(url.empty() ? EncodableValue()
                                      : EncodableValue(url));
        } else if (m == "appIcon") {
          result->Success(
              RegistryAppIcon(ArgString(args, "packageName")));
        } else if (m == "takePendingImportText" || m == "apkPackageInfo") {
          result->Success(EncodableValue());
        } else if (m == "openApp" || m == "uninstallApp") {
          HKEY key = OpenUninstallKey(ArgString(args, "packageName"));
          bool ok = false;
          if (key) {
            if (m == "uninstallApp") {
              std::wstring cmd = RegString(key, L"UninstallString");
              ok = !cmd.empty() &&
                   LaunchElevated(L"cmd.exe", L"/c " + cmd);
            } else {
              std::wstring icon = RegString(key, L"DisplayIcon");
              size_t comma = icon.find_last_of(L',');
              if (comma != std::wstring::npos) icon = icon.substr(0, comma);
              if (icon.size() >= 2 && icon.front() == L'"' &&
                  icon.back() == L'"') {
                icon = icon.substr(1, icon.size() - 2);
              }
              ok = ShellOpen(icon);
            }
            ::RegCloseKey(key);
          }
          result->Success(EncodableValue(ok));
        } else if (m == "vibrate" ||
                   m == "openQqGroup" || m == "openBatterySettings" ||
                   m == "openDefaultLinkSettings" ||
                   m == "preloadGithubWeb") {
          result->Success(EncodableValue(false));
        } else if (m == "setBackgroundAutoUpdate") {
          result->Success(
              EncodableValue(SetBackgroundTask(ArgBool(args, "enabled"))));
        } else if (m == "showNotification") {
          result->Success(EncodableValue(ShowTrayNotification(
              g_window, Utf8ToWide(ArgString(args, "title")),
              Utf8ToWide(ArgString(args, "body")))));
        } else if (m == "networkMeteredOrWeak") {
          result->Success(EncodableValue(false));
        } else if (m == "setGithubWebPreloadPaused") {
          result->Success(EncodableValue(true));
        } else {
          result->NotImplemented();
        }
      });
}

PlatformBridge::~PlatformBridge() {
  if (g_window) {
    ::RevokeDragDrop(g_window);
    TrayRemove(g_window);
  }
  if (g_drop_target) {
    g_drop_target->Release();
    g_drop_target = nullptr;
  }
  g_channel = nullptr;
  g_window = nullptr;
}

bool PlatformBridgeHandleMessage(HWND hwnd, UINT message, WPARAM wparam,
                                 LPARAM lparam, LRESULT* result) {
  if (message == kTrayMessage) {
    UINT event = static_cast<UINT>(lparam);
    if (event == WM_LBUTTONDBLCLK) {
      RestoreWindow(hwnd);
    } else if (event == WM_RBUTTONUP) {
      POINT pt{};
      ::GetCursorPos(&pt);
      HMENU menu = ::CreatePopupMenu();
      ::AppendMenuW(menu, MF_STRING, 1, L"Open GitApps");
      ::AppendMenuW(menu, MF_STRING, 2, L"Exit");
      ::SetForegroundWindow(hwnd);
      int cmd = ::TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY, pt.x,
                                 pt.y, 0, hwnd, nullptr);
      ::DestroyMenu(menu);
      if (cmd == 1) {
        RestoreWindow(hwnd);
      } else if (cmd == 2) {
        ::PostMessageW(hwnd, WM_CLOSE, 0, 0);
      }
    }
    *result = 0;
    return true;
  }
  if (message == WM_DROPFILES) {
    HDROP drop = reinterpret_cast<HDROP>(wparam);
    UINT count = ::DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
    EncodableList files;
    for (UINT i = 0; i < count; i++) {
      wchar_t path[MAX_PATH] = {};
      if (::DragQueryFileW(drop, i, path, MAX_PATH) > 0) {
        files.push_back(EncodableValue(WideToUtf8(path)));
      }
    }
    ::DragFinish(drop);
    if (g_channel && !files.empty()) {
      g_channel->InvokeMethod("incomingFiles",
                              std::make_unique<EncodableValue>(files));
    }
    RestoreWindow(hwnd);
    *result = 0;
    return true;
  }
  if (message == WM_COPYDATA) {
    auto* data = reinterpret_cast<COPYDATASTRUCT*>(lparam);
    if (data && data->dwData == 1 && data->lpData && data->cbData > 0 &&
        g_channel) {
      std::string url(static_cast<const char*>(data->lpData),
                      data->cbData);
      while (!url.empty() && url.back() == '\0') url.pop_back();
      std::string normalized = NormalizeIncomingUrl(url);
      if (!normalized.empty()) {
        g_channel->InvokeMethod(
            "incomingUrl",
            std::make_unique<EncodableValue>(normalized));
      }
    }
    RestoreWindow(hwnd);
    *result = TRUE;
    return true;
  }
  return false;
}
