/// AI 返回的分类与书架整理建议校验。
library;

import 'dart:convert';

import '../../../domain/entities/book.dart';

/// 一条已校验的分类建议。
class AiCategorySuggestion {
  const AiCategorySuggestion({required this.bookId, required this.category});

  final String bookId;
  final String category;
}

/// 一条已校验的多字段书籍操作建议（支持分类、标签、书名、作者、状态、评分、收藏、置顶）。
class AiBookPlanItem {
  const AiBookPlanItem({
    required this.bookId,
    this.category,
    this.tags,
    this.title,
    this.author,
    this.readStatus,
    this.rating,
    this.favorite,
    this.pinned,
  });

  final String bookId;
  final String? category;
  final List<String>? tags;
  final String? title;
  final String? author;
  final BookReadStatus? readStatus;
  final int? rating;
  final bool? favorite;
  final bool? pinned;

  bool get hasAnyChange =>
      category != null ||
      tags != null ||
      title != null ||
      author != null ||
      readStatus != null ||
      rating != null ||
      favorite != null ||
      pinned != null;
}

/// 去掉模型可能包裹的 ```json ... ``` 代码块围栏。
String _stripCodeFence(String raw) {
  final trimmed = raw.trim();
  if (!trimmed.startsWith('```')) return trimmed;
  final firstNewline = trimmed.indexOf('\n');
  if (firstNewline == -1) return trimmed;
  final lastFence = trimmed.lastIndexOf('```');
  if (lastFence <= firstNewline) return trimmed;
  return trimmed.substring(firstNewline + 1, lastFence).trim();
}

/// 普通问答保持原文；模型在用户要求修改书架时可转入审批流程。
String? parseShelfPlanIntent(String response) {
  final raw = _stripCodeFence(response);
  if (!raw.startsWith('{')) return null;
  try {
    final value = jsonDecode(raw);
    if (value is Map && value['organizeShelf'] is String) {
      return value['organizeShelf'] as String;
    }
  } on FormatException {
    // 普通回答也可能含有 JSON 示例。
  }
  return null;
}

/// 严格校验多字段整理方案输出，任何无效项都使整批失效。
List<AiBookPlanItem> parseAiBookPlanSuggestions(
  String response,
  Set<String> allowedBookIds,
) {
  final Object? decoded = jsonDecode(_stripCodeFence(response));
  if (decoded is! Map<String, dynamic> || decoded['suggestions'] is! List) {
    throw const FormatException('缺少建议列表');
  }
  final seen = <String>{};
  final result = <AiBookPlanItem>[];
  for (final Object? raw in decoded['suggestions'] as List) {
    if (raw is! Map<String, dynamic> || raw['bookId'] is! String) {
      throw const FormatException('建议格式错误');
    }
    final id = raw['bookId'] as String;
    if (!allowedBookIds.contains(id) || !seen.add(id)) {
      throw const FormatException('书籍不存在或重复');
    }

    String? readStr(String key, {int maxLen = 100}) {
      final v = raw[key];
      if (v == null) return null;
      if (v is! String) throw FormatException('$key 格式错误');
      final t = v.trim();
      if (t.length > maxLen) throw FormatException('$key 过长');
      return t;
    }

    final category = readStr('category', maxLen: 20);
    final title = readStr('title', maxLen: 120);
    final author = readStr('author', maxLen: 60);

    List<String>? tags;
    if (raw['tags'] != null) {
      if (raw['tags'] is! List) throw const FormatException('tags 格式错误');
      final unique = <String>{};
      for (final tag in raw['tags'] as List) {
        if (tag is! String || tag.trim().isEmpty || tag.trim().length > 20) {
          throw const FormatException('标签需为 1 至 20 字的文本');
        }
        unique.add(tag.trim());
      }
      if (unique.length > 12) throw const FormatException('每本书最多 12 个标签');
      tags = unique.toList();
    }

    BookReadStatus? readStatus;
    if (raw['readStatus'] != null) {
      final s = raw['readStatus'];
      if (s is! String) throw const FormatException('readStatus 格式错误');
      readStatus = switch (s.trim()) {
        'unread' || '未读' => BookReadStatus.unread,
        'reading' || '在读' => BookReadStatus.reading,
        'finished' || '已读' => BookReadStatus.finished,
        'dropped' || 'abandoned' || '弃读' => BookReadStatus.dropped,
        _ => throw const FormatException('readStatus 无效'),
      };
    }

    int? rating;
    if (raw['rating'] != null) {
      final r = raw['rating'];
      if (r is! num) throw const FormatException('rating 格式错误');
      rating = r.toInt().clamp(0, 5);
    }

    bool? readBool(String key) {
      final v = raw[key];
      if (v == null) return null;
      if (v is! bool) throw FormatException('$key 格式错误');
      return v;
    }

    final item = AiBookPlanItem(
      bookId: id,
      category: category != null && category.isEmpty ? null : category,
      tags: tags,
      title: title != null && title.isEmpty ? null : title,
      author: author,
      readStatus: readStatus,
      rating: rating,
      favorite: readBool('favorite'),
      pinned: readBool('pinned'),
    );
    result.add(item);
  }
  return result;
}

/// 严格校验模型输出，任何无效项都使整批失效。
List<AiCategorySuggestion> parseAiCategorySuggestions(
  String response,
  Set<String> allowedBookIds,
) {
  final Object? decoded = jsonDecode(_stripCodeFence(response));
  if (decoded is! Map<String, dynamic> || decoded['suggestions'] is! List) {
    throw const FormatException('缺少分类建议列表');
  }
  final seen = <String>{};
  final result = <AiCategorySuggestion>[];
  for (final Object? item in decoded['suggestions'] as List) {
    if (item is! Map<String, dynamic> ||
        item['bookId'] is! String ||
        item['category'] is! String) {
      throw const FormatException('分类建议格式错误');
    }
    final id = item['bookId'] as String;
    final category = (item['category'] as String).trim();
    if (!allowedBookIds.contains(id) || !seen.add(id)) {
      throw const FormatException('书籍不存在或重复');
    }
    if (category.isEmpty || category.length > 20) {
      throw const FormatException('分类名称无效');
    }
    result.add(AiCategorySuggestion(bookId: id, category: category));
  }
  return result;
}
