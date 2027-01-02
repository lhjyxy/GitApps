// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 搜索层仓库视图（纯数据，无 UI/平台依赖）。
///
/// 旧工程 search_logic 直接依赖 engine/models.dart 的 Repo
/// （含安卓签名/manifest/包名等字段），不适合 Windows 重写；
/// 本类只留搜索打分/筛选/融合需要的字段，Windows 安装包
/// 确认状态用 [hasWindowsInstaller]/[installerUnknown] 表达
/// （对应旧 hasAndroidInstaller 的位置，语义换 Windows 包：
/// exe/msi/msix/zip 便携等已确认可装）。App 侧把自己的
/// 模型适配到本类，搜索层不反向依赖 App 模型。
library;

import 'search_filters.dart';

class SearchRepo implements FilterableRepo {
  const SearchRepo({
    required this.name,
    required this.fullName,
    required this.owner,
    this.description = '',
    this.topics = const [],
    this.language = '',
    this.licenseSpdxId,
    this.stars = 0,
    this.forks = 0,
    this.createdAt,
    this.pushedAt,
    this.archived = false,
    this.isFork = false,
    this.hasWindowsInstaller = false,
    this.installerUnknown = false,
    this.latestDate = '',
    this.updatedAt = '',
    this.latestTag = '',
    this.downloadCount = 0,
  });

  @override
  final String name;
  @override
  final String fullName; // owner/name
  @override
  final String owner;
  @override
  final String description;
  @override
  final List<String> topics;
  @override
  final String language;
  @override
  final String? licenseSpdxId;
  @override
  final int stars;
  @override
  final int forks;
  @override
  final DateTime? createdAt;
  @override
  final DateTime? pushedAt;
  @override
  final bool archived;
  @override
  final bool isFork;

  /// 已确认有 Windows 可装包（核实通过才 true）。
  final bool hasWindowsInstaller;

  /// 安装包核实中/未知：不得冒充已确认放行（见 applySearchView）。
  final bool installerUnknown;

  /// 最新 Release 日期字符串（ISO），排序/筛选优先用。
  final String latestDate;

  /// 仓库更新时间字符串（ISO），latestDate 缺失时兜底。
  final String updatedAt;

  final String latestTag;
  final int downloadCount;

  /// 仓库短名（旧 Repo.repoName 的对应口径）。
  String get repoName => name;
}
