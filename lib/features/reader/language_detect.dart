/// 阅读辅助使用的轻量文字语言判断（中文 / 英文为主的拉丁文字）。
///
/// 不依赖网络或模型：按汉字数量与拉丁字母数量做启发式判断，供「中英混排
/// 朗读」自动切换语言/音色与「划词翻译」选择默认目标语言使用。
library;

/// 文字主要语言。
enum TextLanguage {
  /// 中文（汉字占主导）。
  chinese,

  /// 英文 / 拉丁字母文字。
  english,

  /// 没有可判断的字母（纯数字、标点等）。
  other,
}

/// 是否为汉字（含扩展区与兼容区）。
bool isHanRune(int rune) =>
    (rune >= 0x4E00 && rune <= 0x9FFF) ||
    (rune >= 0x3400 && rune <= 0x4DBF) ||
    (rune >= 0xF900 && rune <= 0xFAFF) ||
    (rune >= 0x20000 && rune <= 0x2A6DF);

/// 是否为拉丁字母（含常见带音标字母）。
bool isLatinRune(int rune) =>
    (rune >= 0x41 && rune <= 0x5A) ||
    (rune >= 0x61 && rune <= 0x7A) ||
    (rune >= 0x00C0 && rune <= 0x024F);

/// 判断一段文本的主要语言。
///
/// 中英混排时：只要英文没有压倒性多于中文（超过 3 倍），就按中文处理，
/// 例如「请使用 Flutter 的 Riverpod 状态管理」仍读中文；而「The word 你好
/// means hello」这类英文句子按英文处理。
TextLanguage detectTextLanguage(String text) {
  var han = 0;
  var latin = 0;
  for (final rune in text.runes) {
    if (isHanRune(rune)) {
      han++;
    } else if (isLatinRune(rune)) {
      latin++;
    }
  }
  if (han == 0 && latin == 0) return TextLanguage.other;
  if (han == 0) return TextLanguage.english;
  if (latin == 0) return TextLanguage.chinese;
  return latin > han * 3 ? TextLanguage.english : TextLanguage.chinese;
}

/// 划词翻译的默认目标语言：中文选英文，其余默认译为中文。
String defaultTranslationTarget(String text) =>
    detectTextLanguage(text) == TextLanguage.chinese ? '英文' : '中文';
