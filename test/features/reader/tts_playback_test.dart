/// 全局听书控制器：选区起点 / 句级跳转 / 续章 / MiMo 云端 / restart。
///
/// flutter_tts 的完成回调走通道（`speak.onComplete`）；测试里用
/// `handlePlatformMessage` 模拟原生回调，驱动句循环推进。控制器是
/// Riverpod keepAlive 单例，测试用 ProviderContainer 承载。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/reader/native/native_chapter_source.dart';
import 'package:qy_reader/features/reader/tts/bgm_player.dart';
import 'package:qy_reader/features/reader/tts/mimo_tts_client.dart';
import 'package:qy_reader/features/reader/tts/mimo_voice_player.dart';
import 'package:qy_reader/features/reader/tts/tts_playback.dart';
import 'package:qy_reader/features/reader/tts/tts_settings.dart';
import 'package:qy_reader/features/reader/tts/volcengine_tts_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _chapter = '第一句话。第二句话。第三句话。';

NativeChapter _chapterOf(String text, int idx) => NativeChapter.fromCompact(
  idx: idx,
  title: '章$idx',
  href: 'c$idx',
  text: text,
  paragraphStarts: const <int>[0],
  paragraphLevels: const <int>[0],
  paragraphCentered: const <bool>[false],
);

class _FakeMimoClient implements MimoTtsClient {
  _FakeMimoClient(this.requests, {this.delayFor});

  final List<String> requests;

  /// 按句文本放慢合成（制造「上一句刚播完、下一句还在合成」的句间空窗）。
  final Future<void> Function(String text)? delayFor;

  @override
  Future<Uint8List> synthesize(
    String text, {
    required String voice,
    String? stylePrompt,
  }) async {
    requests.add('$voice|$text');
    await delayFor?.call(text);
    return Uint8List.fromList(<int>[
      0x52,
      0x49,
      0x46,
      0x46,
      ...List<int>.filled(16, 1),
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('flutter_tts');
  final List<String> spoken = <String>[];
  final List<String> languages = <String>[];
  bool autoComplete = true;

  // ---- 通道桩：尽量贴近 flutter_tts 4.2.5 的 Android 实现 ----

  /// 挂起的播报数（speak 发出后还没 onComplete / onCancel）。
  int pending = 0;

  /// 像真机插件一样：stop 时为挂起的播报补发 `speak.onCancel`，而且晚于
  /// stop 的返回值（原生经主线程 Handler 延后投递）。
  bool cancelOnStop = true;

  /// 模拟真机竞态：stop 时不发取消，等到下一次 speak **之后**才把旧句的
  /// 取消送到 Dart（晚于 stop 返回、也晚于新句发出）。
  bool staleCancelAfterNextSpeak = false;

  /// 每次 speak 立刻被引擎取消（模拟引擎掉线 / 焦点被抢）。
  bool cancelEverySpeak = false;

  bool cancelInFlight = false;

  /// 原生 → Dart 回调。
  void emit(String method) {
    unawaited(
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            'flutter_tts',
            channel.codec.encodeMethodCall(MethodCall(method)),
            (_) {},
          ),
    );
  }

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    spoken.clear();
    languages.clear();
    autoComplete = true;
    pending = 0;
    cancelOnStop = true;
    staleCancelAfterNextSpeak = false;
    cancelEverySpeak = false;
    cancelInFlight = false;
    // 测试里不等真的 300ms 回执窗口 / 重试间隔
    TtsPlayback.debugStopDrainTimeout = const Duration(milliseconds: 40);
    TtsPlayback.debugRetryDelays = const <Duration>[Duration.zero];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'speak':
              final text = call.arguments as String;
              spoken.add(text);
              pending++;
              if (staleCancelAfterNextSpeak) {
                // 新句已发出，旧句迟到的取消这才到（随后新句才出声）
                staleCancelAfterNextSpeak = false;
                Timer.run(() {
                  emit('speak.onCancel');
                  emit('speak.onStart');
                });
                return 1;
              }
              if (autoComplete) {
                Timer.run(() {
                  pending--;
                  emit('speak.onStart');
                  emit('speak.onComplete');
                });
              } else if (cancelEverySpeak) {
                Timer.run(() {
                  pending--;
                  emit('speak.onCancel');
                });
              }
              return 1;
            case 'stop':
              // 引擎只为还在队列里的那一句回一次 onStop
              if (pending > 0 && !cancelInFlight && cancelOnStop) {
                cancelInFlight = true;
                Timer.run(() {
                  cancelInFlight = false;
                  pending--;
                  emit('speak.onCancel');
                });
              }
              return 1;
            case 'setLanguage':
              languages.add(call.arguments as String);
              return 1; // zh-CN / en-US 可用
            case 'isLanguageAvailable':
              return true;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    MimoVoicePlayer.debugPlayOverride = null;
    TtsPlayback.debugStopDrainTimeout = const Duration(milliseconds: 300);
    TtsPlayback.debugRetryDelays = const <Duration>[
      Duration(milliseconds: 300),
      Duration(milliseconds: 800),
      Duration(milliseconds: 1500),
    ];
    TtsPlayback.debugSleepTimerScale = null;
    TtsPlayback.debugSleepTickInterval = const Duration(seconds: 1);
  });

  ProviderContainer makeContainer() {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    return container;
  }

  TtsPlayback controller(ProviderContainer container) =>
      container.read(ttsPlaybackProvider.notifier);

  /// 等句循环推进完（纯微任务链，几十毫秒足够）。
  Future<void> pumpLoop() =>
      Future<void>.delayed(const Duration(milliseconds: 80));

  Future<void> startSystem(
    ProviderContainer container, {
    int? startOffset,
    TtsSettings settings = const TtsSettings(),
  }) async {
    await controller(container).start(
      settings: settings,
      bookId: 'b1',
      bookTitle: '测试的书',
      chapters: [_chapterOf(_chapter, 0)],
      chapterIdx: 0,
      startOffset: startOffset,
    );
  }

  test('start 带选区起点：从包含该偏移的句子开始读', () async {
    final container = makeContainer();
    await startSystem(container, startOffset: 7);
    await pumpLoop();

    // 第一句是「第二句话。」（7 落在 5..10 区间），页首句被跳过
    expect(spoken.first, '第二句话。');
    // 三句读完 → 章末没有下一章 → 停止
    expect(container.read(ttsPlaybackProvider).status, TtsPlaybackStatus.idle);
    expect(container.read(ttsPlaybackProvider).error, isNull);
  });

  test('start 不带起点：从章首开始读', () async {
    final container = makeContainer();
    await startSystem(container);
    await pumpLoop();

    expect(spoken.first, '第一句话。');
  });

  test('中英混排朗读：按句切换系统 TTS 语言并切回中文', () async {
    final container = makeContainer();
    await controller(container).start(
      settings: const TtsSettings(),
      bookId: 'b1',
      bookTitle: '测试的书',
      chapters: [_chapterOf('第一句话。Hello world. 第三句话。', 0)],
      chapterIdx: 0,
    );
    await pumpLoop();

    expect(spoken, ['第一句话。', 'Hello world.', '第三句话。']);
    expect(languages, ['zh-CN', 'en-US', 'zh-CN']);
    expect(container.read(ttsPlaybackProvider).status, TtsPlaybackStatus.idle);
    expect(container.read(ttsPlaybackProvider).error, isNull);
  });

  test('关闭中英混排：英文句不切换系统语言', () async {
    final container = makeContainer();
    await controller(container).start(
      settings: const TtsSettings(mixedLanguage: false),
      bookId: 'b1',
      bookTitle: '测试的书',
      chapters: [_chapterOf('第一句话。Hello world. 第三句话。', 0)],
      chapterIdx: 0,
    );
    await pumpLoop();

    expect(spoken, ['第一句话。', 'Hello world.', '第三句话。']);
    expect(languages, ['zh-CN']);
    expect(container.read(ttsPlaybackProvider).status, TtsPlaybackStatus.idle);
  });

  test('章末自动续章：两章全读完并回调 finishedAll', () async {
    final container = makeContainer();
    var finished = false;
    controller(
      container,
    ).bindReader(onJump: (_, __) {}, onFinishedAll: () => finished = true);
    await controller(container).start(
      settings: const TtsSettings(),
      bookId: 'b1',
      bookTitle: '测试的书',
      chapters: [_chapterOf('第一章。内容。', 0), _chapterOf('第二章。结尾。', 1)],
      chapterIdx: 0,
    );
    await pumpLoop();

    expect(spoken, ['第一章。', '内容。', '第二章。', '结尾。']);
    expect(container.read(ttsPlaybackProvider).status, TtsPlaybackStatus.idle);
    expect(finished, isTrue);
  });

  test('暂停中 goToSentence：从该句继续朗读', () async {
    autoComplete = false; // 播报挂起，保持 playing
    final container = makeContainer();
    await startSystem(container);
    await pumpLoop();
    expect(
      container.read(ttsPlaybackProvider).status,
      TtsPlaybackStatus.playing,
    );
    expect(container.read(ttsPlaybackProvider).index, 0);

    await controller(container).pause();
    expect(
      container.read(ttsPlaybackProvider).status,
      TtsPlaybackStatus.paused,
    );

    await controller(container).goToSentence(2);
    await pumpLoop();
    expect(
      container.read(ttsPlaybackProvider).status,
      TtsPlaybackStatus.playing,
    );
    expect(container.read(ttsPlaybackProvider).index, 2);
    expect(container.read(ttsPlaybackProvider).currentText, '第三句话。');
    expect(spoken.last, '第三句话。');

    await controller(container).previousSentence();
    await pumpLoop();
    expect(container.read(ttsPlaybackProvider).index, 1);

    await controller(container).nextSentence();
    await pumpLoop();
    expect(container.read(ttsPlaybackProvider).index, 2);
  });

  test('goToSentence 越界被夹紧；未激活时不动', () async {
    autoComplete = false;
    final container = makeContainer();
    // 未开始：goToSentence 是 no-op
    await controller(container).goToSentence(1);
    expect(container.read(ttsPlaybackProvider).status, TtsPlaybackStatus.idle);

    await startSystem(container);
    await pumpLoop();
    expect(container.read(ttsPlaybackProvider).index, 0);

    await controller(container).goToSentence(99);
    await pumpLoop();
    expect(container.read(ttsPlaybackProvider).index, 2); // 夹到最后一句
  });

  test('stop 后 restart：从停下的句子继续', () async {
    autoComplete = false;
    final container = makeContainer();
    await startSystem(container);
    await pumpLoop();
    expect(container.read(ttsPlaybackProvider).index, 0);

    // 跳到第二句再停
    await controller(container).goToSentence(1);
    await pumpLoop();
    await controller(container).stop();
    expect(container.read(ttsPlaybackProvider).status, TtsPlaybackStatus.idle);

    expect(controller(container).canRestart, isTrue);
    autoComplete = true;
    await controller(container).restart();
    await pumpLoop();
    // 从停下的那句（第二句）重新开始，把剩下的读完
    expect(spoken.sublist(spoken.length - 2), ['第二句话。', '第三句话。']);
  });

  test('启动窗口期暂停：开读即停，不丢用户点击', () async {
    final requests = <String>[];
    final container = makeContainer();
    controller(container).debugInjectMimo(
      client: _FakeMimoClient(requests),
      // 人为拉长启动窗口（恢复屏障），制造「准备中点暂停」的场景
      apiKeyLoader: () async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        return 'test-key';
      },
    );
    final starting = controller(container).start(
      settings: const TtsSettings(engine: kMimoTtsEngine, voiceName: '冰糖'),
      bookId: 'b1',
      bookTitle: '测试的书',
      chapters: [_chapterOf(_chapter, 0)],
      chapterIdx: 0,
    );
    // 启动窗口期内点暂停
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(
      container.read(ttsPlaybackProvider).status,
      TtsPlaybackStatus.preparing,
    );
    await controller(container).pause();
    await starting;
    await pumpLoop();

    // 开读即停：没有合成、没有朗读，状态回到空闲
    expect(requests, isEmpty);
    expect(container.read(ttsPlaybackProvider).status, TtsPlaybackStatus.idle);
  });

  test('暂停后恢复：从暂停时的句子继续（不丢句、不重头）', () async {
    autoComplete = false;
    final container = makeContainer();
    await startSystem(container);
    await pumpLoop();
    expect(container.read(ttsPlaybackProvider).index, 0);

    // 第一句挂起时暂停（状态 paused），再恢复
    await controller(container).pause();
    final pausedIndex = container.read(ttsPlaybackProvider).index;
    autoComplete = true;
    await controller(container).resume();
    await pumpLoop();

    // 恢复后第一句仍是暂停时的那句
    expect(pausedIndex, 0);
    expect(container.read(ttsPlaybackProvider).status, TtsPlaybackStatus.idle);
    expect(container.read(ttsPlaybackProvider).error, isNull);
  });

  test('云端引擎：availableEngines 含 MiMo 入口、音色走预置表', () async {
    final container = makeContainer();
    final engines = await controller(container).availableEngines();
    expect(engines.any((e) => e.name == kMimoTtsEngine), isTrue);
    final voices = await controller(
      container,
    ).availableVoices(engine: kMimoTtsEngine);
    expect(voices.map((v) => v.name), contains('冰糖'));
    expect(voices.map((v) => v.name), contains('mimo_default'));
  });

  test('云端引擎：逐句经 MiMo 合成并播放（含预取）', () async {
    final requests = <String>[];
    final played = <int>[];
    MimoVoicePlayer.debugPlayOverride = (wav) async {
      played.add(wav.length);
      await Future<void>.delayed(Duration.zero);
      return true;
    };
    final container = makeContainer();
    controller(container).debugInjectMimo(
      client: _FakeMimoClient(requests),
      apiKeyLoader: () async => 'test-key',
    );
    await controller(container).start(
      settings: const TtsSettings(engine: kMimoTtsEngine, voiceName: '冰糖'),
      bookId: 'b1',
      bookTitle: '测试的书',
      chapters: [_chapterOf(_chapter, 0)],
      chapterIdx: 0,
    );
    await pumpLoop();

    // 三句全部合成（voice=冰糖），播放了三次
    expect(requests, hasLength(3));
    expect(requests.first, '冰糖|第一句话。');
    expect(played, hasLength(3));
    expect(container.read(ttsPlaybackProvider).status, TtsPlaybackStatus.idle);
    expect(container.read(ttsPlaybackProvider).error, isNull);
  });

  test('中英混排朗读：MiMo 云端按句切换中文 / 英文音色', () async {
    final requests = <String>[];
    MimoVoicePlayer.debugPlayOverride = (wav) async {
      await Future<void>.delayed(Duration.zero);
      return true;
    };
    final container = makeContainer();
    controller(container).debugInjectMimo(
      client: _FakeMimoClient(requests),
      apiKeyLoader: () async => 'test-key',
    );
    await controller(container).start(
      settings: const TtsSettings(engine: kMimoTtsEngine, voiceName: '冰糖'),
      bookId: 'b1',
      bookTitle: '测试的书',
      chapters: [_chapterOf('第一句话。Hello world. 第三句话。', 0)],
      chapterIdx: 0,
    );
    await pumpLoop();

    expect(requests, contains('冰糖|第一句话。'));
    expect(requests, contains('Mia|Hello world.'));
    expect(requests, contains('冰糖|第三句话。'));
    expect(requests, isNot(contains('冰糖|Hello world.')));
    expect(container.read(ttsPlaybackProvider).status, TtsPlaybackStatus.idle);
    expect(container.read(ttsPlaybackProvider).error, isNull);
  });

  test('关闭中英混排：MiMo 云端全程使用所选音色', () async {
    final requests = <String>[];
    MimoVoicePlayer.debugPlayOverride = (wav) async {
      await Future<void>.delayed(Duration.zero);
      return true;
    };
    final container = makeContainer();
    controller(container).debugInjectMimo(
      client: _FakeMimoClient(requests),
      apiKeyLoader: () async => 'test-key',
    );
    await controller(container).start(
      settings: const TtsSettings(
        engine: kMimoTtsEngine,
        voiceName: '冰糖',
        mixedLanguage: false,
      ),
      bookId: 'b1',
      bookTitle: '测试的书',
      chapters: [_chapterOf('第一句话。Hello world.', 0)],
      chapterIdx: 0,
    );
    await pumpLoop();

    expect(requests, contains('冰糖|第一句话。'));
    expect(requests, contains('冰糖|Hello world.'));
    expect(requests, isNot(contains('Mia|Hello world.')));
    expect(container.read(ttsPlaybackProvider).status, TtsPlaybackStatus.idle);
  });

  test('云端引擎：切音色从当前句重新读', () async {
    final requests = <String>[];
    MimoVoicePlayer.debugPlayOverride = (wav) async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return true;
    };
    final container = makeContainer();
    controller(container).debugInjectMimo(
      client: _FakeMimoClient(requests),
      apiKeyLoader: () async => 'test-key',
    );
    await controller(container).start(
      settings: const TtsSettings(engine: kMimoTtsEngine, voiceName: '冰糖'),
      bookId: 'b1',
      bookTitle: '测试的书',
      chapters: [_chapterOf(_chapter, 0)],
      chapterIdx: 0,
    );
    // 第一句播到一半切音色（茉莉）
    await Future<void>.delayed(const Duration(milliseconds: 120));
    await controller(container).changeVoice(name: '茉莉', locale: '中文');
    await Future<void>.delayed(const Duration(milliseconds: 1500));

    // 从当前句（第一句）用新音色重新合成，并把剩余读完
    expect(requests.contains('茉莉|第一句话。'), isTrue);
    expect(requests.contains('茉莉|第三句话。'), isTrue);
    expect(container.read(ttsPlaybackProvider).status, TtsPlaybackStatus.idle);
  });

  test('云端引擎未配 API Key：start 失败并提示配置', () async {
    final container = makeContainer();
    controller(container).debugInjectMimo(apiKeyLoader: () async => null);
    await controller(container).start(
      settings: const TtsSettings(engine: kMimoTtsEngine),
      bookId: 'b1',
      bookTitle: '测试的书',
      chapters: [_chapterOf(_chapter, 0)],
      chapterIdx: 0,
    );
    expect(container.read(ttsPlaybackProvider).status, TtsPlaybackStatus.idle);
    expect(container.read(ttsPlaybackProvider).error, contains('API Key'));
  });

  test('云端引擎：当前句播放时预取后续句子，句间不重复请求', () async {
    final requests = <String>[];
    // 模拟「音频较长」：每句播 300ms，给预取留观察窗口
    MimoVoicePlayer.debugPlayOverride = (wav) async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return true;
    };
    final container = makeContainer();
    controller(container).debugInjectMimo(
      client: _FakeMimoClient(requests),
      apiKeyLoader: () async => 'test-key',
    );
    await controller(container).start(
      settings: const TtsSettings(engine: kMimoTtsEngine, voiceName: '冰糖'),
      bookId: 'b1',
      bookTitle: '测试的书',
      chapters: [_chapterOf(_chapter, 0)],
      chapterIdx: 0,
    );

    // 第一句还在播（300ms）时，第二句应该已经被预取请求了
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(requests, contains('冰糖|第二句话。'));

    // 播完全章：三句各合成一次，没有重复请求
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(container.read(ttsPlaybackProvider).status, TtsPlaybackStatus.idle);
    expect(requests, hasLength(3));
  });

  test('云端引擎：句间合成空窗按「上一句」直接切到上一句', () async {
    final requests = <String>[];
    MimoVoicePlayer.debugPlayOverride = (wav) async => true; // 拿到即播完
    final container = makeContainer();
    controller(container).debugInjectMimo(
      client: _FakeMimoClient(
        requests,
        delayFor: (text) async {
          // 第三句合成放慢：制造「上一句刚播完、下一句还在合成」的空窗
          if (text == '第三句话。') {
            await Future<void>.delayed(const Duration(milliseconds: 500));
          }
        },
      ),
      apiKeyLoader: () async => 'test-key',
    );
    await controller(container).start(
      settings: const TtsSettings(engine: kMimoTtsEngine, voiceName: '冰糖'),
      bookId: 'b1',
      bookTitle: '测试的书',
      chapters: [_chapterOf(_chapter, 0)],
      chapterIdx: 0,
    );

    // 前两句已播完、第三句还在合成：「正在读」仍停在刚播完的第二句，
    // 不提前跳到还没出声的第三句
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(container.read(ttsPlaybackProvider).index, 1);
    expect(container.read(ttsPlaybackProvider).currentText, '第二句话。');

    // 空窗里点一次「上一句」：goToSentence 同步把「正在读」切到第一句
    // （旧行为会先把刚播完的第二句从头重读一遍，要再点一次才切过去）
    await controller(container).previousSentence();
    expect(container.read(ttsPlaybackProvider).index, 0);
    expect(container.read(ttsPlaybackProvider).currentText, '第一句话。');

    // 之后正常把本章读完，不出错
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(container.read(ttsPlaybackProvider).status, TtsPlaybackStatus.idle);
    expect(container.read(ttsPlaybackProvider).error, isNull);
  });

  // ---- 不断播（v3.13.0）：真机上「听书总是断开」的几个来源 ----

  group('不断播', () {
    test('跳句：旧句的取消事件晚于 stop 返回，不会把新句判成失败', () async {
      // flutter_tts 把引擎的 onStop 转成 speak.onCancel，而且晚于 stop 的
      // 返回值才到 Dart。不等它就发新句，这条取消会把**新句**判成失败——
      // 真机上点上一句/下一句立刻「朗读中断」。
      autoComplete = false;
      final container = makeContainer();
      await startSystem(container);
      await pumpLoop();

      await controller(container).goToSentence(2);
      await pumpLoop();

      final state = container.read(ttsPlaybackProvider);
      expect(state.status, TtsPlaybackStatus.playing);
      expect(state.error, isNull);
      expect(state.currentText, '第三句话。');
      expect(spoken.last, '第三句话。');
    });

    test('跳句：引擎迟迟不回取消回执时，迟到的取消被丢弃', () async {
      autoComplete = false;
      cancelOnStop = false; // 等回执超时
      staleCancelAfterNextSpeak = true; // 新句发出后旧句的取消才到
      final container = makeContainer();
      await startSystem(container);
      await pumpLoop();

      await controller(container).goToSentence(2);
      // 让迟到的取消、新句的 onStart 都送到
      await pumpLoop();
      await pumpLoop();

      final state = container.read(ttsPlaybackProvider);
      expect(state.status, TtsPlaybackStatus.playing);
      expect(state.error, isNull);
      expect(state.currentText, '第三句话。');
    });

    test('连点跳句只保留最后一次：不起多个朗读循环互相打断', () async {
      autoComplete = false;
      final container = makeContainer();
      await startSystem(container);
      await pumpLoop();

      // 拖进度时的典型形态：上一次还没等完停播回执，下一次跳转就来了
      unawaited(controller(container).goToSentence(1));
      unawaited(controller(container).goToSentence(2));
      await pumpLoop();

      final state = container.read(ttsPlaybackProvider);
      expect(state.status, TtsPlaybackStatus.playing);
      expect(state.error, isNull);
      expect(state.index, 2);
      // 中间那句没被读出来，最后一句只发了一次播报
      expect(spoken, isNot(contains('第二句话。')));
      expect(spoken.where((s) => s == '第三句话。'), hasLength(1));
    });

    test('引擎意外取消当前句：自动重试同一句，不报错', () async {
      autoComplete = false;
      final container = makeContainer();
      await startSystem(container);
      await pumpLoop();
      expect(spoken, ['第一句话。']);

      // 音频焦点被别的应用抢走 / 引擎服务被回收：当前句被取消
      pending--;
      emit('speak.onCancel');
      await pumpLoop();

      final state = container.read(ttsPlaybackProvider);
      expect(state.status, TtsPlaybackStatus.playing);
      expect(state.error, isNull);
      expect(spoken, ['第一句话。', '第一句话。']);
    });

    test('引擎报错也重试；连续失败耗尽重试才停下并报错', () async {
      autoComplete = false;
      cancelEverySpeak = true;
      TtsPlayback.debugRetryDelays = const <Duration>[
        Duration.zero,
        Duration.zero,
      ];
      final container = makeContainer();
      await startSystem(container);
      await pumpLoop();
      await pumpLoop();

      // 1 次 + 2 次重试
      expect(spoken, hasLength(3));
      final state = container.read(ttsPlaybackProvider);
      expect(state.status, TtsPlaybackStatus.idle);
      expect(state.error, isNotNull);
    });

    test('阅读页跳页抛异常不影响朗读循环', () async {
      final container = makeContainer();
      controller(container).bindReader(
        // 阅读页正在关闭 / 视图已卸载时跳页可能抛异常
        onJump: (_, __) => throw StateError('page gone'),
        onFinishedAll: () {},
      );
      await startSystem(container);
      await pumpLoop();

      // 原来异常会直接打断主循环：卡在第一句、界面却还显示朗读中
      expect(spoken, hasLength(3));
      final state = container.read(ttsPlaybackProvider);
      expect(state.status, TtsPlaybackStatus.idle);
      expect(state.error, isNull);
    });
  });

  // ---- 定时停止 ----

  group('定时停止', () {
    setUp(() {
      TtsPlayback.debugSleepTimerScale = (_) =>
          const Duration(milliseconds: 300);
      TtsPlayback.debugSleepTickInterval = const Duration(milliseconds: 20);
    });

    test('倒计时显示：m:ss，满一小时 h:mm:ss，向上取整到秒', () {
      expect(
        formatSleepRemaining(const Duration(minutes: 12, seconds: 34)),
        '12:34',
      );
      expect(
        formatSleepRemaining(const Duration(hours: 1, seconds: 5)),
        '1:00:05',
      );
      // 剩 0.4 秒显示 0:01，而不是停在 0:00
      expect(formatSleepRemaining(const Duration(milliseconds: 400)), '0:01');
      expect(formatSleepRemaining(Duration.zero), '0:00');
    });

    test('开始朗读即倒计时，到点停止', () async {
      autoComplete = false;
      final container = makeContainer();
      await startSystem(
        container,
        settings: const TtsSettings(timerMinutes: 5),
      );
      final tts = controller(container);
      expect(tts.remaining.value, const Duration(milliseconds: 300));

      await Future<void>.delayed(const Duration(milliseconds: 120));
      final mid = tts.remaining.value!;
      expect(mid.inMilliseconds, lessThan(300));
      expect(mid.inMilliseconds, greaterThan(0));
      expect(
        container.read(ttsPlaybackProvider).status,
        TtsPlaybackStatus.playing,
      );

      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(
        container.read(ttsPlaybackProvider).status,
        TtsPlaybackStatus.idle,
      );
      expect(tts.remaining.value, isNull);
    });

    test('朗读中选定时立即生效；选「关」取消', () async {
      autoComplete = false;
      final container = makeContainer();
      await startSystem(container);
      final tts = controller(container);
      expect(tts.remaining.value, isNull);

      // 原来只写设置、不起计时：选了「5 分」倒计时根本不走，界面也不显示
      tts.applySleepTimer(5);
      expect(tts.remaining.value, const Duration(milliseconds: 300));

      tts.applySleepTimer(0);
      expect(tts.remaining.value, isNull);
      await pumpLoop();
      expect(
        container.read(ttsPlaybackProvider).status,
        TtsPlaybackStatus.playing,
      );
    });

    test('暂停时倒计时停走，继续后接着走；跳句不重置', () async {
      autoComplete = false;
      final container = makeContainer();
      await startSystem(
        container,
        settings: const TtsSettings(timerMinutes: 15),
      );
      final tts = controller(container);
      await Future<void>.delayed(const Duration(milliseconds: 100));

      await tts.pause();
      final held = tts.remaining.value!;
      expect(held.inMilliseconds, lessThan(300));
      expect(held.inMilliseconds, greaterThan(150));
      // 暂停期间不走
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(tts.remaining.value, held);

      await tts.resume();
      // 跳句不重置倒计时（原来每次跳句都重新计时）
      await tts.goToSentence(1);
      expect(
        tts.remaining.value!.inMilliseconds,
        lessThanOrEqualTo(held.inMilliseconds),
      );

      // 从剩下的时间接着走完，到点停止
      await Future<void>.delayed(held + const Duration(milliseconds: 150));
      expect(
        container.read(ttsPlaybackProvider).status,
        TtsPlaybackStatus.idle,
      );
      expect(tts.remaining.value, isNull);
    });

    test('没在朗读时选定时：不报错，下次开始朗读才计时', () async {
      final container = makeContainer();
      controller(container).applySleepTimer(5);
      expect(controller(container).remaining.value, isNull);
    });
  });

  group('火山引擎云端', () {
    test('availableEngines 含火山引擎入口、音色走预置表', () async {
      final container = makeContainer();
      final engines = await controller(container).availableEngines();
      expect(engines.any((e) => e.name == kVolcengineTtsEngine), isTrue);

      final voices = await controller(
        container,
      ).availableVoices(engine: kVolcengineTtsEngine);
      expect(voices, isNotEmpty);
      expect(voices.first.name, kVolcengineVoices.first.name);
    });

    test('逐句经火山引擎合成并播放', () async {
      final container = makeContainer();
      final ctrl = controller(container);
      final requested = <String>[];
      final fakeClient = VolcengineTtsClient(
        config: const VolcengineTtsConfig(appId: 'app', token: 'tok'),
        post: (_, __, body) async {
          final req = body['request'] as Map<String, dynamic>;
          requested.add(req['text'] as String);
          return <String, dynamic>{
            'code': 3000,
            'message': 'Success',
            'data': base64Encode(<int>[0x49, 0x44, 0x33, 1, 2, 3]),
          };
        },
      );
      final played = <int>[];
      MimoVoicePlayer.debugPlayOverride = (bytes) async {
        played.add(bytes.length);
        await Future<void>.delayed(Duration.zero);
        return true;
      };
      addTearDown(() => MimoVoicePlayer.debugPlayOverride = null);
      ctrl.debugInjectVolcengine(
        client: fakeClient,
        configLoader: () async =>
            const VolcengineTtsConfig(appId: 'app', token: 'tok'),
      );

      await ctrl.start(
        settings: TtsSettings(
          engine: kVolcengineTtsEngine,
          voiceName: kVolcengineVoices.first.name,
        ),
        bookId: 'b1',
        bookTitle: '书',
        chapters: <NativeChapter>[_chapterOf(_chapter, 0)],
        chapterIdx: 0,
      );
      await pumpLoop();

      expect(requested, contains('第一句话。'));
      expect(played.length, 3);
      expect(ctrl.state.status, TtsPlaybackStatus.idle);
      expect(ctrl.state.error, isNull);
    });

    test('中英混排朗读：火山引擎按句切换中文 / 英文音色', () async {
      final container = makeContainer();
      final ctrl = controller(container);
      final requested = <String>[];
      final fakeClient = VolcengineTtsClient(
        config: const VolcengineTtsConfig(appId: 'app', token: 'tok'),
        post: (_, __, body) async {
          final req = body['request'] as Map<String, dynamic>;
          final audio = body['audio'] as Map<String, dynamic>;
          requested.add('${audio['voice_type']}|${req['text']}');
          return <String, dynamic>{
            'code': 3000,
            'message': 'Success',
            'data': base64Encode(<int>[0x49, 0x44, 0x33, 1, 2, 3]),
          };
        },
      );
      MimoVoicePlayer.debugPlayOverride = (bytes) async {
        await Future<void>.delayed(Duration.zero);
        return true;
      };
      addTearDown(() => MimoVoicePlayer.debugPlayOverride = null);
      ctrl.debugInjectVolcengine(
        client: fakeClient,
        configLoader: () async =>
            const VolcengineTtsConfig(appId: 'app', token: 'tok'),
      );

      await ctrl.start(
        settings: TtsSettings(
          engine: kVolcengineTtsEngine,
          voiceName: kVolcengineVoices.first.name,
        ),
        bookId: 'b1',
        bookTitle: '书',
        chapters: <NativeChapter>[_chapterOf('第一句话。Hello world.', 0)],
        chapterIdx: 0,
      );
      await pumpLoop();

      expect(requested, contains('${kVolcengineVoices.first.name}|第一句话。'));
      expect(requested, contains('BV504_streaming|Hello world.'));
      expect(ctrl.state.status, TtsPlaybackStatus.idle);
      expect(ctrl.state.error, isNull);
    });

    test('未配火山引擎凭据：start 失败并提示配置', () async {
      final container = makeContainer();
      final ctrl = controller(container);
      ctrl.debugInjectVolcengine(configLoader: () async => null);

      await ctrl.start(
        settings: const TtsSettings(engine: kVolcengineTtsEngine),
        bookId: 'b1',
        bookTitle: '书',
        chapters: <NativeChapter>[_chapterOf(_chapter, 0)],
        chapterIdx: 0,
      );

      expect(ctrl.state.status, TtsPlaybackStatus.idle);
      expect(ctrl.state.error, contains('火山引擎'));
    });

    test('开始听书时按设置的 bgmId 联动背景音乐起停', () async {
      final events = <(String, String?)>[];
      BgmPlayer.debugPlayOverride = (kind, source) async {
        events.add((kind, source));
      };
      addTearDown(() => BgmPlayer.debugPlayOverride = null);

      final container = makeContainer();
      final ctrl = controller(container);
      MimoVoicePlayer.debugPlayOverride = (_) async {
        await Future<void>.delayed(Duration.zero);
        return true;
      };
      addTearDown(() => MimoVoicePlayer.debugPlayOverride = null);
      ctrl.debugInjectMimo(
        client: _FakeMimoClient(<String>[]),
        apiKeyLoader: () async => 'k',
      );

      await ctrl.start(
        settings: const TtsSettings(
          engine: kMimoTtsEngine,
          voiceName: '冰糖',
          bgmId: 'builtin-rain',
          bgmVolume: 0.5,
        ),
        bookId: 'b1',
        bookTitle: '书',
        chapters: <NativeChapter>[_chapterOf(_chapter, 0)],
        chapterIdx: 0,
      );
      await pumpLoop();

      expect(events, contains(('play', 'music/bgm-rain.mp3')));
      expect(events.last.$1, 'stop');
    });
  });
}
