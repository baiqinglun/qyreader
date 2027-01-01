/// TTS 切句与高亮数据（原生的「句子」= 章索引 + 字符区间）。
///
/// 全局听书控制器（tts/tts_playback.dart）直接用这里的 [splitSentences]
/// 与 [TtsHighlight]；旧的 `NativeTtsSurface` 桥接层已随「控制器全局化」
/// 移除。
library;

/// 当前朗读高亮（章内字符区间）。
class TtsHighlight {
  const TtsHighlight({
    required this.chapterIndex,
    required this.start,
    required this.end,
  });

  /// 章序号。
  final int chapterIndex;

  /// 起点（章内字符偏移）。
  final int start;

  /// 终点（不含）。
  final int end;

  @override
  bool operator ==(Object other) =>
      other is TtsHighlight &&
      other.chapterIndex == chapterIndex &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(chapterIndex, start, end);
}

/// 句末标点（中文与全角 / 英文问叹号；英文句点单独按下文规则判断）。
const String _sentenceEnds = '。！？!?…';

/// 英文常见缩写：其后句点不算句末（Mr. / Dr. / e.g. 等）。
const Set<String> _asciiAbbreviations = <String>{
  'mr',
  'mrs',
  'ms',
  'dr',
  'prof',
  'sr',
  'jr',
  'st',
  'vs',
  'etc',
  'e.g',
  'i.e',
  'no',
  'fig',
  'eq',
  'vol',
  'ch',
  'p',
  'pp',
  'inc',
  'ltd',
  'co',
};

bool _isAsciiLetter(int code) =>
    (code >= 0x41 && code <= 0x5A) || (code >= 0x61 && code <= 0x7A);

bool _isAsciiDigit(int code) => code >= 0x30 && code <= 0x39;

/// 英文句点是否应作为句末标点：排除小数 / 版本号、域名、缩写与单字母首字母。
bool _isEnglishPeriodEnd(String text, int index) {
  if (index + 1 < text.length) {
    final nextCode = text.codeUnitAt(index + 1);
    final prevCode = index > 0 ? text.codeUnitAt(index - 1) : 0;
    if (_isAsciiDigit(prevCode) && _isAsciiDigit(nextCode)) return false;
    // 后面紧跟字母 / 数字（example.com、3.14、U.S）不是句末
    if (_isAsciiLetter(nextCode) || _isAsciiDigit(nextCode)) return false;
  }
  var start = index - 1;
  while (start >= 0) {
    final c = text.codeUnitAt(start);
    if (_isAsciiLetter(c) || c == 0x2E) {
      start--;
    } else {
      break;
    }
  }
  final token = text.substring(start + 1, index).toLowerCase();
  if (_asciiAbbreviations.contains(token)) return false;
  // 单字母首字母（J. K. Rowling）或 U.S / e.g 这类带点缩写
  if (RegExp(r'^[a-z]$').hasMatch(token)) return false;
  if (RegExp(r'^([a-z]\.)+[a-z]?$').hasMatch(token)) return false;
  if (index + 1 >= text.length) return true;
  final nextRune = text.substring(index + 1).runes.first;
  if (nextRune >= 0x4E00 && nextRune <= 0x9FFF) return true;
  return text[index + 1].trim().isEmpty ||
      _sentenceClosers.contains(text[index + 1]);
}

/// 句末标点后的收尾字符：闭合引号 / 括号 / 书名号等要并回本句，
/// 否则 `你说："很好吃。"` 闭合引号会被切成下一"句"（只有半个引号）。
const String _sentenceClosers =
    '\'"\u2019\u201d\u300d\u300f\u3009\u300b'
    '\u3011\u3015\u301b\u3017\uff09\uff3d\uff5d>)\\]}';

/// 把一章正文切成句子（保留标点，区间连续）。
List<({int start, int end, String text})> splitSentences(String text) {
  final out = <({int start, int end, String text})>[];
  var start = 0;
  for (var i = 0; i < text.length; i++) {
    final isEnd =
        _sentenceEnds.contains(text[i]) ||
        (text[i] == '.' && _isEnglishPeriodEnd(text, i));
    if (isEnd) {
      // 连续标点（？！… / ...）并到同一句
      var end = i + 1;
      while (end < text.length &&
          (_sentenceEnds.contains(text[end]) || text[end] == '.')) {
        end++;
      }
      // 闭合引号/括号跟句末标点并回同一句；引号后如果还有句末标点
      // （如 `。"…`）继续吞（引号与标点的交错顺序不定）
      while (true) {
        while (end < text.length && _sentenceClosers.contains(text[end])) {
          end++;
        }
        if (end < text.length &&
            (_sentenceEnds.contains(text[end]) || text[end] == '.')) {
          end++;
          continue;
        }
        break;
      }
      final seg = text.substring(start, end);
      if (seg.trim().isNotEmpty) {
        out.add((start: start, end: end, text: seg.trim()));
      }
      start = end;
      i = end - 1;
    }
  }
  if (start < text.length) {
    final seg = text.substring(start);
    if (seg.trim().isNotEmpty) {
      out.add((start: start, end: text.length, text: seg.trim()));
    }
  }
  return out;
}
