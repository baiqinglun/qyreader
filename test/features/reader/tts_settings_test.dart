/// TTS 设置序列化单测。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:qy_reader/features/reader/tts/tts_settings.dart';

void main() {
  test('toMap / fromMap 往返一致', () {
    const s = TtsSettings(
      rate: 1.5,
      engine: 'com.xiaomi.mimo.tts',
      voiceName: 'cmn-cn-x-ssa-server',
      voiceLocale: 'zh-CN',
      timerMinutes: 15,
      bgmId: 'builtin-rain',
      bgmVolume: 0.4,
      mixedLanguage: false,
    );
    final back = ttsSettingsFromMap(ttsSettingsToMap(s));
    expect(back.rate, 1.5);
    expect(back.engine, 'com.xiaomi.mimo.tts');
    expect(back.voiceName, 'cmn-cn-x-ssa-server');
    expect(back.voiceLocale, 'zh-CN');
    expect(back.timerMinutes, 15);
    expect(back.bgmId, 'builtin-rain');
    expect(back.bgmVolume, 0.4);
    expect(back.mixedLanguage, isFalse);

    const withPrompt = TtsSettings(stylePrompt: '平缓讲故事');
    expect(
      ttsSettingsFromMap(ttsSettingsToMap(withPrompt)).stylePrompt,
      '平缓讲故事',
    );
  });

  test('effectiveTtsStylePrompt：null 走默认平缓讲故事，空串关闭，自定义透传', () {
    expect(effectiveTtsStylePrompt(null), kDefaultTtsStylePrompt);
    expect(kDefaultTtsStylePrompt, contains('平缓'));
    expect(kDefaultTtsStylePrompt, contains('讲故事'));
    expect(kDefaultTtsStylePrompt, contains('音量平稳'));
    expect(effectiveTtsStylePrompt('   '), isNull);
    expect(effectiveTtsStylePrompt(' 低沉舒缓 '), '低沉舒缓');
  });

  test('脏值兜底：倍速夹紧、非法定时归零、背景音乐音量夹紧', () {
    expect(ttsSettingsFromMap({'rate': 5.0}).rate, 2.0);
    expect(ttsSettingsFromMap({'rate': 0.1}).rate, 0.5);
    expect(ttsSettingsFromMap({'timerMinutes': 7}).timerMinutes, 0);
    expect(ttsSettingsFromMap({'timerMinutes': 30}).timerMinutes, 30);
    expect(ttsSettingsFromMap({'timerMinutes': 90}).timerMinutes, 90);
    expect(ttsSettingsFromMap({}).rate, 1.0);
    // 背景音乐：缺省 = 无音乐 + 30% 音量；脏值夹紧到 0..1
    expect(ttsSettingsFromMap({}).bgmId, isNull);
    expect(ttsSettingsFromMap({}).bgmVolume, 0.3);
    expect(ttsSettingsFromMap({'bgmVolume': 5}).bgmVolume, 1.0);
    expect(ttsSettingsFromMap({'bgmVolume': -1}).bgmVolume, 0.0);
    // 中英混排朗读默认开启；旧设置缺字段也按开启处理
    expect(ttsSettingsFromMap({}).mixedLanguage, isTrue);
    expect(ttsSettingsFromMap({'mixedLanguage': false}).mixedLanguage, isFalse);
  });
}
