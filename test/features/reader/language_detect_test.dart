import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/reader/language_detect.dart';

void main() {
  test('detectTextLanguage：中文 / 英文 / 混排与无字母文本', () {
    expect(detectTextLanguage('第一句话。'), TextLanguage.chinese);
    expect(detectTextLanguage('Hello world.'), TextLanguage.english);
    expect(detectTextLanguage('1234 !? ……'), TextLanguage.other);
    // 中文句子夹英文术语仍按中文处理
    expect(
      detectTextLanguage('请使用 Flutter 的 Riverpod 状态管理'),
      TextLanguage.chinese,
    );
    // 英文句子夹少量中文仍按英文处理
    expect(
      detectTextLanguage('The word 你好 means hello.'),
      TextLanguage.english,
    );
    // 中英双语各半默认中文
    expect(detectTextLanguage('Hello 世界'), TextLanguage.chinese);
  });

  test('defaultTranslationTarget：中文译英文，其余译中文', () {
    expect(defaultTranslationTarget('这是一段中文。'), '英文');
    expect(defaultTranslationTarget('This is English.'), '中文');
    expect(defaultTranslationTarget('Bonjour le monde'), '中文');
    expect(defaultTranslationTarget('……'), '中文');
  });
}
