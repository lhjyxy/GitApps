/// GitApps 翻译搜索扩展：开关默认关、内置词典优先、在线 BYOK opt-in。
///
/// 结论依据（README §6）：
/// - 翻译搜索主开关**默认关**：关时不扩展、不联网，结果只来自原词。
/// - 开后优先用内置中英技术词典（零网络/零隐私/零包体问题）。
/// - 在线翻译仅 BYOK opt-in：用户自填 endpoint/Key，默认关；
///   接口形态借鉴 LibreTranslate（AGPL-3.0）的 `POST /translate`，
///   只借鉴形态、不复制代码、不预置任何公共实例与 Key。
/// - 离线模型不内置（Argos / fastText / Mozilla Translations 仅作论证
///   对照：模型体积与许可成本不划算）。
///
/// 纯 Dart、无依赖；在线实现由 App 侧用现有 HTTP 栈实现 [OnlineTranslator]。

/// 在线翻译 BYOK 接口。App 侧实现时须：只发往用户填的 [endpoint]、
/// 带超时、失败抛错由扩展器回退原词，绝不预置公共实例/Key。
library;

abstract interface class OnlineTranslator {
  /// 把 [text] 译成英文（或 [targetLang]），返回译文。
  Future<String> translate(
    String text, {
    required String endpoint,
    required String apiKey,
    String targetLang = 'en',
  });
}

/// 翻译搜索配置。默认全关；可 JSON 持久化（设置做实）。
class TranslationSearchConfig {
  /// 主开关，默认关。
  final bool enabled;

  /// 在线 BYOK 子开关，默认关；主开关关时一并失效。
  final bool onlineEnabled;

  /// 用户自填 endpoint（BYOK），未填为 null。
  final String? endpoint;

  /// 用户自填 Key（BYOK），只存本地设置；未填为 null。
  /// 注意：不得写入日志/记忆/分享内容。
  final String? apiKey;

  /// 每词最多扩展几个译词，防查询爆炸。
  final int maxExpansionsPerTerm;

  /// 扩展词权重（原词为 1.0），本地打分用。
  final double expansionWeight;

  const TranslationSearchConfig({
    this.enabled = false,
    this.onlineEnabled = false,
    this.endpoint,
    this.apiKey,
    this.maxExpansionsPerTerm = 3,
    this.expansionWeight = 0.85,
  });

  /// 是否真的会走在线翻译：主开关+子开关+endpoint+Key 四者齐备。
  bool get onlineActive =>
      enabled &&
      onlineEnabled &&
      (endpoint?.trim().isNotEmpty ?? false) &&
      (apiKey?.trim().isNotEmpty ?? false);

  TranslationSearchConfig copyWith({
    bool? enabled,
    bool? onlineEnabled,
    String? endpoint,
    bool clearEndpoint = false,
    String? apiKey,
    bool clearApiKey = false,
    int? maxExpansionsPerTerm,
    double? expansionWeight,
  }) {
    return TranslationSearchConfig(
      enabled: enabled ?? this.enabled,
      onlineEnabled: onlineEnabled ?? this.onlineEnabled,
      endpoint: clearEndpoint ? null : (endpoint ?? this.endpoint),
      apiKey: clearApiKey ? null : (apiKey ?? this.apiKey),
      maxExpansionsPerTerm: maxExpansionsPerTerm ?? this.maxExpansionsPerTerm,
      expansionWeight: expansionWeight ?? this.expansionWeight,
    );
  }

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'onlineEnabled': onlineEnabled,
    'endpoint': endpoint,
    'apiKey': apiKey,
    'maxExpansionsPerTerm': maxExpansionsPerTerm,
    'expansionWeight': expansionWeight,
  };

  factory TranslationSearchConfig.fromJson(Map<String, Object?> json) {
    return TranslationSearchConfig(
      enabled: json['enabled'] as bool? ?? false,
      onlineEnabled: json['onlineEnabled'] as bool? ?? false,
      endpoint: json['endpoint'] as String?,
      apiKey: json['apiKey'] as String?,
      maxExpansionsPerTerm: json['maxExpansionsPerTerm'] as int? ?? 3,
      expansionWeight: (json['expansionWeight'] as num?)?.toDouble() ?? 0.85,
    );
  }
}

/// 一次扩展的结果：原词组 + 扩展词组 + 来源，供 UI 明示
/// 「已扩展：下载器 → downloader, download manager」。
class ExpandedQuery {
  final List<String> originalTerms;
  final List<String> expansionTerms;

  /// 扩展来源：none（未扩展）/ dictionary（内置词典）/ online（BYOK）。
  final String source;

  const ExpandedQuery({
    required this.originalTerms,
    this.expansionTerms = const [],
    this.source = 'none',
  });

  bool get expanded => expansionTerms.isNotEmpty;

  /// 全部词（原词在前），本地 OR 打分用。
  List<String> get allTerms => [...originalTerms, ...expansionTerms];
}

/// 内置中英技术词典扩展器。
class TranslationExpander {
  final TranslationSearchConfig config;
  final OnlineTranslator? onlineTranslator;
  final Duration onlineTimeout;

  const TranslationExpander({
    this.config = const TranslationSearchConfig(),
    this.onlineTranslator,
    this.onlineTimeout = const Duration(milliseconds: 2500),
  });

  /// 内置词典词条（供纠错词表复用）。
  static Iterable<String> get dictionaryTerms => [
    ..._zhToEn.keys,
    for (final v in _zhToEn.values) ...v,
  ];

  /// 同步扩展：只走内置词典。主开关关时原样返回。
  ExpandedQuery expandWithDictionary(List<String> terms) {
    if (!config.enabled) {
      return ExpandedQuery(originalTerms: terms);
    }
    final expansions = <String>[];
    final seen = terms.map((t) => t.toLowerCase()).toSet();
    for (final term in terms) {
      for (final cand in _lookup(term)) {
        if (expansions.length >= config.maxExpansionsPerTerm * terms.length) {
          break;
        }
        if (seen.add(cand.toLowerCase())) expansions.add(cand);
      }
    }
    return ExpandedQuery(
      originalTerms: terms,
      expansionTerms: expansions,
      source: expansions.isEmpty ? 'none' : 'dictionary',
    );
  }

  /// 完整扩展：词典优先；词典无命中且 BYOK opt-in 齐备时才在线，
  /// 超时/失败回退原词，绝不阻塞出结果。
  Future<ExpandedQuery> expand(List<String> terms) async {
    final dict = expandWithDictionary(terms);
    if (!config.enabled || dict.expanded) return dict;
    if (!config.onlineActive || onlineTranslator == null) return dict;
    try {
      final joined = terms.join(' ');
      final translated = await onlineTranslator!
          .translate(
            joined,
            endpoint: config.endpoint!.trim(),
            apiKey: config.apiKey!.trim(),
          )
          .timeout(onlineTimeout);
      final words = translated
          .trim()
          .split(RegExp(r'\s+'))
          .where((w) => w.isNotEmpty)
          .take(config.maxExpansionsPerTerm * terms.length)
          .toList();
      // 整句译文作为短语保留，单词拆分供本地 OR 打分。
      final expansions = <String>[
        if (translated.trim().contains(' ')) translated.trim(),
        ...words,
      ];
      final seen = terms.map((t) => t.toLowerCase()).toSet();
      expansions.retainWhere((e) => seen.add(e.toLowerCase()));
      if (expansions.isEmpty) return dict;
      return ExpandedQuery(
        originalTerms: terms,
        expansionTerms: expansions,
        source: 'online',
      );
    } catch (_) {
      return dict; // 回退原词，不抛错阻塞搜索
    }
  }

  List<String> _lookup(String term) {
    final t = term.trim();
    if (t.isEmpty) return const [];
    final direct = _zhToEn[t];
    if (direct != null) {
      return direct.take(config.maxExpansionsPerTerm).toList();
    }
    // 英→中反向（英文词查中文描述）。
    final reverse = _enToZh[t.toLowerCase()];
    if (reverse != null) {
      return reverse.take(config.maxExpansionsPerTerm).toList();
    }
    // 中文长词包含词典词时做子串命中（如「视频下载器」含「下载器」）。
    if (_hasCjk(t)) {
      final hits = <String>[];
      // 长词优先：视频下载器先命中下载器/视频播放器类长词，
      // 不被文件/视频等短词占满扩展名额。
      final entries = _zhToEn.entries.toList()
        ..sort((a, b) => b.key.length.compareTo(a.key.length));
      for (final entry in entries) {
        if (t.contains(entry.key) && entry.key.length >= 2) {
          hits.addAll(entry.value.take(1));
          if (hits.length >= config.maxExpansionsPerTerm) break;
        }
      }
      return hits;
    }
    return const [];
  }

  static bool _hasCjk(String s) =>
      s.runes.any((r) => r >= 0x4E00 && r <= 0x9FFF);

  static final Map<String, List<String>> _enToZh = () {
    final map = <String, List<String>>{};
    _zhToEn.forEach((zh, ens) {
      for (final en in ens) {
        (map[en.toLowerCase()] ??= []).add(zh);
      }
    });
    return map;
  }();

  /// 内置中英技术词典：一词多译按常用度排序。
  /// 覆盖 GitHub 上找安卓工具/应用的高频中文词；长尾靠 BYOK 或原词。
  static const Map<String, List<String>> _zhToEn = {
    '下载器': ['downloader', 'download manager'],
    '下载': ['download', 'downloader'],
    '播放器': ['player', 'media player'],
    '视频': ['video'],
    '音乐': ['music', 'audio'],
    '文件管理器': ['file manager', 'file explorer'],
    '文件': ['file'],
    '浏览器': ['browser'],
    '编辑器': ['editor'],
    '笔记': ['notes', 'note taking'],
    '相册': ['gallery', 'photo'],
    '照片': ['photo', 'image'],
    '图片': ['image', 'picture'],
    '天气': ['weather'],
    '地图': ['map', 'maps'],
    '导航': ['navigation'],
    '翻译': ['translate', 'translator', 'translation'],
    '词典': ['dictionary'],
    '密码': ['password'],
    '密码管理器': ['password manager'],
    '备份': ['backup'],
    '同步': ['sync'],
    '代理': ['proxy'],
    '防火墙': ['firewall'],
    '杀毒': ['antivirus'],
    '清理': ['cleaner', 'cleanup'],
    '录屏': ['screen recorder', 'screen recording'],
    '截图': ['screenshot'],
    '录音': ['recorder', 'voice recorder'],
    '阅读': ['reader', 'reading'],
    '漫画': ['manga', 'comic'],
    '小说': ['novel', 'ebook'],
    '电子书': ['ebook', 'epub reader'],
    '游戏': ['game'],
    '模拟器': ['emulator'],
    '启动器': ['launcher'],
    '桌面': ['launcher', 'desktop'],
    '壁纸': ['wallpaper'],
    '图标': ['icon'],
    '主题': ['theme'],
    '字体': ['font'],
    '键盘': ['keyboard'],
    '输入法': ['keyboard', 'input method', 'ime'],
    '日历': ['calendar'],
    '闹钟': ['alarm', 'clock'],
    '时钟': ['clock'],
    '计算器': ['calculator'],
    '二维码': ['qr code', 'qrcode'],
    '扫描': ['scanner', 'scan'],
    '云盘': ['cloud storage', 'drive'],
    '邮件': ['email', 'mail'],
    '聊天': ['chat', 'messaging'],
    '社交': ['social'],
    '购物': ['shopping'],
    '支付': ['payment'],
    '银行': ['banking', 'bank'],
    '股票': ['stock'],
    '健康': ['health', 'fitness'],
    '运动': ['fitness', 'workout'],
    '睡眠': ['sleep'],
    '饮食': ['food', 'diet'],
    '旅行': ['travel'],
    '酒店': ['hotel'],
    '机票': ['flight'],
    '外卖': ['food delivery'],
    '快递': ['package tracking', 'parcel'],
    '租房': ['rental'],
    '招聘': ['jobs'],
    '学习': ['learning', 'study'],
    '编程': ['programming', 'coding'],
    '开发': ['development', 'developer'],
    '框架': ['framework'],
    '数据库': ['database'],
    '服务器': ['server'],
    '客户端': ['client'],
    '插件': ['plugin', 'extension'],
    '扩展': ['extension', 'addon'],
    '终端': ['terminal'],
    '命令行': ['command line', 'cli'],
    '工具': ['tool', 'utility'],
    '工具箱': ['toolbox', 'utilities'],
    '系统': ['system'],
    'root': ['root'],
    '刷机': ['flashing', 'rom'],
    '应用商店': ['app store', 'store'],
    '商店': ['store'],
    '更新': ['update', 'updater'],
    '安装': ['installer', 'install'],
    '卸载': ['uninstaller'],
    '权限': ['permission'],
    '通知': ['notification'],
    '剪贴板': ['clipboard'],
    '手电筒': ['flashlight', 'torch'],
    '指南针': ['compass'],
    '记账': ['expense tracker', 'accounting'],
    '待办': ['todo', 'tasks'],
    '任务': ['task', 'todo'],
    '提醒': ['reminder'],
    '日记': ['diary', 'journal'],
    '绘画': ['drawing', 'paint'],
    '修图': ['photo editor', 'image editor'],
    '剪辑': ['video editor'],
    '直播': ['live streaming'],
    '短视频': ['short video'],
    '播客': ['podcast'],
    '电台': ['radio'],
    '新闻': ['news'],
    '资讯': ['news'],
    '搜索': ['search'],
    '引擎': ['engine'],
    '人工智能': ['ai', 'artificial intelligence'],
    '聊天机器人': ['chatbot'],
    '语音': ['voice', 'speech'],
    '识别': ['recognition', 'ocr'],
    '加密': ['encryption', 'crypto'],
    '解密': ['decryption'],
    '压缩': ['compress', 'zip', 'archive'],
    '解压': ['extract', 'unzip', 'archive'],
    '远程': ['remote'],
    '投屏': ['screen mirroring', 'cast'],
    '局域网': ['lan', 'local network'],
    '热点': ['hotspot', 'tethering'],
    '流量': ['data usage', 'traffic'],
    '电池': ['battery'],
    '省电': ['battery saver'],
    '手表': ['watch', 'wear os'],
    '手环': ['fitness band'],
    '电视': ['tv', 'android tv'],
    '盒子': ['tv box'],
    '开源': ['open source'],
    '免费': ['free'],
    '无广告': ['ad free', 'no ads'],
    '去广告': ['ad blocker', 'adblock'],
    '拦截': ['blocker'],
    '隐私': ['privacy'],
    '安全': ['security'],
    '文件管理': ['file manager', 'file explorer'],
    '资源管理器': ['file manager', 'file explorer'],
    '文件浏览器': ['file browser', 'file explorer'],
    '文件传输': ['file transfer', 'file sharing'],
    '音乐播放器': ['music player', 'audio player'],
    '视频播放器': ['video player', 'media player'],
    '图片查看器': ['image viewer', 'gallery'],
    '看图': ['image viewer', 'gallery'],
    '记事本': ['notepad', 'notes'],
    '备忘录': ['memo', 'notes'],
    '天气预报': ['weather forecast', 'weather'],
    '下载工具': ['downloader', 'download manager'],
    '下载管理': ['download manager', 'downloader'],
    '应用市场': ['app store', 'app market'],
    '密码管理': ['password manager'],
    '流量监控': ['data usage', 'network monitor'],
    '屏幕录制': ['screen recorder'],
    '录音机': ['voice recorder', 'recorder'],
    '阅读器': ['reader', 'ebook reader'],
    '电子阅读': ['ebook reader', 'reader'],
    '漫画阅读': ['manga reader', 'comic reader'],
    '邮件客户端': ['email client', 'mail'],
    '聊天软件': ['chat', 'messaging'],
    '地图导航': ['maps', 'navigation'],
    '健康管理': ['health', 'fitness tracker'],
    '运动记录': ['fitness tracker', 'workout'],
    '睡眠监测': ['sleep tracker', 'sleep'],
    '记账软件': ['expense tracker', 'accounting'],
    '待办事项': ['todo', 'tasks'],
    '二维码扫描': ['qr scanner', 'barcode scanner'],
    '云存储': ['cloud storage'],
    '远程控制': ['remote control', 'remote desktop'],
    '投屏软件': ['screen mirroring', 'cast'],
    '剪贴板管理': ['clipboard manager'],
    '通知管理': ['notification manager'],
    '权限管理': ['permission manager', 'app ops'],
    '系统工具': ['system tools', 'utilities'],
    '优化': ['optimizer', 'cleaner'],
    '加速': ['booster', 'optimizer'],
    '杀毒软件': ['antivirus'],
    '代理工具': ['proxy'],
    '翻译软件': ['translator', 'translate'],
    '桌面启动器': ['launcher'],
    '壁纸软件': ['wallpaper'],
    '图标包': ['icon pack'],
    '主题美化': ['theme', 'customization'],
    '字体管理': ['font manager', 'fonts'],
    '日历日程': ['calendar', 'schedule'],
    '闹钟提醒': ['alarm', 'reminder'],
    '绘画软件': ['drawing', 'paint'],
    '修图软件': ['photo editor'],
    '视频剪辑': ['video editor'],
    '直播软件': ['live streaming'],
    '播客播放器': ['podcast player', 'podcast'],
    '新闻资讯': ['news'],
    '搜索引擎': ['search engine', 'search'],
    '人工智能助手': ['ai assistant', 'chatbot'],
    '语音识别': ['speech recognition', 'voice'],
    '文字识别': ['ocr', 'text recognition'],
    '压缩解压': ['archive', 'zip'],
    '备份恢复': ['backup', 'restore'],
    '同步工具': ['sync'],
    '任务管理': ['task manager', 'todo'],
    '项目管理': ['project management'],
    '代码编辑器': ['code editor', 'editor'],
    '终端模拟器': ['terminal emulator', 'terminal'],
    '数据库管理': ['database manager', 'database'],
    '服务器管理': ['server manager', 'server'],
    '插件管理': ['plugin manager'],
    '游戏模拟器': ['emulator'],
    '手表应用': ['wear os', 'watch'],
    '电视应用': ['android tv', 'tv'],
    '安卓': ['android'],
    '手机': ['android', 'phone'],
    '软件': ['app', 'android app'],
    '应用': ['app', 'android app'],
  };
}
