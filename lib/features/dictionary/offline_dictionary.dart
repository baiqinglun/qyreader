/// 离线词典：本地导入词典文件、规范化查询与持久化存储。
///
/// 支持的词典格式：
/// - JSON 对象：`{"词": "释义"}` 或 `{"词": {"pinyin": "...", "definition": "..."}}`
/// - JSON 数组：`[{"word": "...", "pinyin": "...", "explanation": "..."}]`
///   （兼容 `ci` / `headword` / `term` 以及新华字典 `word.json` / `ci.json` 字段）
/// - TSV / CSV：每行 `词<TAB>拼音<TAB>释义` 或 `词,释义`，首个表头行自动跳过
///
/// 词典保存在应用支持目录 `dictionary/library.json`，不参与云同步。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 单个词典条目。
@immutable
class DictionaryEntry {
  const DictionaryEntry({
    required this.word,
    required this.definition,
    this.pinyin = '',
    this.source = '',
  });

  final String word;
  final String pinyin;
  final String definition;
  final String source;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'word': word,
    'pinyin': pinyin,
    'definition': definition,
    'source': source,
  };

  static DictionaryEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final word = raw['word'];
    final definition = raw['definition'];
    if (word is! String || word.trim().isEmpty) return null;
    if (definition is! String || definition.trim().isEmpty) return null;
    return DictionaryEntry(
      word: word.trim(),
      pinyin: raw['pinyin'] is String ? (raw['pinyin'] as String).trim() : '',
      definition: definition.trim(),
      source: raw['source'] is String ? (raw['source'] as String).trim() : '',
    );
  }
}

/// 词典格式错误（消息可直接展示给用户）。
class DictionaryImportException implements Exception {
  const DictionaryImportException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 导入文件大小上限（新华字典 word.json 约 27 MB，留一点余量）。
const int kMaxDictionaryBytes = 32 * 1024 * 1024;

final RegExp _trimPunct = RegExp(
  r"""^[\s，。！？；：、“”‘’《》〈〉「」『』【】（）()\[\]{}.,!?;:"'…—\-~·]+|[\s，。！？；：、“”‘’《》〈〉「」『』【】（）()\[\]{}.,!?;:"'…—\-~·]+$""",
);

/// 查询规范化：去首尾标点空白、去内部空白、英文转小写。
String dictionaryQueryKey(String raw) {
  var value = raw.trim();
  value = value.replaceAll(_trimPunct, '');
  value = value.replaceAll(RegExp(r'\s+'), '');
  return value.toLowerCase();
}

String _firstString(Map<dynamic, dynamic> map, List<String> keys) {
  for (final key in keys) {
    final value = map[key];
    if (value is String && value.trim().isNotEmpty) return value.trim();
    if (value is num) return '$value';
  }
  return '';
}

String _definitionOf(Map<dynamic, dynamic> map) {
  final parts = <String>[];
  void add(Object? value) {
    if (value is String && value.trim().isNotEmpty) {
      final text = value.trim();
      if (!parts.contains(text)) parts.add(text);
    } else if (value is List) {
      for (final item in value) {
        add(item);
      }
    } else if (value is Map) {
      add(value['text'] ?? value['definition'] ?? value['meaning']);
    }
  }

  add(
    map['explanation'] ??
        map['definition'] ??
        map['meaning'] ??
        map['translation'] ??
        map['def'] ??
        map['gloss'] ??
        map['content'],
  );
  if (parts.isEmpty && map['senses'] is List) add(map['senses']);
  final derivation = _firstString(map, const ['derivation']);
  if (derivation.isNotEmpty) add('出处：$derivation');
  final example = _firstString(map, const ['example']);
  if (example.isNotEmpty) add('例句：$example');
  return parts.join('\n');
}

List<DictionaryEntry> _entryFromMap(
  Map<dynamic, dynamic> map,
  String source, {
  String? fallbackWord,
}) {
  // 支持 {"word": {...}} / {"entries": [...]} 包装层
  final nested = map['entries'] ?? map['words'] ?? map['data'];
  if (fallbackWord == null && nested is List) {
    return _parseList(nested, source);
  }
  final word = _firstString(map, const [
    'word',
    'ci',
    'headword',
    'term',
    'name',
    'key',
  ]).ifEmpty(fallbackWord ?? '');
  if (word.isEmpty) return const [];
  final pinyin = _firstString(map, const [
    'pinyin',
    'phonetic',
    'pronunciation',
  ]);
  final definition = _definitionOf(map);
  if (definition.isEmpty) return const [];
  return [
    DictionaryEntry(
      word: word,
      pinyin: pinyin,
      definition: definition,
      source: source,
    ),
  ];
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}

List<DictionaryEntry> _parseList(List<dynamic> list, String source) {
  final out = <DictionaryEntry>[];
  for (final item in list) {
    if (item is Map) {
      out.addAll(_entryFromMap(item, source));
    } else if (item is List && item.length >= 2) {
      final word = item.first is String ? (item.first as String).trim() : '';
      if (word.isEmpty) continue;
      String pinyin = '';
      String definition;
      if (item.length >= 3) {
        pinyin = item[1] is String ? (item[1] as String).trim() : '';
        definition = item
            .skip(2)
            .map((e) => '$e'.trim())
            .where((e) => e.isNotEmpty)
            .join(' ');
      } else {
        definition = '${item[1]}'.trim();
      }
      if (definition.isEmpty) continue;
      out.add(
        DictionaryEntry(
          word: word,
          pinyin: pinyin,
          definition: definition,
          source: source,
        ),
      );
    }
  }
  return out;
}

List<String> _splitCsvLine(String line) {
  final out = <String>[];
  final buffer = StringBuffer();
  var quoted = false;
  for (var i = 0; i < line.length; i++) {
    final ch = line[i];
    if (ch == '"') {
      if (quoted && i + 1 < line.length && line[i + 1] == '"') {
        buffer.write('"');
        i++;
      } else {
        quoted = !quoted;
      }
    } else if (ch == ',' && !quoted) {
      out.add(buffer.toString());
      buffer.clear();
    } else {
      buffer.write(ch);
    }
  }
  out.add(buffer.toString());
  return out;
}

String _cleanField(String raw) {
  var value = raw.trim();
  if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
    value = value.substring(1, value.length - 1).replaceAll('""', '"');
  }
  return value.trim();
}

/// 解析一份词典文本；格式无效或没有条目时抛 [DictionaryImportException]。
List<DictionaryEntry> parseDictionaryText(String text, {String source = ''}) {
  var content = text.trim();
  if (content.startsWith('\uFEFF')) content = content.substring(1);
  if (content.isEmpty) {
    throw const DictionaryImportException('词典文件是空的');
  }
  final entries = <DictionaryEntry>[];
  if (content.startsWith('{') || content.startsWith('[')) {
    Object? decoded;
    try {
      decoded = jsonDecode(content);
    } catch (_) {
      throw const DictionaryImportException('JSON 词典格式无法解析');
    }
    if (decoded is List) {
      entries.addAll(_parseList(decoded, source));
    } else if (decoded is Map) {
      final wrapped = decoded['entries'] ?? decoded['words'] ?? decoded['data'];
      if (wrapped is List) {
        entries.addAll(_parseList(wrapped, source));
      } else {
        decoded.forEach((key, value) {
          if (key is! String) return;
          if (value is String) {
            final definition = value.trim();
            if (key.trim().isNotEmpty && definition.isNotEmpty) {
              entries.add(
                DictionaryEntry(
                  word: key.trim(),
                  definition: definition,
                  source: source,
                ),
              );
            }
          } else if (value is Map) {
            entries.addAll(
              _entryFromMap(value, source, fallbackWord: key.trim()),
            );
          } else if (value is List) {
            final definition = _definitionOf({'definition': value});
            if (definition.isNotEmpty) {
              entries.add(
                DictionaryEntry(
                  word: key.trim(),
                  definition: definition,
                  source: source,
                ),
              );
            }
          }
        });
      }
    }
  } else {
    final lines = const LineSplitter().convert(content);
    final hasTab = content.contains('\t');
    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final fields = hasTab
          ? line.split('\t').map(_cleanField).toList()
          : _splitCsvLine(line).map(_cleanField).toList();
      if (fields.length < 2) continue;
      final word = fields[0];
      if (word.isEmpty) continue;
      final lower = word.toLowerCase();
      if (const {
        'word',
        'headword',
        'term',
        'ci',
        '词',
        '词语',
        '汉字',
      }.contains(lower)) {
        continue;
      }
      String pinyin = '';
      String definition;
      if (fields.length >= 3) {
        pinyin = fields[1];
        definition = fields.skip(2).where((e) => e.isNotEmpty).join(' ');
      } else {
        definition = fields[1];
      }
      if (definition.isEmpty) continue;
      entries.add(
        DictionaryEntry(
          word: word,
          pinyin: pinyin,
          definition: definition,
          source: source,
        ),
      );
    }
  }
  if (entries.isEmpty) {
    throw const DictionaryImportException('没有解析到词条：请检查文件格式（JSON / TSV / CSV）');
  }
  return entries;
}

/// 纯内存离线词典查询（精确 → 前缀 → 包含）。
class OfflineDictionary {
  OfflineDictionary(Iterable<DictionaryEntry> entries)
    : entries = List.unmodifiable(entries),
      _byKey = <String, List<DictionaryEntry>>{} {
    for (final entry in this.entries) {
      final key = dictionaryQueryKey(entry.word);
      if (key.isEmpty) continue;
      _byKey.putIfAbsent(key, () => <DictionaryEntry>[]).add(entry);
    }
  }

  final List<DictionaryEntry> entries;
  final Map<String, List<DictionaryEntry>> _byKey;

  List<DictionaryEntry> lookup(String raw, {int limit = 30}) {
    final key = dictionaryQueryKey(raw);
    if (key.isEmpty) return const <DictionaryEntry>[];
    final out = <DictionaryEntry>[];
    final exact = _byKey[key];
    if (exact != null) out.addAll(exact.take(limit));
    if (out.length < limit) {
      for (final entry in entries) {
        if (out.length >= limit) break;
        final entryKey = dictionaryQueryKey(entry.word);
        if (entryKey == key) continue;
        if (entryKey.startsWith(key)) out.add(entry);
      }
    }
    if (out.isNotEmpty) return List.unmodifiable(out);
    final contains = <DictionaryEntry>[];
    for (final entry in entries) {
      if (dictionaryQueryKey(entry.word).contains(key)) {
        contains.add(entry);
        if (contains.length >= limit) break;
      }
    }
    return List.unmodifiable(contains);
  }
}

/// 词典控制器状态。
@immutable
class DictionaryState {
  const DictionaryState({
    this.entries = const <DictionaryEntry>[],
    this.sources = const <String>[],
    this.loaded = false,
    this.busy = false,
    this.error,
  });

  final List<DictionaryEntry> entries;
  final List<String> sources;
  final bool loaded;
  final bool busy;
  final String? error;

  DictionaryState copyWith({
    List<DictionaryEntry>? entries,
    List<String>? sources,
    bool? loaded,
    bool? busy,
    String? error,
    bool clearError = false,
  }) => DictionaryState(
    entries: entries ?? this.entries,
    sources: sources ?? this.sources,
    loaded: loaded ?? this.loaded,
    busy: busy ?? this.busy,
    error: clearError ? null : (error ?? this.error),
  );
}

/// 词典目录：`<应用支持目录>/dictionary`。
Future<Directory> dictionaryDir() async {
  final base = await getApplicationSupportDirectory();
  final dir = Directory(p.join(base.path, 'dictionary'));
  if (!await dir.exists()) await dir.create(recursive: true);
  return dir;
}

/// 离线词典控制器。
final offlineDictionaryProvider =
    NotifierProvider<OfflineDictionaryController, DictionaryState>(
      OfflineDictionaryController.new,
    );

class OfflineDictionaryController extends Notifier<DictionaryState> {
  static const String _fileName = 'library.json';

  Completer<void>? _loading;

  @override
  DictionaryState build() {
    final completer = Completer<void>();
    _loading = completer;
    unawaited(_restore(completer));
    return const DictionaryState();
  }

  Future<void> _restore(Completer<void> completer) async {
    try {
      final entries = await _readEntries();
      state = DictionaryState(
        entries: entries,
        sources: _sourcesOf(entries),
        loaded: true,
      );
    } catch (e) {
      state = DictionaryState(loaded: true, error: '读取离线词典失败：$e');
    } finally {
      if (!completer.isCompleted) completer.complete();
      if (identical(_loading, completer)) _loading = null;
    }
  }

  Future<void> ensureLoaded() async {
    if (state.loaded) return;
    await (_loading?.future ?? _reload());
  }

  Future<void> reload() => _reload();

  Future<void> _reload() async {
    final entries = await _readEntries();
    state = DictionaryState(
      entries: entries,
      sources: _sourcesOf(entries),
      loaded: true,
    );
  }

  Future<List<DictionaryEntry>> _readEntries() async {
    try {
      final dir = await dictionaryDir();
      final file = File(p.join(dir.path, _fileName));
      if (!await file.exists()) return const <DictionaryEntry>[];
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['entries'] is! List) {
        return const <DictionaryEntry>[];
      }
      final out = <DictionaryEntry>[];
      for (final item in decoded['entries'] as List) {
        final entry = DictionaryEntry.fromJson(item);
        if (entry != null) out.add(entry);
      }
      return out;
    } catch (_) {
      return const <DictionaryEntry>[];
    }
  }

  static List<String> _sourcesOf(List<DictionaryEntry> entries) {
    final set = <String>{};
    for (final entry in entries) {
      if (entry.source.isNotEmpty) set.add(entry.source);
    }
    final list = set.toList()..sort();
    return List.unmodifiable(list);
  }

  Future<void> _writeEntries(List<DictionaryEntry> entries) async {
    final dir = await dictionaryDir();
    final file = File(p.join(dir.path, _fileName));
    final payload = jsonEncode(<String, dynamic>{
      'version': 1,
      'entries': [for (final e in entries) e.toJson()],
    });
    await file.writeAsString(payload, flush: true);
  }

  /// 从文件导入词典；返回导入词条数量。抛 [DictionaryImportException]。
  Future<int> importFromFile(String path, {String? sourceName}) async {
    await ensureLoaded();
    final file = File(path);
    if (!await file.exists()) {
      throw const DictionaryImportException('找不到词典文件');
    }
    final length = await file.length();
    if (length > kMaxDictionaryBytes) {
      throw const DictionaryImportException('词典文件过大（上限 32 MB）');
    }
    String text;
    try {
      text = await file.readAsString();
    } catch (_) {
      throw const DictionaryImportException('无法读取词典文件，请确认是 UTF-8 文本');
    }
    final rawSource = (sourceName ?? p.basename(path)).trim();
    final source = rawSource.isEmpty ? '未命名词典' : rawSource;
    final parsed = parseDictionaryText(text, source: source);
    state = state.copyWith(busy: true, clearError: true);
    try {
      final previous = [
        for (final entry in state.entries)
          if (entry.source != source) entry,
      ];
      final merged = <DictionaryEntry>[
        ...previous,
        for (final entry in parsed)
          DictionaryEntry(
            word: entry.word,
            pinyin: entry.pinyin,
            definition: entry.definition,
            source: source,
          ),
      ];
      await _writeEntries(merged);
      state = DictionaryState(
        entries: List.unmodifiable(merged),
        sources: _sourcesOf(merged),
        loaded: true,
      );
      return parsed.length;
    } catch (e) {
      state = state.copyWith(busy: false, error: '保存词典失败：$e');
      throw DictionaryImportException('保存词典失败：$e');
    }
  }

  /// 删除某个来源的词典。
  Future<void> removeSource(String source) async {
    await ensureLoaded();
    final next = [
      for (final entry in state.entries)
        if (entry.source != source) entry,
    ];
    await _writeEntries(next);
    state = DictionaryState(
      entries: List.unmodifiable(next),
      sources: _sourcesOf(next),
      loaded: true,
    );
  }

  /// 清空全部离线词典。
  Future<void> clearAll() async {
    await ensureLoaded();
    try {
      final dir = await dictionaryDir();
      final file = File(p.join(dir.path, _fileName));
      if (await file.exists()) await file.delete();
    } catch (_) {}
    state = const DictionaryState(loaded: true);
  }

  /// 查询词条（按来源排序，最多 [limit] 条）。
  Future<List<DictionaryEntry>> lookup(String query, {int limit = 30}) async {
    await ensureLoaded();
    return OfflineDictionary(state.entries).lookup(query, limit: limit);
  }

  int countForSource(String source) =>
      state.entries.where((entry) => entry.source == source).length;
}
