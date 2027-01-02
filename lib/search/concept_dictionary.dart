// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 多语言概念词典：母语词 → 概念 → 英文关键词 + GitHub topic。
/// 任意母语搜外语应用的地基（全球多语言），不依赖在线翻译；
/// 长尾词仍走在线翻译兜底。纯数据+纯函数，可单测。
library;

/// 一个概念：英文关键词（召回路）、topic（限定符路）、各母语词。
class SearchConcept {
  const SearchConcept(this.keywords, this.topics, this.native);
  final List<String> keywords;
  final List<String> topics;

  /// 母语词表（中/日/韩/俄/阿/西/法/德/葡/印地等混排，
  /// 匹配按归一化子串，不分语种查表）。
  final List<String> native;
}

const searchConcepts = <SearchConcept>[
  SearchConcept(
    ['file manager', 'file explorer'],
    ['file-manager', 'file-explorer'],
    [
      '文件管理器',
      'ファイルマネージャー',
      '파일 관리자',
      'файловый менеджер',
      'مدير الملفات',
      'gestor de archivos',
      'gestionnaire de fichiers',
      'dateimanager',
      'gerenciador de arquivos',
      'फ़ाइल प्रबंधक',
    ],
  ),
  SearchConcept(['browser', 'web browser'], ['browser', 'web-browser'], [
    '浏览器',
    'ブラウザ',
    '브라우저',
    'браузер',
    'متصفح',
    'navegador',
    'navigateur',
    'browser',
    'navegador',
    'ब्राउज़र',
  ]),
  SearchConcept(
    ['music player', 'audio player'],
    ['music-player', 'audio-player'],
    [
      '音乐播放器',
      '音楽プレーヤー',
      '음악 플레이어',
      'музыкальный плеер',
      'مشغل الموسيقى',
      'reproductor de música',
      'lecteur de musique',
      'musikplayer',
      'reprodutor de música',
      'संगीत प्लेयर',
    ],
  ),
  SearchConcept(
    ['video player', 'media player'],
    ['video-player', 'media-player'],
    [
      '视频播放器',
      '動画プレーヤー',
      '동영상 플레이어',
      'видеоплеер',
      'مشغل فيديو',
      'reproductor de video',
      'lecteur vidéo',
      'videoplayer',
      'reprodutor de vídeo',
      'वीडियो प्लेयर',
    ],
  ),
  SearchConcept(
    ['downloader', 'download manager'],
    ['downloader', 'download-manager'],
    [
      '下载器',
      'ダウンローダー',
      '다운로더',
      'загрузчик',
      'مدير التنزيل',
      'descargador',
      'téléchargeur',
      'downloader',
      'baixador',
      'डाउनलोडर',
    ],
  ),
  SearchConcept(['notes', 'note taking'], ['notes', 'note-taking'], [
    '笔记',
    'メモ',
    '메모',
    'заметки',
    'ملاحظات',
    'notas',
    'notes',
    'notizen',
    'notas',
    'नोट्स',
  ]),
  SearchConcept(['password manager'], ['password-manager'], [
    '密码管理器',
    'パスワードマネージャー',
    '비밀번호 관리자',
    'менеджер паролей',
    'مدير كلمات المرور',
    'gestor de contraseñas',
    'gestionnaire de mots de passe',
    'passwortmanager',
    'gerenciador de senhas',
    'पासवर्ड प्रबंधक',
  ]),
  SearchConcept(['gallery', 'photo gallery'], ['gallery', 'photo-gallery'], [
    '相册',
    'ギャラリー',
    '갤러리',
    'галерея',
    'المعرض',
    'galería',
    'galerie',
    'galerie',
    'galeria',
    'गैलरी',
  ]),
  SearchConcept(['camera'], ['camera'], [
    '相机',
    'カメラ',
    '카메라',
    'камера',
    'كاميرا',
    'cámara',
    'appareil photo',
    'kamera',
    'câmera',
    'कैमरा',
  ]),
  SearchConcept(['weather'], ['weather'], [
    '天气',
    '天気',
    '날씨',
    'погода',
    'الطقس',
    'clima',
    'météo',
    'wetter',
    'clima',
    'मौसम',
  ]),
  SearchConcept(['maps', 'navigation'], ['maps', 'navigation'], [
    '地图导航',
    '地図',
    '지도',
    'карты',
    'خرائط',
    'mapas',
    'cartes',
    'karten',
    'mapas',
    'मानचित्र',
  ]),
  SearchConcept(['translator', 'translation'], ['translator', 'translation'], [
    '翻译',
    '翻訳',
    '번역',
    'переводчик',
    'مترجم',
    'traductor',
    'traducteur',
    'übersetzer',
    'tradutor',
    'अनुवादक',
  ]),
  SearchConcept(['chat', 'messaging'], ['chat', 'messaging'], [
    '聊天',
    'チャット',
    '채팅',
    'чат',
    'دردشة',
    'chat',
    'messagerie',
    'chat',
    'bate-papo',
    'चैट',
  ]),
  SearchConcept(['email client', 'mail'], ['email', 'mail-client'], [
    '邮件',
    'メール',
    '이메일',
    'почта',
    'بريد',
    'correo',
    'courriel',
    'e-mail',
    'e-mail',
    'ईमेल',
  ]),
  SearchConcept(['calendar'], ['calendar'], [
    '日历',
    'カレンダー',
    '달력',
    'календарь',
    'تقويم',
    'calendario',
    'calendrier',
    'kalender',
    'calendário',
    'कैलेंडर',
  ]),
  SearchConcept(['keyboard', 'input method'], ['keyboard', 'ime'], [
    '输入法键盘',
    'キーボード',
    '키보드',
    'клавиатура',
    'لوحة المفاتيح',
    'teclado',
    'clavier',
    'tastatur',
    'teclado',
    'कीबोर्ड',
  ]),
  SearchConcept(['launcher'], ['launcher', 'android-launcher'], [
    '启动器桌面',
    'ランチャー',
    '런처',
    'лаунчер',
    'مشغل',
    'lanzador',
    'lanceur',
    'launcher',
    'iniciador',
    'लॉन्चर',
  ]),
  SearchConcept(['wallpaper'], ['wallpaper'], [
    '壁纸',
    '壁紙',
    '배경화면',
    'обои',
    'خلفية',
    'fondo de pantalla',
    'fond d’écran',
    'hintergrundbild',
    'papel de parede',
    'वॉलपेपर',
  ]),
  SearchConcept(['backup', 'sync'], ['backup', 'sync'], [
    '备份同步',
    'バックアップ',
    '백업',
    'резервное копирование',
    'نسخ احتياطي',
    'copia de seguridad',
    'sauvegarde',
    'sicherung',
    'backup',
    'बैकअप',
  ]),
  SearchConcept(['proxy', 'vpn'], ['proxy', 'vpn'], [
    '代理',
    'プロキシ',
    '프록시',
    'прокси',
    'وكيل',
    'proxy',
    'proxy',
    'proxy',
    'proxy',
    'प्रॉक्सी',
  ]),
  SearchConcept(['firewall'], ['firewall'], [
    '防火墙',
    'ファイアウォール',
    '방화벽',
    'межсетевой экран',
    'جدار حماية',
    'cortafuegos',
    'pare-feu',
    'firewall',
    'firewall',
    'फ़ायरवॉल',
  ]),
  SearchConcept(['ebook reader', 'epub reader'], ['ebook-reader', 'epub'], [
    '电子书阅读',
    '電子書籍',
    '전자책',
    'электронная книга',
    'كتاب إلكتروني',
    'libro electrónico',
    'livre numérique',
    'e-book',
    'ebook',
    'ईबुक',
  ]),
  SearchConcept(
    ['manga reader', 'comic reader'],
    ['manga-reader', 'comic-reader'],
    [
      '漫画阅读',
      '漫画',
      '만화',
      'манга',
      'مانجا',
      'manga',
      'manga',
      'manga',
      'mangá',
      'मांगा',
    ],
  ),
  SearchConcept(['podcast player'], ['podcast', 'podcast-player'], [
    '播客',
    'ポッドキャスト',
    '팟캐스트',
    'подкаст',
    'بودكاست',
    'podcast',
    'podcast',
    'podcast',
    'podcast',
    'पॉडकास्ट',
  ]),
  SearchConcept(['rss reader', 'feed reader'], ['rss-reader', 'feed-reader'], [
    'rss阅读',
    'フィードリーダー',
    '피드 리더',
    'rss читалка',
    'قارئ rss',
    'lector rss',
    'lecteur rss',
    'rss-reader',
    'leitor rss',
    'rss रीडर',
  ]),
  SearchConcept(['screen recorder'], ['screen-recorder'], [
    '录屏',
    '画面録画',
    '화면 녹화',
    'запись экрана',
    'تسجيل الشاشة',
    'grabador de pantalla',
    'enregistreur d’écran',
    'bildschirmaufnahme',
    'gravador de tela',
    'स्क्रीन रिकॉर्डर',
  ]),
  SearchConcept(['screenshot'], ['screenshot'], [
    '截图',
    'スクリーンショット',
    '스크린샷',
    'скриншот',
    'لقطة شاشة',
    'captura de pantalla',
    'capture d’écran',
    'screenshot',
    'captura de tela',
    'स्क्रीनशॉट',
  ]),
  SearchConcept(['terminal', 'console'], ['terminal', 'terminal-emulator'], [
    '终端',
    'ターミナル',
    '터미널',
    'терминал',
    'طرفية',
    'terminal',
    'terminal',
    'terminal',
    'terminal',
    'टर्मिनल',
  ]),
  SearchConcept(
    ['code editor', 'text editor'],
    ['code-editor', 'text-editor'],
    [
      '代码编辑器',
      'コードエディタ',
      '코드 편집기',
      'редактор кода',
      'محرر أكواد',
      'editor de código',
      'éditeur de code',
      'code-editor',
      'editor de código',
      'कोड संपादक',
    ],
  ),
  SearchConcept(['calculator'], ['calculator'], [
    '计算器',
    '電卓',
    '계산기',
    'калькулятор',
    'آلة حاسبة',
    'calculadora',
    'calculatrice',
    'rechner',
    'calculadora',
    'कैलकुलेटर',
  ]),
  SearchConcept(
    ['qr code scanner', 'barcode scanner'],
    ['qr-code', 'barcode-scanner'],
    [
      '二维码扫描',
      'qrコード',
      'qr 스캐너',
      'сканер qr',
      'ماسح qr',
      'escáner qr',
      'scanner qr',
      'qr-scanner',
      'scanner qr',
      'qr स्कैनर',
    ],
  ),
  SearchConcept(['fitness tracker', 'workout'], ['fitness', 'workout'], [
    '健身运动',
    'フィットネス',
    '피트니스',
    'фитнес',
    'لياقة',
    'fitness',
    'fitness',
    'fitness',
    'fitness',
    'फिटनेस',
  ]),
  SearchConcept(['budget', 'expense tracker'], ['budget', 'expense-tracker'], [
    '记账预算',
    '家計簿',
    '가계부',
    'бюджет',
    'ميزانية',
    'presupuesto',
    'budget',
    'haushaltsbuch',
    'orçamento',
    'बजट',
  ]),
  SearchConcept(['todo', 'task manager'], ['todo', 'task-manager'], [
    '待办任务',
    'タスク管理',
    '할 일',
    'задачи',
    'مهام',
    'tareas',
    'tâches',
    'aufgaben',
    'tarefas',
    'कार्य',
  ]),
  SearchConcept(['clock', 'alarm'], ['clock', 'alarm'], [
    '闹钟时钟',
    '時計',
    '시계',
    'часы',
    'ساعة',
    'reloj',
    'horloge',
    'uhr',
    'relógio',
    'घड़ी',
  ]),
  SearchConcept(['voice recorder'], ['voice-recorder', 'audio-recorder'], [
    '录音',
    'ボイスレコーダー',
    '음성 녹음',
    'диктофон',
    'مسجل صوت',
    'grabadora',
    'dictaphone',
    'diktiergerät',
    'gravador de voz',
    'वॉयस रिकॉर्डर',
  ]),
  SearchConcept(['pdf reader', 'pdf viewer'], ['pdf-reader', 'pdf-viewer'], [
    'pdf阅读',
    'pdfリーダー',
    'pdf 리더',
    'pdf читалка',
    'قارئ pdf',
    'lector pdf',
    'lecteur pdf',
    'pdf-reader',
    'leitor pdf',
    'pdf रीडर',
  ]),
  SearchConcept(['app store', 'fdroid client'], ['app-store', 'fdroid'], [
    '应用商店',
    'アプリストア',
    '앱 스토어',
    'магазин приложений',
    'متجر تطبيقات',
    'tienda de aplicaciones',
    'magasin d’applications',
    'app-store',
    'loja de aplicativos',
    'ऐप स्टोर',
  ]),
  SearchConcept(['ad blocker'], ['ad-blocker', 'adblock'], [
    '广告拦截',
    '広告ブロッカー',
    '광고 차단',
    'блокировщик рекламы',
    'حاجب إعلانات',
    'bloqueador de anuncios',
    'bloqueur de publicités',
    'werbeblocker',
    'bloqueador de anúncios',
    'विज्ञापन अवरोधक',
  ]),
  SearchConcept(['two factor', 'authenticator'], ['authenticator', '2fa'], [
    '两步验证',
    '二要素認証',
    '2단계 인증',
    'двухфакторная',
    'مصادقة ثنائية',
    'autenticador',
    'authentificateur',
    'authenticator',
    'autenticador',
    'प्रमाणक',
  ]),
  SearchConcept(['smart home'], ['smart-home', 'home-automation'], [
    '智能家居',
    'スマートホーム',
    '스마트홈',
    'умный дом',
    'منزل ذكي',
    'hogar inteligente',
    'maison connectée',
    'smart home',
    'casa inteligente',
    'स्मार्ट होम',
  ]),
  SearchConcept(['emulator'], ['emulator'], [
    '模拟器',
    'エミュレータ',
    '에뮬레이터',
    'эмулятор',
    'محاكي',
    'emulador',
    'émulateur',
    'emulator',
    'emulador',
    'एमुलेटर',
  ]),
  SearchConcept(['game'], ['game', 'android-game'], [
    '游戏',
    'ゲーム',
    '게임',
    'игра',
    'لعبة',
    'juego',
    'jeu',
    'spiel',
    'jogo',
    'खेल',
  ]),
  SearchConcept(
    ['photo editor', 'image editor'],
    ['photo-editor', 'image-editor'],
    [
      '修图图片编辑',
      '写真編集',
      '사진 편집',
      'фоторедактор',
      'محرر صور',
      'editor de fotos',
      'éditeur photo',
      'fotoeditor',
      'editor de fotos',
      'फोटो संपादक',
    ],
  ),
  SearchConcept(
    ['video downloader'],
    ['video-downloader', 'youtube-downloader'],
    [
      '视频下载',
      '動画ダウンローダー',
      '동영상 다운로더',
      'загрузчик видео',
      'منزل فيديو',
      'descargador de video',
      'téléchargeur vidéo',
      'video-downloader',
      'baixador de vídeo',
      'वीडियो डाउनलोडर',
    ],
  ),
  SearchConcept(['offline maps'], ['offline-maps', 'openstreetmap'], [
    '离线地图',
    'オフラインマップ',
    '오프라인 지도',
    'офлайн карты',
    'خرائط دون اتصال',
    'mapas sin conexión',
    'cartes hors ligne',
    'offline-karten',
    'mapas offline',
    'ऑफ़लाइन मानचित्र',
  ]),
];

final _foldRe = RegExp(r'[àáâãäåāăąǎȁȃạảấầẩẫậắằẳẵặ]');
String foldDiacritics(String s) {
  var out = s.toLowerCase();
  const map = {
    'à': 'a',
    'á': 'a',
    'â': 'a',
    'ã': 'a',
    'ä': 'a',
    'å': 'a',
    'ā': 'a',
    'ă': 'a',
    'ą': 'a',
    'ǎ': 'a',
    'è': 'e',
    'é': 'e',
    'ê': 'e',
    'ë': 'e',
    'ē': 'e',
    'ĕ': 'e',
    'ė': 'e',
    'ę': 'e',
    'ě': 'e',
    'ì': 'i',
    'í': 'i',
    'î': 'i',
    'ï': 'i',
    'ĩ': 'i',
    'ī': 'i',
    'ĭ': 'i',
    'į': 'i',
    'ı': 'i',
    'ò': 'o',
    'ó': 'o',
    'ô': 'o',
    'õ': 'o',
    'ö': 'o',
    'ø': 'o',
    'ō': 'o',
    'ŏ': 'o',
    'ő': 'o',
    'ù': 'u',
    'ú': 'u',
    'û': 'u',
    'ü': 'u',
    'ũ': 'u',
    'ū': 'u',
    'ŭ': 'u',
    'ů': 'u',
    'ű': 'u',
    'ų': 'u',
    'ý': 'y',
    'ÿ': 'y',
    'ñ': 'n',
    'ç': 'c',
    'ć': 'c',
    'č': 'c',
    'ş': 's',
    'š': 's',
    'ś': 's',
    'ğ': 'g',
    'ł': 'l',
    'đ': 'd',
    'ð': 'd',
    'þ': 'th',
    'ß': 'ss',
    'æ': 'ae',
    'œ': 'oe',
    'ŕ': 'r',
    'ř': 'r',
    'ź': 'z',
    'ż': 'z',
    'ž': 'z',
    'ń': 'n',
    'ň': 'n',
    'ť': 't',
    '’': "'",
    '‘': "'",
  };
  map.forEach((k, v) => out = out.replaceAll(k, v));
  return out.replaceAll(_foldRe, 'a');
}

/// 母语查询命中概念：返回英文关键词路 + topic 路（去重保序）。
List<List<String>>? _foldedNativesCache;
String? _conceptCacheQuery;
({List<String> keywords, List<String> topics})? _conceptCacheValue;

({List<String> keywords, List<String> topics}) conceptExpansion(String query) {
  final q = foldDiacritics(query.trim());
  if (q.isEmpty) return (keywords: const [], topics: const []);
  if (_conceptCacheQuery == q && _conceptCacheValue != null) {
    return _conceptCacheValue!;
  }
  // 母语词折叠形只算一次（旧实现每查询对全部母语词重跑
  // foldDiacritics 的数十次 replaceAll）。
  final folded = _foldedNativesCache ??= [
    for (final c in searchConcepts)
      [for (final n in c.native) foldDiacritics(n)],
  ];
  final keywords = <String>[];
  final topics = <String>[];
  final hits = <(int, SearchConcept)>[];
  for (var ci = 0; ci < searchConcepts.length; ci++) {
    final c = searchConcepts[ci];
    var best = 0;
    for (final nn in folded[ci]) {
      if (nn.length >= 2 && (q.contains(nn) || nn.contains(q))) {
        if (nn.length > best) best = nn.length;
      }
    }
    if (best > 0) hits.add((best, c));
  }
  hits.sort((a, b) => b.$1.compareTo(a.$1));
  for (final (_, c) in hits.take(3)) {
    for (final k in c.keywords) {
      if (!keywords.contains(k)) keywords.add(k);
    }
    for (final t in c.topics) {
      if (!topics.contains(t)) topics.add(t);
    }
  }
  final result = (keywords: keywords, topics: topics);
  _conceptCacheQuery = q;
  _conceptCacheValue = result;
  return result;
}

/// 多语种扩展召回（用户定版）：搜索词先经词库扩展近义词
/// （概念英文关键词），每个近义词再翻译成外语——概念的
/// 各母语词表即多语种译名（中/日/韩/俄/阿/西/法/德/
/// 葡/印地），全部离线内置、无登录无配置。每种语言都
/// 搜索并进结果融合去重（调用方 RRF）。排除原词本身，
/// 上限 14 防路数爆炸。
List<String> multilingualExpansion(String query) {
  final q = foldDiacritics(query.trim());
  if (q.isEmpty) return const [];
  final out = <String>[];
  for (final c in searchConcepts) {
    final hit = c.native.any((n) {
      final nn = foldDiacritics(n);
      return nn.length >= 2 && (q.contains(nn) || nn.contains(q));
    }) || c.keywords.any((k) => foldDiacritics(k) == q);
    if (!hit) continue;
    // 外语近义词：英文关键词的同义变体一并召回。
    const enSynonyms = {
      'player': 'playback',
      'manager': 'explorer',
      'browser': 'web browser',
      'downloader': 'download manager',
      'editor': 'studio',
      'viewer': 'reader',
      'recorder': 'capture',
      'converter': 'transcoder',
    };
    final synonymTerms = <String>[
      for (final k in c.keywords)
        for (final e in enSynonyms.entries)
          if (k.contains(e.key)) k.replaceAll(e.key, e.value),
    ];
    for (final term in [...c.keywords, ...synonymTerms, ...c.native]) {
      if (foldDiacritics(term) != q && !out.contains(term)) {
        out.add(term);
      }
    }
    if (out.length >= 14) break;
  }
  return out.take(14).toList();
}
