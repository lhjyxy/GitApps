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
/// 纯 Dart、无第三方依赖；在线实现由 App 侧用现有 HTTP 栈
/// 实现 [OnlineTranslator]。
library;

import 'dart:async';

import 'github_query_builder.dart' show SearchCancelToken;

/// 在线翻译 BYOK 接口。App 侧实现时须：只发往用户填的
/// [endpoint]、带超时、失败抛错由扩展器回退原词，绝不预置
/// 公共实例/Key；[cancelToken] 取消时 abort 底层请求。
abstract interface class OnlineTranslator {
  /// 把 [text] 译成英文（或 [targetLang]），返回译文。
  Future<String> translate(
    String text, {
    required String endpoint,
    required String apiKey,
    String targetLang = 'en',
    SearchCancelToken? cancelToken,
  });
}

/// 搜索词是否呈凭据形态（与 translate.dart 入口拦截同口径
/// 子集）：命中时在线扩展绝不外发，只用词典/原词。搜索词
/// 是用户输入，粘贴 token 误搜不能送到翻译服务。
bool searchTermsLookLikeCredential(String text) {
  final t = text.trim();
  if (t.isEmpty) return false;
  if (RegExp(
    r'\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{10,}'
    r'|\bgithub_pat_[A-Za-z0-9_]{10,}'
    r'|\b(?:Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}'
    r'|\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b',
    caseSensitive: false,
  ).hasMatch(t)) {
    return true;
  }
  if (RegExp(
    r'''(?:^|[\s"'{,;])(?:[A-Za-z0-9]+[_-])*(?:password|passwd|pwd|secret|token|api[_-]?key|private[_-]?key)(?:[_-][A-Za-z0-9]+)*["']?\s*[:=]\s*["']?[^\s"',;]{4,}''',
    caseSensitive: false,
  ).hasMatch(t)) {
    return true;
  }
  if (RegExp(r'(?:密码|口令|令牌|密钥|验证码|设备码)\s*[:：=]\s*\S{4,}').hasMatch(t)) {
    return true;
  }
  if (RegExp(r'^(?=.*\d)[A-Z0-9]{4}-[A-Z0-9]{4}$').hasMatch(t)) return true;
  return false;
}

/// 翻译搜索配置。默认全关；可 JSON 持久化（设置做实）。
class TranslationSearchConfig {
  /// 主开关，默认关。
  final bool enabled;

  /// 在线 BYOK 子开关，默认关；主开关关时一并失效。
  final bool onlineEnabled;

  /// 用户自填 endpoint（BYOK），未填为 null。
  final String? endpoint;

  /// 用户自填 Key（BYOK），只在内存/安全存储；未填为 null。
  /// 注意：不得写入日志/记忆/分享内容，toJson 不含此
  /// 字段（审计：明文 Key 不进设置 JSON/备份导出）。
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

  /// 持久化不含 apiKey（审计最小风险口径）：Key 只在
  /// 内存/安全存储，设置 JSON 与备份导出永不带明文。
  /// fromJson 兼容旧存档的 apiKey 字段读入内存，但
  /// 下一次 toJson 落盘即不再回写明文。
  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'onlineEnabled': onlineEnabled,
    'endpoint': endpoint,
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

class _ExpandCancelled implements Exception {
  const _ExpandCancelled();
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
  Future<ExpandedQuery> expand(
    List<String> terms, {
    SearchCancelToken? cancelToken,
  }) async {
    final dict = expandWithDictionary(terms);
    // 开关门控：主开关关不扩展不联网；在线子开关/endpoint/Key
    // 不齐不联网；凭据形态搜索词不外发；已取消不发起。
    if (!config.enabled || dict.expanded) return dict;
    if (!config.onlineActive || onlineTranslator == null) return dict;
    if (cancelToken?.isCancelled ?? false) return dict;
    final joined = terms.join(' ');
    if (searchTermsLookLikeCredential(joined)) return dict;
    try {
      final pending = onlineTranslator!.translate(
        joined,
        endpoint: config.endpoint!.trim(),
        apiKey: config.apiKey!.trim(),
        cancelToken: cancelToken,
      );
      // 取消/超时竞速：取消立即回退原词（底层请求由令牌
      // abort），迟到结果丢弃且吞掉其错误不 unhandled。
      final translated = await _raceCancelTimeout(pending, cancelToken);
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

  Future<String> _raceCancelTimeout(
    Future<String> pending,
    SearchCancelToken? cancelToken,
  ) {
    final completer = Completer<String>();
    final timer = Timer(onlineTimeout, () {
      if (!completer.isCompleted) {
        completer.completeError(
          TimeoutException('online translation', onlineTimeout),
        );
      }
    });
    cancelToken?.onCancel(() {
      if (!completer.isCompleted) {
        completer.completeError(const _ExpandCancelled());
      }
    });
    pending.then(
      (v) {
        timer.cancel();
        if (!completer.isCompleted) completer.complete(v);
      },
      onError: (Object e, StackTrace st) {
        timer.cancel();
        if (!completer.isCompleted) completer.completeError(e, st);
      },
    );
    return completer.future;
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
      // 最大匹配切分（借 jieba search 模式）：长词优先贪心
      // 切分，段按出现顺序拼组合短语路（视频下载器 →
      // video downloader），子词路随后；旧实现只捞子词
      // 首译、拼不出短语，召回偏散。
      final segments = <MapEntry<String, List<String>>>[];
      var rest = t;
      var guard = 0;
      while (rest.isNotEmpty && guard++ < 8) {
        MapEntry<String, List<String>>? best;
        var bestAt = -1;
        for (final entry in _sortedEntries) {
          if (entry.key.length < 2) continue;
          final at = rest.indexOf(entry.key);
          if (at < 0) continue;
          if (best == null ||
              at < bestAt ||
              (at == bestAt && entry.key.length > best.key.length)) {
            best = entry;
            bestAt = at;
          }
          if (bestAt == 0 && best.key.length == rest.length) break;
        }
        if (best == null) break;
        segments.add(best);
        rest = rest.substring(bestAt + best.key.length);
      }
      final hits = <String>[];
      if (segments.length >= 2) {
        final phrase = segments.map((e) => e.value.first).join(' ');
        hits.add(phrase);
      }
      for (final seg in segments) {
        for (final v in seg.value.take(2)) {
          if (!hits.contains(v)) hits.add(v);
        }
      }
      return hits.take(config.maxExpansionsPerTerm + 1).toList();
    }
    return const [];
  }

  static final List<MapEntry<String, List<String>>> _sortedEntries =
      _zhToEn.entries.toList()
        ..sort((a, b) => b.key.length.compareTo(a.key.length));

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
    '加速器': ['accelerator', 'proxy', 'vpn'],
    '梯子': ['proxy', 'vpn'],
    '科学上网': ['proxy', 'vpn'],
    '漫画浏览器': ['manga reader', 'comic reader'],
    '追番': ['anime', 'bangumi'],
    '动漫': ['anime'],
    '影视': ['video', 'movies', 'tv'],
    '电视直播': ['iptv', 'live tv'],
    '直播源': ['iptv'],
    '听书': ['audiobook', 'tts'],
    '有声书': ['audiobook'],
    '朗读': ['tts', 'text to speech'],
    '手账': ['journal', 'diary'],
    '习惯': ['habit tracker'],
    '打卡': ['habit tracker', 'check in'],
    '番茄钟': ['pomodoro', 'focus timer'],
    '专注': ['focus', 'pomodoro'],
    '倒计时': ['countdown', 'timer'],
    '秒表': ['stopwatch', 'timer'],
    '汇率': ['currency converter', 'exchange rate'],
    '单位换算': ['unit converter'],
    '尺子': ['ruler'],
    '水平仪': ['level', 'spirit level'],
    '测速': ['speed test'],
    '网速': ['speed test', 'network monitor'],
    '抓包': ['packet capture', 'mitm'],
    '调试': ['debug', 'developer tools'],
    '日志': ['log viewer', 'logcat'],
    '应用管理': ['app manager'],
    '冻结': ['app freezer', 'disable apps'],
    '冰箱': ['app freezer'],
    '自启动': ['autostart', 'boot'],
    '后台': ['background', 'battery'],
    '保活': ['keep alive', 'background'],
    '通知过滤': ['notification filter'],
    '短信': ['sms', 'messages'],
    '电话': ['phone', 'dialer'],
    '联系人': ['contacts'],
    '相册管理': ['gallery', 'photo manager'],
    '图片压缩': ['image compressor'],
    '视频压缩': ['video compressor'],
    '格式转换': ['converter'],
    '文件分享': ['file sharing', 'file transfer'],
    '局域网传输': ['lan transfer', 'file transfer'],
    '远程桌面': ['remote desktop'],
    '串流': ['streaming', 'remote play'],
    '游戏助手': ['game booster', 'game tools'],
    '连点器': ['auto clicker'],
    '自动点击': ['auto clicker'],
    '脚本': ['script', 'automation'],
    '自动化': ['automation'],
    '定时任务': ['scheduler', 'cron'],
    '双开': ['dual apps', 'clone'],
    '分身': ['dual apps', 'clone'],
    '隐藏应用': ['hide apps', 'app hider'],
    '应用锁': ['app lock'],
    '手势': ['gestures'],
    '悬浮窗': ['floating window', 'overlay'],
    '小组件': ['widget'],
    '锁屏': ['lock screen'],
    '息屏显示': ['always on display', 'aod'],
    '状态栏': ['status bar'],
    '导航栏': ['navigation bar'],
    '全面屏': ['fullscreen', 'gestures'],
    '护眼': ['eye care', 'blue light filter'],
    '夜间模式': ['dark mode', 'night mode'],
    '深色模式': ['dark mode'],
    '取色': ['color picker'],
    '调色板': ['color palette'],
    '二维码生成': ['qr code generator'],
    '条形码': ['barcode scanner'],
    '身份证': ['id card'],
    '证件照': ['id photo'],
    '抠图': ['background remover'],
    '去水印': ['watermark remover'],
    '字幕': ['subtitles'],
    '歌词': ['lyrics'],
    '节拍器': ['metronome'],
    '调音器': ['tuner'],
    '钢琴': ['piano'],
    '吉他': ['guitar'],
    '画板': ['drawing', 'sketch'],
    '白板': ['whiteboard'],
    '思维导图': ['mind map'],
    '流程图': ['flowchart', 'diagram'],
    '表格': ['spreadsheet'],
    '文档': ['documents', 'office'],
    '演示': ['presentation', 'slides'],
    '简历': ['resume', 'cv'],
    '翻译词典': ['dictionary', 'translator'],
    '背单词': ['vocabulary', 'flashcards'],
    '闪卡': ['flashcards', 'anki'],
    '课程表': ['timetable', 'schedule'],
    '成绩': ['grades'],
    '公交': ['bus', 'transit'],
    '地铁': ['metro', 'subway'],
    '打车': ['ride hailing', 'taxi'],
    '停车': ['parking'],
    '菜谱': ['recipes', 'cooking'],
    '购物清单': ['shopping list'],
    '库存': ['inventory'],
    '记账本': ['expense tracker', 'ledger'],
    '理财': ['finance', 'budget'],
    '预算': ['budget'],
    '体重': ['weight tracker'],
    '步数': ['step counter', 'pedometer'],
    '喝水': ['water reminder'],
    '吃药': ['medication reminder'],
    '经期': ['period tracker'],
    '怀孕': ['pregnancy'],
    '宠物': ['pets'],
    '植物': ['plants'],
    '钓鱼': ['fishing'],
    '跑步': ['running', 'fitness tracker'],
    '骑行': ['cycling'],
    '登山': ['hiking'],
    '露营': ['camping'],
    '星空': ['astronomy', 'stars'],
    '星座': ['constellation', 'astrology'],
    '黄历': ['calendar', 'almanac'],
    '老黄历': ['calendar'],
    '算命': ['fortune'],
    '抽奖': ['lottery', 'random picker'],
    '随机': ['random'],
    '骰子': ['dice'],
    '转盘': ['wheel spinner', 'random picker'],
    '两步验证': ['two factor authentication', 'totp', 'authenticator'],
    '双重验证': ['two factor authentication', 'totp'],
    '验证器': ['authenticator', 'totp'],
    '冥想': ['meditation', 'mindfulness'],
    '英语': ['english learning', 'vocabulary'],
    '考试': ['exam', 'quiz'],
    '财务': ['finance', 'accounting'],
    '加密货币': ['cryptocurrency', 'crypto wallet'],
    '钱包': ['wallet'],
    '智能家居': ['smart home', 'home assistant'],
    '电视盒子': ['android tv', 'tv box'],
    '车机': ['android auto', 'car'],
    '编辑': ['editor'],
    '录屏软件': ['screen recorder'],
    '截图软件': ['screenshot'],
    '广告拦截': ['ad blocker'],
    '充电': ['charging', 'battery'],
    '定位': ['gps', 'location'],
    '轨迹': ['gps tracker', 'track recorder'],
    '离线地图': ['offline maps'],
    '电子书阅读器': ['ebook reader'],
    '漫画阅读器': ['manga reader'],
    '图片编辑': ['photo editor', 'image editor'],
    '视频编辑': ['video editor'],
    '音频编辑': ['audio editor'],
    '扫描仪': ['document scanner'],
    '文档扫描': ['document scanner'],
    '习惯打卡': ['habit tracker'],
    '云同步': ['cloud sync', 'syncthing'],
    '数据备份': ['backup'],
    '应用备份': ['app backup'],
    '开发者工具': ['developer tools'],
    '网络工具': ['network tools'],
    '翻墙': ['proxy', 'vpn'],
    '节点': ['proxy', 'vpn'],
    '订阅转换': ['subscription converter'],
    '追剧': ['video', 'tv shows'],
    '新闻阅读': ['news reader', 'rss reader'],
    '订阅源': ['rss reader'],
    '即时通讯': ['messenger', 'chat'],
    '邮箱': ['email client'],
    '输入法键盘': ['keyboard', 'ime'],
    '健身': ['fitness', 'workout'],
    '减肥': ['weight loss', 'calorie tracker'],
    '卡路里': ['calorie tracker'],
    '股票行情': ['stock market'],
    '基金': ['fund', 'investment'],
    '发票': ['invoice'],
    '合同': ['contract'],
    '签名': ['signature', 'pdf sign'],
    '电子签名': ['signature'],
    '压缩包': ['archive', 'zip'],
    '种子下载': ['torrent client'],
    '磁力': ['torrent', 'magnet'],
    '网盘': ['cloud storage', 'webdav'],
    '文件同步': ['file sync', 'syncthing'],
    '共享': ['sharing'],
    '打印': ['printing'],
    '蓝牙': ['bluetooth'],
    '红外遥控': ['remote control', 'ir blaster'],
    '遥控器': ['remote control'],
    '智能电视': ['android tv'],
    '儿童': ['kids'],
    '老人': ['elderly', 'senior'],
    '无障碍': ['accessibility'],
    '放大镜': ['magnifier'],
    '水平测量': ['level'],
    '噪音测量': ['sound meter', 'decibel meter'],
    '分贝': ['decibel meter'],
    '光线': ['light meter'],
    '金属探测': ['metal detector'],
    '心率': ['heart rate'],
    '血压': ['blood pressure'],
    '血糖': ['blood sugar', 'glucose'],
    '用药提醒': ['medication reminder'],
    '喝水提醒': ['water reminder'],
    '久坐提醒': ['break reminder'],
    '护眼模式': ['eye care'],
    '阅读模式': ['reader mode'],
    '夜间': ['night mode'],
    '勿扰': ['do not disturb'],
    '专注模式': ['focus mode'],
    '自律': ['self discipline', 'focus'],
    '时间管理': ['time management', 'pomodoro'],
    '团队协作': ['collaboration'],
    '会议': ['meeting', 'video conference'],
    '视频会议': ['video conference'],
    '屏幕共享': ['screen sharing'],
    '白噪音': ['white noise'],
    '助眠': ['sleep sounds', 'white noise'],
    '雨声': ['rain sounds', 'white noise'],
    '催眠': ['sleep sounds'],
    '禅定': ['meditation'],
    '瑜伽': ['yoga'],
    '太极': ['tai chi'],
    '广场舞': ['dance'],
    '棋牌': ['board games', 'card games'],
    '象棋': ['chinese chess', 'xiangqi'],
    '围棋': ['go game', 'weiqi'],
    '五子棋': ['gomoku'],
    '斗地主': ['card game'],
    '麻将': ['mahjong'],
    '扑克': ['poker', 'card game'],
    '数独': ['sudoku'],
    '拼图': ['puzzle', 'jigsaw'],
    '涂色': ['coloring book'],
    '儿童画板': ['drawing for kids'],
    '识字': ['chinese learning', 'literacy'],
    '拼音': ['pinyin'],
    '汉字': ['chinese characters'],
    '成语': ['chinese idioms'],
    '诗词': ['poetry'],
    '古诗': ['poetry'],
    '唐诗': ['poetry'],
    '小说阅读': ['novel reader', 'ebook reader'],
    '网文': ['novel reader'],
    '听小说': ['audiobook', 'text to speech'],
    '语音合成': ['text to speech', 'tts'],
    '语音转文字': ['speech to text', 'transcription'],
    '文字转语音': ['text to speech', 'tts'],
    '会议纪要': ['transcription', 'meeting notes'],
    '录音转文字': ['transcription', 'speech to text'],
    '图片转文字': ['ocr'],
    '拍照翻译': ['camera translator', 'ocr translator'],
    '屏幕翻译': ['screen translator'],
    '划词翻译': ['translator'],
    '词典软件': ['dictionary'],
    '英汉词典': ['english chinese dictionary'],
    '离线翻译': ['offline translator'],
    '大模型': ['llm', 'ai chat'],
    '智能助手': ['ai assistant'],
    '绘画生成': ['ai image generator'],
    '图片生成': ['image generator', 'stable diffusion'],
    '照片修复': ['photo restoration'],
    '老照片修复': ['photo restoration'],
    '人像': ['portrait'],
    '美颜': ['beauty camera'],
    '滤镜': ['photo filters'],
    '拼图软件': ['photo collage'],
    '长图拼接': ['screenshot stitching', 'long screenshot'],
    '滚动截图': ['scrolling screenshot'],
    '录屏工具': ['screen recorder'],
    '直播推流': ['live streaming', 'rtmp'],
    '推流': ['streaming', 'rtmp'],
    '虚拟摄像头': ['virtual camera'],
    '变声器': ['voice changer'],
    '音频剪辑': ['audio editor'],
    '铃声制作': ['ringtone maker'],
    '铃声': ['ringtone'],
    '闹钟软件': ['alarm clock'],
    '日历软件': ['calendar'],
    '万年历': ['calendar'],
    '倒数日': ['countdown', 'days counter'],
    '纪念日': ['anniversary', 'countdown'],
    '生日提醒': ['birthday reminder'],
    '快递查询': ['package tracking'],
    '查快递': ['package tracking'],
    '航班': ['flight tracker'],
    '火车票': ['train'],
    '高铁': ['train'],
    '公交查询': ['transit', 'bus'],
    '地铁查询': ['metro', 'transit'],
    '停车缴费': ['parking'],
    '加油': ['fuel tracker'],
    '油耗': ['fuel consumption'],
    '违章查询': ['traffic'],
    '驾考': ['driving test'],
    '科目一': ['driving test'],
    '学车': ['driving test'],
    '找房': ['real estate'],
    '二手': ['second hand', 'marketplace'],
    '闲置': ['marketplace'],
    '团购': ['group buying'],
    '优惠券': ['coupons'],
    '比价': ['price comparison'],
    '查价': ['price comparison'],
    '记分': ['score keeper'],
    '抽签': ['random picker'],
    '决定': ['decision maker', 'random picker'],
    '吃什么': ['random picker', 'recipes'],
    '随机数': ['random number'],
    '密码生成': ['password generator'],
    '随机密码': ['password generator'],
    '文件加密': ['file encryption'],
    '保险箱': ['vault', 'secure storage'],
    '私密相册': ['private gallery', 'vault'],
    '隐藏文件': ['hide files', 'vault'],
    '应用隐藏': ['hide apps'],
    '访客模式': ['guest mode'],
    '儿童锁': ['parental control'],
    '家长控制': ['parental control'],
    '防沉迷': ['parental control', 'screen time'],
    '屏幕时间': ['screen time'],
    '使用时长': ['screen time', 'app usage'],
    '应用统计': ['app usage'],
    '数字健康': ['digital wellbeing', 'screen time'],
    '戒手机': ['digital detox', 'focus'],
    '番茄工作法': ['pomodoro'],
  };
}
