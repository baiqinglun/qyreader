/// TTS 播放控制器：**全局单例**（Riverpod keepAlive），句级朗读 → 高亮 →
/// 自动翻页/续章 → 定时停止，退出阅读页后继续朗读。
///
/// flutter_tts 的完成/取消回调是全局的（无 utterance id），用「代次」
/// 令牌丢弃过期回调：每次 stop/pause 递增代次，旧播报的迟到回调不再
/// 推进队列。
///
/// 与阅读页的关系（v2.52.0 起）：控制器自己持有整本书的章节表（start 时
/// 由阅读页传入 `NativeChapter` 列表），切句、切章、高亮都不依赖阅读页；
/// 阅读页通过 [bindReader] 绑定「跳转执行器」（高亮句不在当前页时翻页），
/// 退出后解绑——朗读照常继续（高亮/翻页自然失效），回到书籍重新绑定。
/// 背景音乐跟随朗读起停也在这里协调（[_syncBgm]），与阅读页无关。
///
/// 不断播（v3.13.0）：一句播报被取消 / 出错不再直接判死。真机上「听书总是
/// 断开」有三个来源，分别对应下面的机制——
/// 1. 跳句时**旧句迟到的取消事件误杀新句**（flutter_tts 把引擎的 onStop
///    一律转成 `speak.onCancel`，且经主线程 Handler 延后投递，一定晚于
///    `stop()` 的返回值）：[_stopSpeech] 先等旧句的回执回来再发新句，
///    等不到就留下标记让 [_cancelUtterance] 丢弃那条迟到的取消。
/// 2. 引擎被系统回收 / 焦点被抢 / 网络抖动：[_runLoop] 原样重试同一句，
///    重试前重新初始化引擎（[_resetEngine]），连续失败才报错停下。
/// 3. 熄屏 / 切后台后进程被冻结：朗读期间挂前台服务 + 唤醒锁（`TtsKeepAlive`）。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../language_detect.dart';
import '../native/native_chapter_source.dart';
import '../native/native_tts_surface.dart' show splitSentences, TtsHighlight;
import 'audio_library.dart';
import 'bgm_player.dart';
import 'mimo_tts_client.dart';
import 'mimo_voice_player.dart';
import 'tts_keepalive.dart';
import 'tts_settings.dart';
import 'volcengine_tts_client.dart';

export '../native/native_tts_surface.dart' show TtsHighlight;
export 'volcengine_tts_client.dart'
    show kVolcengineTtsEngine, isVolcengineEngine;

part 'tts_playback.g.dart';

/// 小米 MiMo 云端引擎的伪引擎 id（存进 `TtsSettings.engine`；系统引擎存
/// Android 包名，云端引擎是这个保留值）。
const String kMimoTtsEngine = 'cloud.xiaomi.mimo';

/// 火山引擎（豆包语音）预置音色。
const List<TtsVoice> kVolcengineVoices = <TtsVoice>[
  TtsVoice(
    name: 'zh_female_qingxinnvsheng_mars_bigtts',
    locale: '中文',
    tags: <String>['女声', '大模型'],
  ),
  TtsVoice(
    name: 'zh_female_shuangkuaisisi_mars_bigtts',
    locale: '中文',
    tags: <String>['女声', '大模型'],
  ),
  TtsVoice(
    name: 'zh_female_cancan_mars_bigtts',
    locale: '中文',
    tags: <String>['女声', '大模型'],
  ),
  TtsVoice(
    name: 'zh_male_wennuanahu_mars_bigtts',
    locale: '中文',
    tags: <String>['男声', '大模型'],
  ),
  TtsVoice(
    name: 'zh_male_shaonianzixin_mars_bigtts',
    locale: '中文',
    tags: <String>['男声', '大模型'],
  ),
  TtsVoice(
    name: 'BV001_streaming',
    locale: '中文',
    tags: <String>['女声', '通用'],
  ),
  TtsVoice(
    name: 'BV002_streaming',
    locale: '中文',
    tags: <String>['男声', '通用'],
  ),
  TtsVoice(
    name: 'BV700_V2_streaming',
    locale: '中文',
    tags: <String>['女声', '灿灿'],
  ),
  TtsVoice(
    name: 'BV504_streaming',
    locale: '英文',
    tags: <String>['男声', '英文'],
  ),
];

/// MiMo 预置音色（官方文档列表；locale 列只用于展示，不参与 setVoice）。
const List<TtsVoice> kMimoVoices = <TtsVoice>[
  TtsVoice(name: 'mimo_default', locale: '中文', tags: <String>['默认', '中文']),
  TtsVoice(name: '冰糖', locale: '中文', tags: <String>['女声', '中文']),
  TtsVoice(name: '茉莉', locale: '中文', tags: <String>['女声', '中文']),
  TtsVoice(name: '苏打', locale: '中文', tags: <String>['男声', '中文']),
  TtsVoice(name: '白桦', locale: '中文', tags: <String>['男声', '中文']),
  TtsVoice(name: 'Mia', locale: '英文', tags: <String>['女声', '英文']),
  TtsVoice(name: 'Chloe', locale: '英文', tags: <String>['女声', '英文']),
  TtsVoice(name: 'Milo', locale: '英文', tags: <String>['男声', '英文']),
  TtsVoice(name: 'Dean', locale: '英文', tags: <String>['男声', '英文']),
];

/// 当前设置是否选中了 MiMo 云端引擎。
bool isMimoEngine(String? engine) => engine == kMimoTtsEngine;

/// 当前设置是否选中了任一云端引擎（MiMo / 火山引擎）。
bool isCloudTtsEngine(String? engine) =>
    isMimoEngine(engine) || isVolcengineEngine(engine);

/// 定时倒计时的显示文本：`m:ss`，满一小时显示 `h:mm:ss`。
///
/// 向上取整到秒——剩最后不到一秒时显示 `0:01` 而不是停在 `0:00` 上等。
String formatSleepRemaining(Duration left) {
  final seconds = (left.inMilliseconds / 1000).ceil().clamp(0, 359999);
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  final secs = seconds % 60;
  final ss = secs.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:$ss';
  }
  return '$minutes:$ss';
}

/// 播放状态。
enum TtsPlaybackStatus {
  /// 未朗读。
  idle,

  /// 初始化中（取句子/设音色）。
  preparing,

  /// 正在朗读。
  playing,

  /// 已暂停（保留进度）。
  paused,
}

/// 控制器对外快照。
class TtsPlaybackState {
  const TtsPlaybackState({
    this.status = TtsPlaybackStatus.idle,
    this.index = 0,
    this.total = 0,
    this.currentText = '',
    this.error,
    this.bookId,
    this.bookTitle,
    this.highlight,
    this.sentences = const <String>[],
  });

  /// 状态。
  final TtsPlaybackStatus status;

  /// 当前句序号（0 基）。
  final int index;

  /// 本章句数。
  final int total;

  /// 当前句文本（控制条展示）。
  final String currentText;

  /// 错误信息（引擎不可用等）。
  final String? error;

  /// 正在听的书 id（null = 没有会话）。
  final String? bookId;

  /// 正在听的书名（控制条 / 听书页展示）。
  final String? bookTitle;

  /// 当前句高亮（章内区间；阅读页据此画高亮）。
  final TtsHighlight? highlight;

  /// 当前章的全部句子文本（听书页「文稿」视图展示）。
  final List<String> sentences;

  /// 是否在朗读（含准备中）。
  bool get active =>
      status == TtsPlaybackStatus.preparing ||
      status == TtsPlaybackStatus.playing ||
      status == TtsPlaybackStatus.paused;

  /// 拷贝。
  TtsPlaybackState copyWith({
    TtsPlaybackStatus? status,
    int? index,
    int? total,
    String? currentText,
    Object? error = _sentinel,
    String? bookId,
    String? bookTitle,
    Object? highlight = _sentinel,
    List<String>? sentences,
  }) => TtsPlaybackState(
    status: status ?? this.status,
    index: index ?? this.index,
    total: total ?? this.total,
    currentText: currentText ?? this.currentText,
    error: error == _sentinel ? this.error : error as String?,
    bookId: bookId ?? this.bookId,
    bookTitle: bookTitle ?? this.bookTitle,
    highlight: highlight == _sentinel
        ? this.highlight
        : highlight as TtsHighlight?,
    sentences: sentences ?? this.sentences,
  );

  static const Object _sentinel = Object();
}

/// 全局听书控制器（keepAlive 单例；退出阅读页后继续朗读）。
@Riverpod(keepAlive: true)
class TtsPlayback extends _$TtsPlayback {
  final FlutterTts _tts = FlutterTts();

  // ---- 播报失败重试（测试可改） ----

  /// 一句播报失败后的重试间隔；用完这些间隔还失败才报错停下。
  @visibleForTesting
  static List<Duration> debugRetryDelays = const <Duration>[
    Duration(milliseconds: 300),
    Duration(milliseconds: 800),
    Duration(milliseconds: 1500),
  ];

  /// `speak` 发出后等 `onStart` 的上限；超时按「播报失败」处理交给重试。
  ///
  /// 给得宽（云端引擎在网络差时十几秒才出声很常见），只兜「引擎彻底没
  /// 响应」这种死局——否则界面永远停在「朗读中」却不出声。
  @visibleForTesting
  static Duration debugSpeakStartWatchdog = const Duration(seconds: 20);

  /// 停播报后等引擎「已停止」回执的上限。
  @visibleForTesting
  static Duration debugStopDrainTimeout = const Duration(milliseconds: 300);

  /// 测试用：把「N 分钟」换算成别的时长（倒计时逻辑不必真等几分钟）。
  @visibleForTesting
  static Duration Function(int minutes)? debugSleepTimerScale;

  /// 倒计时刷新间隔（默认 1 秒）。
  @visibleForTesting
  static Duration debugSleepTickInterval = const Duration(seconds: 1);

  // ---- 会话数据 ----

  /// 整本书的章节表（start 时由阅读页传入，控制器自此自足）。
  List<NativeChapter> _chapters = const [];

  /// 当前章序号。
  int _chapterIdx = 0;

  /// 当前章节句子。
  List<({int start, int end, String text})> _segments = const [];

  /// 主循环游标：指向「接下来要读」的句子。[TtsPlaybackState.index] 保持在
  /// 正在发声（或用户刚点选）的句子上——句间的合成/启动空窗里按「上一句」
  /// 才能按听感切到上一句，而不是把刚播完的那句从头重读一遍。
  int _cursor = 0;

  /// 阅读页绑定的跳转执行器（高亮句不在当前页时翻页；阅读页退出后为
  /// null，朗读照常继续）。
  void Function(int chapterIdx, int offset)? _jumpExecutor;

  /// 全书读完回调（阅读页绑定，用来弹「已朗读到全书末尾」提示）。
  void Function()? _onFinishedAll;

  // ---- 上次会话记忆（stop 后从原句重新开始；听书页用） ----
  String? _lastBookId;
  String? _lastBookTitle;
  int _lastChapterIdx = 0;
  int _lastResumeOffset = 0;

  /// 是否可以重启上次会话（有章节表且知道是哪本书）。
  bool get canRestart => _chapters.isNotEmpty && _lastBookId != null;

  /// 上次会话的书 id（听书页判断「开始朗读」能否接上本书）。
  String? get lastBookId => _lastBookId;

  /// 听书页在播放状态更新时读取当前章节名。
  String? get chapterTitle => _chapters.elementAtOrNull(_chapterIdx)?.title;

  // ---- 云端引擎（MiMo / 火山引擎） ----
  MimoTtsClient? _injectedMimoClient;
  MimoVoicePlayer? _injectedMimoPlayer;
  Future<String?> Function()? _mimoApiKeyLoader;
  VolcengineTtsClient? _injectedVolcengineClient;
  Future<VolcengineTtsConfig?> Function()? _volcengineConfigLoader;

  /// 测试注入：假客户端 / 假播放器 / 假 Key 加载器（正常流程走真实实现）。
  @visibleForTesting
  void debugInjectMimo({
    MimoTtsClient? client,
    MimoVoicePlayer? player,
    Future<String?> Function()? apiKeyLoader,
  }) {
    _injectedMimoClient = client;
    _injectedMimoPlayer = player;
    _mimoApiKeyLoader = apiKeyLoader;
  }

  /// 测试注入：火山引擎假客户端 / 假播放器 / 假凭据加载器。
  @visibleForTesting
  void debugInjectVolcengine({
    VolcengineTtsClient? client,
    MimoVoicePlayer? player,
    Future<VolcengineTtsConfig?> Function()? configLoader,
  }) {
    _injectedVolcengineClient = client;
    _injectedMimoPlayer = player;
    _volcengineConfigLoader = configLoader;
  }

  MimoTtsClient? _mimoClient;
  String? _mimoClientKey;
  VolcengineTtsClient? _volcengineClient;
  VolcengineTtsConfig? _volcengineClientConfig;
  MimoVoicePlayer? _mimoPlayer;

  /// 句子合成结果缓存（换曲/回听/暂停续播不重复请求；32 条 FIFO）。
  final Map<String, Uint8List> _mimoCache = <String, Uint8List>{};

  /// 预取中的句子 → 请求 Future（读到该句时若仍在途就等它，不重复请求）。
  final Map<String, Future<void>> _mimoPrefetching = <String, Future<void>>{};

  // ---- 播报内部状态 ----

  /// 代次令牌：stop/pause 递增，丢弃过期播报回调。
  int _epoch = 0;

  /// 启动窗口期（preparing）收到的暂停请求：开读即停，不丢用户的点击。
  bool _pauseRequested = false;

  /// 单句播报完成信号（系统 TTS）。
  Completer<bool>? _utterance;

  /// 当前这句是否已经出声（`speak.onStart`）。
  bool _utteranceStarted = false;

  /// 刚才是我们自己停的播报，而引擎的「已停止」回执一直没等到：这时到达
  /// 的取消事件属于旧句，新句出声前要丢弃（见 [_cancelUtterance]）。
  bool _staleCancelExpected = false;

  /// 最近一次播报失败的原因（重试耗尽后作为错误信息露出）。
  String? _speakError;

  /// 看门狗：`speak` 发出后迟迟等不到 onStart / onComplete 的兜底。
  Timer? _speakWatchdog;

  /// 当前朗读设置：**实时读设置 provider**（冷启动异步恢复完成后即为
  /// 用户上次保存的值；字段式缓存会在恢复完成后变陈旧）。
  TtsSettings get _settings => ref.read(ttsSettingsControllerProvider);

  // ---- 定时停止 ----

  /// 倒计时刷新（每 tick 按 [_sleepDeadline] 重算剩余时间）。
  Timer? _timer;

  /// 定时停止的剩余时间（null = 没定时）；朗读中每秒刷新。
  ///
  /// 单独用 ValueNotifier 而不放进 [TtsPlaybackState]：状态每次变化都会让
  /// 阅读页整页重建，倒计时不该每秒触发一次——界面用 ValueListenableBuilder
  /// 只刷新显示倒计时的那一小块。
  final ValueNotifier<Duration?> remaining = ValueNotifier<Duration?>(null);

  /// 定时到点的时间（null = 没在走：没定时，或暂停中把剩余时间存进了
  /// [remaining]）。
  DateTime? _sleepDeadline;

  bool _initialized = false;

  /// 音频路由是否就绪（引擎/语言可用）。
  bool _engineReady = false;

  /// 当前已切换到的 Android 引擎包名（null = 系统默认）。
  String? _activeEngine;

  /// 当前引擎是否已经设过语言。
  bool _languageReady = false;

  /// 当前系统引擎生效的语言标签（`zh-CN` / `en-US`）。
  String? _activeLanguageTag;

  @override
  TtsPlaybackState build() {
    // keepAlive 单例：进程内一直活着；应用退出由系统回收
    ref.onDispose(_disposePlayers);
    // 通知栏的「暂停 / 继续」「停止」（Android 前台服务通知）
    TtsKeepAlive.bind((action) {
      debugPrint('tts-diag: notification action: $action');
      if (action == 'toggle') {
        if (state.status == TtsPlaybackStatus.playing) {
          unawaited(pause());
        } else {
          unawaited(resume());
        }
      } else if (action == 'stop') {
        unawaited(stop());
      }
    });
    return const TtsPlaybackState();
  }

  /// 阅读页挂载时绑定跳转执行器与全书读完提示（可重复绑定，后者生效）。
  void bindReader({
    required void Function(int chapterIdx, int offset) onJump,
    required void Function() onFinishedAll,
  }) {
    _jumpExecutor = onJump;
    _onFinishedAll = onFinishedAll;
  }

  /// 阅读页退出时解绑（朗读照常继续）。
  void unbindReader() {
    _jumpExecutor = null;
    _onFinishedAll = null;
  }

  /// 供测试/调试：直接改写内部句表（正常流程由 [start] 建立）。
  @visibleForTesting
  void debugSetSession({
    required List<NativeChapter> chapters,
    required int chapterIdx,
  }) {
    _chapters = chapters;
    _chapterIdx = chapterIdx;
    _cursor = 0;
    _segments = _segmentsFor(chapterIdx, 0);
    state = state.copyWith(
      index: 0,
      total: _segments.length,
      currentText: _segments.isEmpty ? '' : _segments.first.text,
    );
  }

  /// 初始化引擎（首次朗读前调用；语言/音色/语速随设置生效）。
  Future<bool> _ensureEngine(TtsSettings settings) async {
    // 火山引擎云端：不走系统 TTS，只校验 AppID / Token
    if (isVolcengineEngine(settings.engine)) {
      final config =
          await (_volcengineConfigLoader?.call() ??
              VolcengineTtsCredentials().read());
      if (config == null) {
        _volcengineClient = null;
        _fail('火山引擎：请先配置 AppID 和 Access Token');
        return false;
      }
      if (_injectedVolcengineClient != null) {
        _volcengineClient = _injectedVolcengineClient;
      } else if (_volcengineClient == null ||
          _volcengineClientConfig != config) {
        _volcengineClient = VolcengineTtsClient(config: config);
        _volcengineClientConfig = config;
      }
      _mimoPlayer ??= _injectedMimoPlayer ?? MimoVoicePlayer();
      _engineReady = true;
      return true;
    }
    // MiMo 云端引擎：不走系统 TTS，只校验 API Key（真正合成在 _speakCloud）
    if (isMimoEngine(settings.engine)) {
      final apiKey =
          await (_mimoApiKeyLoader?.call() ?? MimoTtsCredentials().read());
      if (apiKey == null || apiKey.isEmpty) {
        _mimoClient = null;
        _fail('小米 MiMo：请先在听书页配置 API Key');
        return false;
      }
      if (_injectedMimoClient != null) {
        _mimoClient = _injectedMimoClient;
      } else if (_mimoClient == null || _mimoClientKey != apiKey) {
        _mimoClient = MimoTtsClient(apiKey: apiKey);
        _mimoClientKey = apiKey;
      }
      _mimoPlayer ??= _injectedMimoPlayer ?? MimoVoicePlayer();
      _engineReady = true;
      return true;
    }
    if (!_initialized) {
      _initialized = true;
      _tts.setCompletionHandler(_completeUtterance);
      _tts.setCancelHandler(_cancelUtterance);
      _tts.setStartHandler(_startUtterance);
      // 引擎报错不在这里判死：记下原因、结束当前这句，由主循环按「播报
      // 失败」重试（重试耗尽才把原因作为错误露出）。
      _tts.setErrorHandler(_errorUtterance);
    }

    // 切换 Android 朗读引擎（小米 MiMo / 系统语音等）。setEngine 会重建
    // TextToSpeech，语言必须重新设置；默认引擎也显式设一次，用户从
    // MiMo 切回「系统默认」时才真的切回去。
    final target = settings.engine ?? await _defaultEngine();
    if (target != _activeEngine || !_languageReady) {
      if (target != null) {
        try {
          await _tts.setEngine(target);
        } catch (e) {
          debugPrint('tts: setEngine($target) failed $e');
        }
      }
      _activeEngine = target;
      _languageReady = await _selectLanguage('zh-CN');
      _activeLanguageTag = _languageReady ? 'zh-CN' : null;
    }
    _engineReady = _languageReady;

    await _applyVoice(settings);
    // flutter_tts Android 侧把倍速 ×2 传给系统（0.5 = 正常语速）
    await _tts.setSpeechRate((settings.rate * 0.5).clamp(0.1, 1.0));
    await _tts.setVolume(1.0);
    await _tts.setPitch(1.0);
    return _engineReady;
  }

  Future<String?> _defaultEngine() async {
    try {
      final raw = await _tts.getDefaultEngine;
      return raw is String && raw.isNotEmpty ? raw : null;
    } catch (e) {
      debugPrint('tts: getDefaultEngine failed $e');
      return null;
    }
  }

  Future<bool> _selectLanguage(String tag) async {
    try {
      final ok = await _tts.setLanguage(tag);
      if (ok == true || (ok is num && ok != 0)) return true;
      return (await _tts.isLanguageAvailable(tag)) == true;
    } catch (e) {
      debugPrint('tts: setLanguage($tag) failed $e');
      return false;
    }
  }

  Future<bool> _applyVoice(TtsSettings settings) async {
    final name = settings.voiceName;
    final locale = settings.voiceLocale;
    if (name == null || locale == null) return false;
    try {
      await _tts.setVoice(<String, String>{'name': name, 'locale': locale});
      _activeLanguageTag = _canonicalLanguageTag(locale);
      return true;
    } catch (e) {
      debugPrint('tts: setVoice failed $e');
      return false;
    }
  }

  /// 语言标签归一成 zh-CN / en-US；其他原样返回。
  String? _canonicalLanguageTag(String? tag) {
    final raw = tag?.trim().toLowerCase().replaceAll('_', '-');
    if (raw == null || raw.isEmpty) return null;
    final prefix = raw.split('-').first;
    if (prefix == 'zh') return 'zh-CN';
    if (prefix == 'en') return 'en-US';
    return tag!.trim();
  }

  /// 中英混排朗读：按句识别语言并在系统引擎上切换 setLanguage。
  ///
  /// 用户选中的音色语言与目标语言一致时顺带重新 setVoice；否则交给
  /// setLanguage 选择该语言的默认音色，避免把中文音色强加到英文句上。
  Future<void> _applyLanguageForText(String text) async {
    final settings = _settings;
    final String? tag;
    if (settings.mixedLanguage) {
      tag = switch (detectTextLanguage(text)) {
        TextLanguage.chinese => 'zh-CN',
        TextLanguage.english => 'en-US',
        TextLanguage.other => null,
      };
    } else {
      // 关闭混读时回到用户所选音色的语言（没有选音色则用中文）。
      tag = _canonicalLanguageTag(settings.voiceLocale) ?? 'zh-CN';
    }
    if (tag == null) return;
    if (_languageReady &&
        _languagePrefix(_activeLanguageTag) == _languagePrefix(tag)) {
      return;
    }
    final ok = await _selectLanguage(tag);
    if (!ok) return;
    _languageReady = true;
    _activeLanguageTag = tag;
    if (_languagePrefix(settings.voiceLocale) == _languagePrefix(tag)) {
      await _applyVoice(settings);
    }
  }

  String _languagePrefix(String? tag) {
    final raw = tag?.trim().toLowerCase().replaceAll('_', '-');
    if (raw == null || raw.isEmpty) return '';
    return raw.split('-').first;
  }

  /// 已安装的 Android 朗读引擎（Windows / iOS 返回空）+ 云端入口（MiMo / 火山引擎）。
  Future<List<TtsEngine>> availableEngines() async {
    const mimo = TtsEngine(name: kMimoTtsEngine, label: '小米 MiMo · 云端');
    const volc = TtsEngine(name: kVolcengineTtsEngine, label: '火山引擎 · 云端');
    final cloud = <TtsEngine>[mimo, volc];
    try {
      final raw = await _tts.getEngines;
      if (raw is! List) return cloud;
      final names = raw.whereType<String>().where((e) => e.isNotEmpty).toSet()
        ..remove('');
      final sorted = names.toList()..sort();
      return [
        ...cloud,
        for (final name in sorted)
          TtsEngine(name: name, label: ttsEngineLabel(name)),
      ];
    } catch (e) {
      debugPrint('tts: getEngines failed $e');
      return cloud;
    }
  }

  /// 查询指定引擎的可用音色（中文优先；无中文返回全部）。
  ///
  /// [engine] 为 null 时切回系统默认引擎；切换后重新设中文，避免云端引擎
  /// 与系统引擎的语言状态串台。云端引擎返回预置音色表，不碰系统 TTS。
  Future<List<TtsVoice>> availableVoices({String? engine}) async {
    if (engine == kMimoTtsEngine) return kMimoVoices;
    if (engine == kVolcengineTtsEngine) return kVolcengineVoices;
    try {
      final target = engine ?? await _defaultEngine();
      if (target != null && target != _activeEngine) {
        await _tts.setEngine(target);
        _activeEngine = target;
        _languageReady = await _selectLanguage('zh-CN');
        _activeLanguageTag = _languageReady ? 'zh-CN' : null;
      }
      final raw = await _tts.getVoices;
      if (raw is! List) return const [];
      final voices = <TtsVoice>[];
      for (final item in raw) {
        if (item is! Map) continue;
        final name = item['name'] as String?;
        final locale = item['locale'] as String?;
        if (name == null || locale == null) continue;
        voices.add(
          TtsVoice(name: name, locale: locale, tags: <String>[locale]),
        );
      }
      final zh = voices.where((v) => v.locale.toLowerCase().startsWith('zh'));
      return zh.isEmpty ? voices : zh.toList();
    } catch (e) {
      debugPrint('tts: getVoices failed $e');
      return const [];
    }
  }

  /// 开始朗读：从 [chapterIdx] 章（或选区/页首所在的句子）开始。
  ///
  /// [startOffset] 是章内字符偏移：从包含该偏移的句子开始（「从此听」传
  /// 选区起点，普通开始传当前页首）；章节表由调用方（阅读页）传入。
  Future<void> start({
    required TtsSettings settings,
    required String bookId,
    required String bookTitle,
    required List<NativeChapter> chapters,
    required int chapterIdx,
    int? startOffset,
  }) async {
    debugPrint(
      'tts-diag: start book=$bookId chapter=$chapterIdx '
      'offset=$startOffset engine=${settings.engine} voice=${settings.voiceName}',
    );
    // 收编调用方传入的设置（= 设置 provider 的当前值；测试可注入）
    await _updateSettings(settings);
    _epoch++;
    final epoch = _epoch;
    _lastBookId = bookId;
    _lastBookTitle = bookTitle;
    _chapters = chapters;
    _chapterIdx = chapterIdx.clamp(
      0,
      chapters.isEmpty ? 0 : chapters.length - 1,
    );
    state = TtsPlaybackState(
      status: TtsPlaybackStatus.preparing,
      bookId: bookId,
      bookTitle: bookTitle,
    );
    _onStatusChanged();

    final ready = await _ensureEngine(settings);
    if (epoch != _epoch) return;
    if (!ready) {
      // 云端引擎缺 Key 等情况已经 _fail 过（带具体原因），这里只兜底系统路径
      if (state.error == null) {
        _fail('未找到中文系统语音，请在系统设置中安装 TTS 语音包');
      }
      return;
    }

    _segments = _segmentsFor(_chapterIdx, startOffset);
    _cursor = 0;
    if (state.status != TtsPlaybackStatus.preparing) return;
    if (_segments.isEmpty) {
      _fail('本章没有可朗读的文本');
      return;
    }
    if (_pauseRequested) {
      _pauseRequested = false;
      await stop();
      return;
    }
    _updateState(
      state.copyWith(
        status: TtsPlaybackStatus.playing,
        index: 0,
        total: _segments.length,
        currentText: _segments.first.text,
        error: null,
        sentences: _segments.map((s) => s.text).toList(),
      ),
    );
    // 新会话：从这一刻起按设置的时长倒计时（实时读设置：准备期间面板里
    // 改过定时长短的话以改后的为准）
    _armTimer(_settings.timerMinutes);
    unawaited(_runLoop(epoch));
  }

  /// 章内句子表：从包含 [startOffset] 的句子开始（[startOffset] 为 null
  /// 时从章首）。
  List<({int start, int end, String text})> _segmentsFor(
    int chapterIdx,
    int? startOffset,
  ) {
    if (chapterIdx < 0 || chapterIdx >= _chapters.length) return const [];
    final text = _chapters[chapterIdx].text;
    final from = (startOffset ?? 0).clamp(0, text.length);
    return splitSentences(text)
        .where((s) => s.end > from)
        .map((s) => (start: s.start, end: s.end, text: s.text))
        .toList();
  }

  /// 暂停（停掉当前播报，保留句序）。
  Future<void> pause() async {
    if (state.status == TtsPlaybackStatus.preparing) {
      // 启动窗口期（取句/合成首句）：记下请求，开读即停
      _pauseRequested = true;
      debugPrint('tts-diag: pause requested (preparing)');
      return;
    }
    if (state.status != TtsPlaybackStatus.playing) return;
    debugPrint('tts-diag: pause index=${state.index}');
    _epoch++;
    final epoch = _epoch;
    // 定时暂停：剩余时间留在 remaining，继续朗读后接着倒计时
    _holdSleepTimer();
    await _stopSpeech();
    // 等回执期间被停止 / 重新开始：本次暂停作废（否则会停在「已暂停」却没有句子）
    if (epoch != _epoch) return;
    _updateState(state.copyWith(status: TtsPlaybackStatus.paused));
  }

  /// 继续朗读。
  Future<void> resume() async {
    if (state.status != TtsPlaybackStatus.paused) return;
    _pauseRequested = false;
    _epoch++;
    final epoch = _epoch;
    _updateState(state.copyWith(status: TtsPlaybackStatus.playing));
    // 接着暂停时剩下的时间走，不重新计时
    _resumeSleepTimer();
    unawaited(_runLoop(epoch));
  }

  /// 停止并清除高亮（章节表与会话记忆保留，供 [restart] 从原句继续）。
  Future<void> stop() async {
    debugPrint('tts-diag: stop index=${state.index}/${_segments.length}');
    _epoch++;
    final epoch = _epoch;
    _pauseRequested = false;
    _stopTicking();
    _sleepDeadline = null;
    remaining.value = null;
    if (_segments.isNotEmpty) {
      _lastChapterIdx = _chapterIdx;
      // 用主循环游标（下一句要读的位置）记续读点：句间空窗里停下来的话，
      // 恢复时从还没读过的那句继续，而不是把刚播完的那句再读一遍
      _lastResumeOffset =
          _segments[_cursor.clamp(0, _segments.length - 1)].start;
    }
    _segments = const [];
    _staleCancelExpected = false;
    await _stopSpeech();
    // 等回执期间又开始了新会话：别把新会话的状态清掉
    if (epoch != _epoch) return;
    state = const TtsPlaybackState();
    _onStatusChanged();
  }

  /// 从上次停下的句子重新开始（听书页在 idle 状态点「开始朗读」）。
  Future<void> restart() async {
    if (!canRestart) {
      _fail('请先在书籍里开始朗读');
      return;
    }
    await start(
      settings: ref.read(ttsSettingsControllerProvider),
      bookId: _lastBookId!,
      bookTitle: _lastBookTitle ?? '',
      chapters: _chapters,
      chapterIdx: _lastChapterIdx,
      startOffset: _lastResumeOffset,
    );
  }

  /// 跳到指定句并从那里继续朗读（暂停态调用等同从该句继续播）。
  Future<void> goToSentence(int index) async {
    if (_segments.isEmpty || !state.active) return;
    final i = index.clamp(0, _segments.length - 1);
    // 代次要在 await **之前**取：连点 / 拖进度时多次跳转重叠着等停播回执，
    // 只有最后一次能通过下面的校验。原来代次取在 await 之后，几次跳转会
    // 拿到同一个代次、起多个朗读循环互相打断——同样表现为「朗读中断」。
    _epoch++;
    final epoch = _epoch;
    _pauseRequested = false;
    await _stopSpeech();
    if (epoch != _epoch) return;
    _cursor = i;
    _updateState(
      state.copyWith(
        status: TtsPlaybackStatus.playing,
        index: i,
        currentText: _segments[i].text,
        error: null,
      ),
    );
    // 跳句不动定时：倒计时接着走（暂停态跳过来 = 继续，定时也接着走）
    _resumeSleepTimer();
    unawaited(_runLoop(epoch));
  }

  /// 上一句（第一句时不动）。
  Future<void> previousSentence() => goToSentence(state.index - 1);

  /// 下一句（本章最后一句时翻下一章）。
  Future<void> nextSentence() => goToSentence(state.index + 1);

  /// 设置面板选了「N 分」之后调用：朗读中立即按新时长起倒计时，选「关」
  /// 取消；没在朗读时什么都不做（时长已由面板写进设置，下次开始朗读时
  /// 从那一刻起算）。暂停中选的话先记着，继续朗读后才开始走。
  void applySleepTimer(int minutes) {
    if (state.status == TtsPlaybackStatus.idle) return;
    _armTimer(minutes);
  }

  /// 切换音色：写设置；朗读中**从当前句用新音色重新读**
  /// （MiMo 按音色合成/缓存，新音色自然重新合成；系统音色重设 voice）。
  Future<void> changeVoice({
    required String? name,
    required String? locale,
  }) async {
    await _updateSettings(
      _settings.copyWith(voiceName: name, voiceLocale: locale),
    );
    if (!state.active) return;
    if (isCloudTtsEngine(_settings.engine)) {
      // 新音色的句子缓存不存在，goToSentence 会按需重新合成
      await goToSentence(state.index);
      return;
    }
    await _applyVoice(_settings);
    await goToSentence(state.index);
  }

  /// 切换引擎：写设置；朗读中重新初始化引擎并**从当前句重读**。
  Future<void> changeEngine(String? enginePackage) async {
    await _updateSettings(_settings.copyWith(engine: enginePackage));
    if (!state.active) return;
    final ready = await _ensureEngine(_settings);
    if (!ready || state.status != TtsPlaybackStatus.playing) return;
    await goToSentence(state.index);
  }

  /// 写设置（控制器内的唯一写入口，持久化到 prefs）。
  Future<void> _updateSettings(TtsSettings next) async {
    await ref.read(ttsSettingsControllerProvider.notifier).update(next);
  }

  /// 更新自定义朗读提示词（`null` 恢复默认；朗读中对 MiMo 立即从当前句生效）。
  Future<void> updateStylePrompt(String? prompt) async {
    await _updateSettings(_settings.copyWith(stylePrompt: prompt));
    if (state.active && isMimoEngine(_settings.engine)) {
      await goToSentence(state.index);
    }
  }

  /// 播放中改变语速（立即生效）。
  ///
  /// 系统 TTS 由 setSpeechRate 在下一句生效；MiMo 云端由播放器变速，
  /// 当前句就变（合成结果与倍速无关）。
  Future<void> updateRate(double multiplier) async {
    await _updateSettings(_settings.copyWith(rate: multiplier));
    if (isCloudTtsEngine(_settings.engine)) {
      await _mimoPlayer?.setRate(multiplier);
      return;
    }
    await _tts.setSpeechRate((multiplier * 0.5).clamp(0.1, 1.0));
  }

  // ---- 内部 ----

  /// 统一的状态写入：status 变化时顺带协调背景音乐与后台保活。
  void _updateState(TtsPlaybackState next) {
    final statusChanged = next.status != state.status;
    state = next;
    if (statusChanged) _onStatusChanged();
  }

  /// 状态变化后的善后：背景音乐 + 后台保活（前台服务 / 通知栏按钮）。
  void _onStatusChanged() {
    _syncBgm();
    unawaited(
      TtsKeepAlive.sync(
        active: state.active,
        // 准备中通知也写「正在朗读」：起播前的空窗只有一两秒
        playing:
            state.status == TtsPlaybackStatus.playing ||
            state.status == TtsPlaybackStatus.preparing,
        title: state.bookTitle ?? '',
      ),
    );
  }

  /// 背景音乐跟随朗读起停（playing → 起，paused → 暂停，idle → 停）。
  void _syncBgm() {
    final bgm = ref.read(bgmPlayerProvider);
    switch (state.status) {
      case TtsPlaybackStatus.playing:
        final id = ref.read(ttsSettingsControllerProvider).bgmId;
        final track = id == null || id.isEmpty
            ? null
            : findAudioTrack(
                // 内置 + 导入都要查（只查导入会把内置曲目查成 null 而静音）
                allAudioTracks(ref.read(audioLibraryControllerProvider)),
                id,
              );
        if (track == null) {
          unawaited(bgm.stop());
        } else {
          unawaited(
            bgm.play(
              track,
              volume: ref.read(ttsSettingsControllerProvider).bgmVolume,
            ),
          );
        }
      case TtsPlaybackStatus.paused:
        unawaited(bgm.pause());
      case TtsPlaybackStatus.preparing:
        break; // 等真正开始播再起音乐
      case TtsPlaybackStatus.idle:
        unawaited(bgm.stop());
    }
  }

  // ---- 定时停止 ----

  /// 按新时长重新起一段倒计时：[minutes] 为 0 = 取消定时。
  ///
  /// 朗读中立即开始走；暂停中只把时长记进 [remaining]，等继续朗读再走
  /// （见 [_holdSleepTimer] / [_resumeSleepTimer]）。原来的实现只在开始
  /// 朗读时起计时，朗读中在面板里选「N 分」完全不起作用，界面也不显示。
  void _armTimer(int minutes) {
    _stopTicking();
    _sleepDeadline = null;
    if (minutes <= 0) {
      remaining.value = null;
      return;
    }
    final total =
        debugSleepTimerScale?.call(minutes) ?? Duration(minutes: minutes);
    remaining.value = total;
    if (state.status != TtsPlaybackStatus.playing) return;
    _sleepDeadline = DateTime.now().add(total);
    _timer = Timer.periodic(debugSleepTickInterval, (_) => _tickSleepTimer());
  }

  void _tickSleepTimer() {
    final deadline = _sleepDeadline;
    if (deadline == null) return;
    // 每次按截止时刻重算（不逐秒累减）：后台定时器被系统攒批、延迟时，
    // 剩余时间和到点时刻仍然准。
    final left = deadline.difference(DateTime.now());
    if (left <= Duration.zero) {
      _stopTicking();
      _sleepDeadline = null;
      unawaited(stop());
      return;
    }
    remaining.value = left;
  }

  /// 暂停时让倒计时停走；剩余时间留在 [remaining]。
  void _holdSleepTimer() {
    _stopTicking();
    _sleepDeadline = null;
  }

  /// 继续朗读时接着剩下的时间走（没定时的 no-op）。
  void _resumeSleepTimer() {
    if (_timer != null) return; // 已经在走
    final left = remaining.value;
    if (left == null || left <= Duration.zero) return;
    _sleepDeadline = DateTime.now().add(left);
    _timer = Timer.periodic(debugSleepTickInterval, (_) => _tickSleepTimer());
  }

  void _stopTicking() {
    _timer?.cancel();
    _timer = null;
  }

  /// 让阅读页翻到要读的句（阅读页在场才生效）。阅读页的异常不能拖垮朗读
  /// 循环：跳页失败只影响高亮，声音照常。
  void _jumpTo(int chapterIdx, int offset) {
    try {
      _jumpExecutor?.call(chapterIdx, offset);
    } catch (e) {
      debugPrint('tts-diag: jump failed: $e');
    }
  }

  /// 主循环：逐句朗读 → 到期推进；章末自动续章。
  ///
  /// 句子的推进由 [_cursor] 驱动；「正在读」的用户可见状态（index/高亮/
  /// currentText）延迟到那句真正出声时才写（见 [_markAudible]）——句间的
  /// 合成/启动空窗里界面仍停在刚播完的那句，上一句/下一句按听感切句。
  ///
  /// 一句播报被取消 / 出错时**原样重试**：引擎被系统回收、音频焦点被别的
  /// 应用抢走、云端引擎网络抖动，都只影响当前这一句，重读即可接上；原来
  /// 是立刻报「朗读中断」停下，听起来就是听书动不动就断。
  Future<void> _runLoop(int epoch) async {
    var retries = 0;
    while (epoch == _epoch && state.status == TtsPlaybackStatus.playing) {
      if (_cursor >= _segments.length) {
        final advanced = await _advanceChapter(epoch);
        if (!advanced) {
          if (epoch == _epoch) {
            await stop();
            if (_onFinishedAll != null) {
              try {
                _onFinishedAll!();
              } catch (_) {
                // 阅读页刚卸载：提示弹不出来而已
              }
            }
          }
          return;
        }
        continue;
      }
      final segment = _segments[_cursor];
      // 阅读页绑定时提前翻到该句所在页（翻页不可见，先做不闪）
      _jumpTo(_chapterIdx, segment.start);
      if (epoch != _epoch) return;
      debugPrint(
        'tts-diag: speak i=$_cursor ch=$_chapterIdx "${segment.text}"',
      );
      final ok = await _speak(segment.text, epoch, _cursor);
      if (epoch != _epoch) return;
      if (!ok) {
        final delays = debugRetryDelays;
        if (retries >= delays.length) {
          debugPrint('tts-diag: give up after $retries retries');
          if (state.error == null) _fail(_speakError ?? '朗读中断，请重试');
          return;
        }
        final delay = delays[retries];
        retries++;
        debugPrint('tts-diag: speak failed ($_speakError), retry $retries');
        await Future<void>.delayed(delay);
        if (epoch != _epoch || state.status != TtsPlaybackStatus.playing) {
          return;
        }
        // 引擎可能已经掉线（服务被回收 / 连接断开）：重连并重设语言音色
        await _resetEngine();
        if (epoch != _epoch || state.status != TtsPlaybackStatus.playing) {
          return;
        }
        continue; // 游标没动：重读这一句
      }
      retries = 0;
      // 本句播完：游标先行；index 等下一句真正出声时才前进（[_markAudible]）
      _cursor++;
    }
  }

  /// 重试前重连引擎：清掉可能还排在队列里的旧播报，再走一遍初始化
  /// （系统引擎重新 setEngine / 设中文 / 音色 / 语速；云端只校验 Key）。
  Future<void> _resetEngine() async {
    await _stopSpeech();
    _speakError = null;
    _activeEngine = null;
    _languageReady = false;
    _activeLanguageTag = null;
    final ready = await _ensureEngine(_settings);
    // 引擎起不来（系统语音缺失等）：作为这一句的失败原因交给重试 / 报错
    if (!ready && _speakError == null) {
      _speakError = '朗读引擎不可用，请重试';
    }
  }

  /// 一句话真正出声的那一刻，把「正在读」的用户可见状态推进到该句。
  void _markAudible(int sentenceIndex) {
    final segment = _segments[sentenceIndex];
    _updateState(
      state.copyWith(
        index: sentenceIndex,
        highlight: TtsHighlight(
          chapterIndex: _chapterIdx,
          start: segment.start,
          end: segment.end,
        ),
        currentText: segment.text,
        total: _segments.length,
      ),
    );
  }

  /// 章末切到下一章；返回是否成功取到新句。
  Future<bool> _advanceChapter(int epoch) async {
    if (_chapterIdx + 1 >= _chapters.length) return false;
    _chapterIdx++;
    _cursor = 0;
    _segments = _segmentsFor(_chapterIdx, null);
    if (epoch != _epoch) return false;
    if (_segments.isEmpty) return false;
    // 阅读页在场就翻过去（不在场只影响高亮/翻页，朗读继续）
    _jumpTo(_chapterIdx, 0);
    _updateState(
      state.copyWith(
        index: 0,
        total: _segments.length,
        sentences: _segments.map((s) => s.text).toList(),
      ),
    );
    return true;
  }

  /// 停掉当前播报（按引擎分流：系统 TTS / MiMo 音频播放器）。系统引擎下
  /// **等旧句的「已停止」回执回来**再返回。
  ///
  /// flutter_tts 把引擎的 onStop 一律转成 `speak.onCancel`，而且经主线程
  /// Handler 延后投递——`stop()` 的返回值一定先回到 Dart，旧句的取消事件
  /// 晚一步才到。不等它就发新句，这条迟到的取消会把**新句**判成失败：
  /// 真机上点「上一句 / 下一句」、拖进度、切音色都会立刻「朗读中断」。
  Future<void> _stopSpeech() async {
    if (isCloudTtsEngine(_settings.engine)) {
      await _mimoPlayer?.stop();
      return;
    }
    final pending = _utterance;
    _cancelWatchdog();
    try {
      await _tts.stop();
    } catch (_) {}
    if (pending == null || pending.isCompleted) {
      _utterance = null;
      return;
    }
    // 正常情况几十毫秒内回执就到；等不到就带着标记继续（[_cancelUtterance]
    // 会丢弃那条迟到的取消），不让一次跳句卡在这里。
    await pending.future.timeout(debugStopDrainTimeout, onTimeout: () => false);
    if (!pending.isCompleted) {
      debugPrint('tts-diag: stop drain timeout');
      _staleCancelExpected = true;
      _utterance = null;
    }
  }

  Future<bool> _speak(String text, int epoch, int sentenceIndex) async {
    if (isCloudTtsEngine(_settings.engine)) {
      return _speakCloud(text, epoch, sentenceIndex);
    }
    await _applyLanguageForText(text);
    if (epoch != _epoch) return false;
    final done = Completer<bool>();
    _utterance = done;
    _utteranceStarted = false;
    _speakError = null;
    _armWatchdog(done);
    // 系统 TTS 调用即出声：这一刻才把「正在读」推进到本句
    _markAudible(sentenceIndex);
    try {
      await _tts.speak(text);
    } catch (e) {
      if (identical(_utterance, done)) _utterance = null;
      _cancelWatchdog();
      _speakError = '朗读引擎无响应：$e';
      if (!done.isCompleted) done.complete(false);
      return false;
    }
    return await done.future;
  }

  /// `speak` 发出后等 `onStart` 的看门狗：引擎彻底没响应时按播报失败处理，
  /// 交给主循环重试——否则界面永远停在「朗读中」却不出声。
  void _armWatchdog(Completer<bool> done) {
    _cancelWatchdog();
    _speakWatchdog = Timer(debugSpeakStartWatchdog, () {
      if (identical(_utterance, done) && !done.isCompleted) {
        debugPrint('tts-diag: watchdog: utterance never started');
        _speakError = '朗读引擎无响应';
        done.complete(false);
      }
    });
  }

  void _cancelWatchdog() {
    _speakWatchdog?.cancel();
    _speakWatchdog = null;
  }

  /// 云端引擎按当前句语言选择音色。
  ///
  /// 中英混排开启时：已知中文音色遇到英文句切到预置英文音色，已知英文
  /// 音色遇到中文句切回预置中文音色；自定义 / 未知音色保持原样。
  String _cloudVoiceFor(String engine, String text) {
    if (isVolcengineEngine(engine)) {
      final configured = _settings.voiceName;
      final v = (configured == null || configured.isEmpty)
          ? kVolcengineVoices.first.name
          : configured;
      if (!_settings.mixedLanguage) return v;
      final zh = kVolcengineVoices
          .where((e) => e.locale == '中文')
          .map((e) => e.name)
          .toSet();
      final en = kVolcengineVoices
          .where((e) => e.locale == '英文')
          .map((e) => e.name)
          .toSet();
      switch (detectTextLanguage(text)) {
        case TextLanguage.english:
          return zh.contains(v) ? en.first : v;
        case TextLanguage.chinese:
          return en.contains(v) ? zh.first : v;
        case TextLanguage.other:
          return v;
      }
    }
    final configured = _settings.voiceName ?? 'mimo_default';
    if (!_settings.mixedLanguage) return configured;
    final zh = kMimoVoices
        .where((e) => e.locale == '中文')
        .map((e) => e.name)
        .toSet();
    final en = kMimoVoices
        .where((e) => e.locale == '英文')
        .map((e) => e.name)
        .toSet();
    switch (detectTextLanguage(text)) {
      case TextLanguage.english:
        return zh.contains(configured) ? 'Mia' : configured;
      case TextLanguage.chinese:
        return en.contains(configured) ? '冰糖' : configured;
      case TextLanguage.other:
        return configured;
    }
  }

  Future<Uint8List> _synthesizeCloud(
    String engine,
    String text,
    String voice, {
    String? stylePrompt,
  }) {
    if (isVolcengineEngine(engine)) {
      final client = _volcengineClient;
      if (client == null) {
        throw const VolcengineTtsException('火山引擎未就绪：请先配置 AppID 和 Access Token');
      }
      return client.synthesize(text, voice: voice);
    }
    final client = _mimoClient;
    if (client == null) {
      throw const MimoTtsException('小米 MiMo 未就绪：请先在听书页配置 API Key');
    }
    return client.synthesize(text, voice: voice, stylePrompt: stylePrompt);
  }

  Future<bool> _speakCloud(String text, int epoch, int sentenceIndex) async {
    final engine = _settings.engine;
    if (engine == null) return false;
    final player = _mimoPlayer;
    if (player == null ||
        (isVolcengineEngine(engine) && _volcengineClient == null) ||
        (isMimoEngine(engine) && _mimoClient == null)) {
      _speakError = isVolcengineEngine(engine)
          ? '火山引擎未就绪：请先配置 AppID 和 Access Token'
          : '小米 MiMo 未就绪：请先在听书页配置 API Key';
      return false;
    }
    final voice = _cloudVoiceFor(engine, text);
    final stylePrompt = isMimoEngine(engine)
        ? effectiveTtsStylePrompt(_settings.stylePrompt)
        : null;
    final cacheKey = '$engine:$voice:${stylePrompt ?? ''}:$text';
    var audio = _mimoCache[cacheKey];
    if (audio == null) {
      // 预取还在途中：等它落缓存，别再发一次重复请求
      final inflight = _mimoPrefetching[cacheKey];
      if (inflight != null) {
        await inflight;
        if (epoch != _epoch) return false;
        audio = _mimoCache[cacheKey];
      }
    }
    if (audio == null) {
      try {
        audio = await _synthesizeCloud(
          engine,
          text,
          voice,
          stylePrompt: stylePrompt,
        );
      } on MimoTtsException catch (e) {
        // 不在这里判死：记下原因交给主循环重试（网络抖动很常见）
        if (epoch == _epoch) _speakError = '小米 MiMo：$e';
        return false;
      } on VolcengineTtsException catch (e) {
        if (epoch == _epoch) _speakError = '火山引擎：$e';
        return false;
      } catch (e) {
        final prefix = isVolcengineEngine(engine) ? '火山引擎' : '小米 MiMo';
        if (epoch == _epoch) _speakError = '$prefix：$e';
        return false;
      }
      if (epoch != _epoch) return false;
      // 小缓存：暂停续播 / 回听上一句不再发请求；超了按 FIFO 淘汰
      if (_mimoCache.length >= 32) {
        _mimoCache.remove(_mimoCache.keys.first);
      }
      _mimoCache[cacheKey] = audio;
    }
    try {
      // 合成完、真正起播这一刻才把「正在读」推进到本句：句间合成空窗里
      // state.index 仍停在刚播完的那句，上一句/下一句才能按听感切句
      _markAudible(sentenceIndex);
      // 倍速由播放器变速实现（合成结果与倍速无关，缓存才得以共用）
      final playing = player.play(audio, rate: _settings.rate);
      // 当前句起播的同时预取后面两句：把合成延迟藏进上一句的播放时间里，
      // 否则每句都要现场等一次 HTTP 往返（句间明显卡顿）
      _prefetchAhead(
        epoch,
        engine,
        sentenceIndex + 1,
        stylePrompt: stylePrompt,
      );
      final ok = await playing;
      if (!ok && epoch == _epoch) _speakError = '播放合成音频失败';
      return ok;
    } catch (e) {
      if (epoch == _epoch) _speakError = '播放合成音频失败：$e';
      return false;
    }
  }

  /// 预取 [fromIndex] 起的最多两句（同一句去重；失败静默——真正读到时会
  /// 按需重试并正常暴露错误，预取不打断当前朗读）。
  void _prefetchAhead(
    int epoch,
    String engine,
    int fromIndex, {
    String? stylePrompt,
  }) {
    final until = (fromIndex + 2).clamp(0, _segments.length);
    for (var i = fromIndex.clamp(0, _segments.length); i < until; i++) {
      final text = _segments[i].text;
      final voice = _cloudVoiceFor(engine, text);
      final key = '$engine:$voice:${stylePrompt ?? ''}:$text';
      if (_mimoCache.containsKey(key) || _mimoPrefetching.containsKey(key)) {
        continue;
      }
      final future = _prefetchOne(
        key,
        engine,
        text,
        voice,
        stylePrompt: stylePrompt,
      );
      _mimoPrefetching[key] = future;
      unawaited(future);
    }
  }

  Future<void> _prefetchOne(
    String key,
    String engine,
    String text,
    String voice, {
    String? stylePrompt,
  }) async {
    try {
      final audio = await _synthesizeCloud(
        engine,
        text,
        voice,
        stylePrompt: stylePrompt,
      );
      // 小缓存：暂停续播 / 回听上一句不再发请求；超了按 FIFO 淘汰
      if (_mimoCache.length >= 32) {
        _mimoCache.remove(_mimoCache.keys.first);
      }
      _mimoCache[key] = audio;
    } catch (_) {
      // 预取失败不打断朗读：读到该句时按需重试
    } finally {
      // remove 返回 Future<void>?（值类型是 Future），不要真的去等它
      unawaited(_mimoPrefetching.remove(key));
    }
  }

  void _completeUtterance() {
    final done = _utterance;
    _utterance = null;
    _cancelWatchdog();
    if (done != null && !done.isCompleted) done.complete(true);
  }

  /// 当前这句出声了（`speak.onStart`）：此后到达的取消都是它自己的。
  void _startUtterance() {
    _utteranceStarted = true;
    _staleCancelExpected = false;
  }

  /// 引擎结束了当前播报（flutter_tts 把 onStop 一律转成 `speak.onCancel`）。
  void _cancelUtterance() {
    if (_staleCancelExpected && !_utteranceStarted) {
      // 这是刚才自己停掉的旧句迟到的回执：新句还没出声，取消的不是它。
      debugPrint('tts-diag: stale cancel ignored');
      _staleCancelExpected = false;
      return;
    }
    final done = _utterance;
    _utterance = null;
    _cancelWatchdog();
    if (done != null && !done.isCompleted) {
      _speakError ??= '播报被引擎取消';
      done.complete(false);
    }
  }

  /// 引擎报错：结束当前这句，原因交给主循环重试 / 报错。
  void _errorUtterance(dynamic message) {
    debugPrint('tts-diag: engine error: $message');
    _speakError = '朗读引擎错误：$message';
    final done = _utterance;
    _utterance = null;
    _cancelWatchdog();
    if (done != null && !done.isCompleted) done.complete(false);
  }

  void _fail(String message) {
    debugPrint('tts-diag: fail: $message');
    _epoch++;
    _pauseRequested = false;
    _stopTicking();
    _sleepDeadline = null;
    remaining.value = null;
    _staleCancelExpected = false;
    _cancelWatchdog();
    _updateState(
      state.copyWith(status: TtsPlaybackStatus.idle, error: message),
    );
  }

  Future<void> _disposePlayers() async {
    _stopTicking();
    _sleepDeadline = null;
    _cancelWatchdog();
    _epoch++;
    remaining.dispose();
    await _mimoPlayer?.dispose();
    try {
      await _tts.stop();
    } catch (_) {}
    await TtsKeepAlive.sync(active: false, playing: false, title: '');
  }
}

/// 把 Android 引擎包名转成用户看得懂的名字。
///
/// 小米设备上的 MiMo 引擎通常以 `...mimo...` 出现在包名里；没有命中时
/// 退回包名末段，保证任何已装引擎都能选。
String ttsEngineLabel(String package) {
  if (package == kVolcengineTtsEngine) return '火山引擎 · 云端';
  if (package == kMimoTtsEngine) return '小米 MiMo · 云端';
  final p = package.toLowerCase();
  if (p.contains('mimo')) return '小米 MiMo';
  if (p.contains('xiaomi') || p.contains('miui')) return '小米语音引擎';
  if (p.contains('huawei')) return '华为语音引擎';
  if (p.contains('samsung')) return '三星语音引擎';
  if (p.contains('iflytek')) return '讯飞语音';
  if (p.contains('google')) return 'Google 语音服务';
  if (p.contains('microsoft')) return '微软语音';
  final parts = package.split('.').where((s) => s.isNotEmpty).toList();
  return parts.length > 1 ? parts[parts.length - 1] : package;
}

/// 已安装的朗读引擎。
class TtsEngine {
  const TtsEngine({required this.name, required this.label});

  /// Android 包名（setEngine 用）。
  final String name;

  /// 展示名。
  final String label;

  @override
  bool operator ==(Object other) => other is TtsEngine && other.name == name;

  @override
  int get hashCode => name.hashCode;
}

/// 可用音色。
class TtsVoice {
  const TtsVoice({
    required this.name,
    required this.locale,
    this.tags = const <String>[],
  });

  /// 引擎内音色名。
  final String name;

  /// BCP-47 语言（系统音色）/ 展示用分组（MiMo 预置音色）。
  final String locale;

  /// 标签（选音色界面的小胶囊：女声 / 中文 / 默认…）。
  final List<String> tags;

  /// 展示名（去掉引擎前缀，保留语言）。
  String get label {
    final short = name.contains('-') ? name.split('-').last : name;
    return '$short · $locale';
  }

  @override
  bool operator ==(Object other) =>
      other is TtsVoice && other.name == name && other.locale == locale;

  @override
  int get hashCode => Object.hash(name, locale);
}
