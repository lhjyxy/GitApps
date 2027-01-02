// GitApps Windows rewrite · 凭据保管接口（platform 层实现）
// 实现方（后续 platform 域）必须用 Windows DPAPI
// （CryptProtectData，当前用户作用域）加密后落盘，
// 或 Windows Credential Manager；严禁明文文件/注册表。
// 本文件只定接口，不含任何存储实现与密钥材料。
library;

import 'auth_logic.dart';

/// 凭据保管：按 githubTokenStorageKey(login) 分账号存取。
abstract interface class CredentialVault {
  /// 读取并解密某账号凭据；无存档返回 null。
  Future<GithubCredential?> read(String login);

  /// 加密保存（覆盖同账号旧凭据束，含 refresh 一并存）。
  Future<void> write(String login, GithubCredential credential);

  /// 删除某账号凭据（退出/移除只删该账号，不影响其它账号）。
  Future<void> delete(String login);
}
