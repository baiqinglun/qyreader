import 'package:flutter/foundation.dart' show listEquals;

import 'book.dart';

/// 一批整理建议里的一本书（向后兼容旧版仅含分类的记录，同时支持多字段操作）。
class AiBatchItem {
  const AiBatchItem({
    required this.bookId,
    required this.title,
    required this.from,
    required this.to,
    this.newTitle,
    this.fromAuthor,
    this.toAuthor,
    this.fromTags,
    this.toTags,
    this.fromReadStatus,
    this.toReadStatus,
    this.fromRating,
    this.toRating,
    this.fromFavorite,
    this.toFavorite,
    this.fromPinned,
    this.toPinned,
  });

  /// 书籍 id。
  final String bookId;

  /// 原书名（展示与历史还原用）。
  final String title;

  /// 当前分类（null = 未分类）。
  final String? from;

  /// 建议分类（空串表示不改分类）。
  final String to;

  /// 建议新书名（null = 不改）。
  final String? newTitle;

  /// 原作者 / 建议作者（toAuthor == null 表示不改）。
  final String? fromAuthor;
  final String? toAuthor;

  /// 原标签 / 建议标签（toTags == null 表示不改）。
  final List<String>? fromTags;
  final List<String>? toTags;

  /// 原阅读状态 / 建议阅读状态（BookReadStatus.name；toReadStatus == null 表示不改）。
  final String? fromReadStatus;
  final String? toReadStatus;

  /// 原评分 / 建议评分（toRating == null 表示不改）。
  final int? fromRating;
  final int? toRating;

  /// 原收藏 / 建议收藏（toFavorite == null 表示不改）。
  final bool? fromFavorite;
  final bool? toFavorite;

  /// 原置顶 / 建议置顶（toPinned == null 表示不改）。
  final bool? fromPinned;
  final bool? toPinned;

  bool get categoryChanged => to.isNotEmpty && (from ?? '') != to;
  bool get titleChanged =>
      newTitle != null && newTitle!.isNotEmpty && newTitle != title;
  bool get authorChanged => toAuthor != null && (fromAuthor ?? '') != toAuthor;
  bool get tagsChanged {
    if (toTags == null) return false;
    return !listEquals(fromTags ?? const <String>[], toTags);
  }

  bool get readStatusChanged =>
      toReadStatus != null && toReadStatus != fromReadStatus;
  bool get ratingChanged => toRating != null && toRating != (fromRating ?? 0);
  bool get favoriteChanged =>
      toFavorite != null && toFavorite != (fromFavorite ?? false);
  bool get pinnedChanged =>
      toPinned != null && toPinned != (fromPinned ?? false);

  /// 审批可能晚于手动编辑或另一张卡。只核对本次要写入的字段。
  bool stillMatches(Book book) =>
      (!categoryChanged || book.category == from) &&
      (!titleChanged || book.title == title) &&
      (!authorChanged || (book.author ?? '') == (fromAuthor ?? '')) &&
      (!tagsChanged || listEquals(book.tags, fromTags ?? const <String>[])) &&
      (!readStatusChanged || book.readStatus.name == fromReadStatus) &&
      (!ratingChanged || (book.rating ?? 0) == (fromRating ?? 0)) &&
      (!favoriteChanged || book.isFavorite == fromFavorite) &&
      (!pinnedChanged || (book.pinnedAt != null) == fromPinned);

  /// 任意字段与当前状态不同（需要用户决定）。
  bool get changed =>
      categoryChanged ||
      titleChanged ||
      authorChanged ||
      tagsChanged ||
      readStatusChanged ||
      ratingChanged ||
      favoriteChanged ||
      pinnedChanged;

  /// 面向用户的逐字段变更描述列表。
  List<String> get changeDescriptions {
    final out = <String>[];
    if (categoryChanged) out.add('分类：${from ?? '未分类'} → $to');
    if (titleChanged) out.add('书名：$title → $newTitle');
    if (authorChanged) {
      out.add(
        '作者：${(fromAuthor ?? '').isEmpty ? '未知' : fromAuthor} → ${toAuthor!.isEmpty ? '清除' : toAuthor}',
      );
    }
    if (tagsChanged) {
      final previous = fromTags ?? const <String>[];
      out.add(
        '标签：${previous.isEmpty ? '无' : previous.join('、')} → ${toTags!.isEmpty ? '清空' : toTags!.join('、')}',
      );
    }
    if (readStatusChanged) out.add('状态：${_statusText(toReadStatus!)}');
    if (ratingChanged) out.add('评分：${toRating == 0 ? '清除' : '$toRating 星'}');
    if (favoriteChanged) out.add(toFavorite! ? '设为收藏' : '取消收藏');
    if (pinnedChanged) out.add(toPinned! ? '设为置顶' : '取消置顶');
    return out;
  }

  static String _statusText(String name) => switch (name) {
    'unread' => '未读',
    'reading' => '在读',
    'finished' => '已读',
    'dropped' => '弃读',
    _ => name,
  };

  /// 序列化。
  Map<String, Object?> toJson() => <String, Object?>{
    'bookId': bookId,
    'title': title,
    'from': from,
    'to': to,
    if (newTitle != null) 'newTitle': newTitle,
    if (fromAuthor != null) 'fromAuthor': fromAuthor,
    if (toAuthor != null) 'toAuthor': toAuthor,
    if (fromTags != null) 'fromTags': fromTags,
    if (toTags != null) 'toTags': toTags,
    if (fromReadStatus != null) 'fromReadStatus': fromReadStatus,
    if (toReadStatus != null) 'toReadStatus': toReadStatus,
    if (fromRating != null) 'fromRating': fromRating,
    if (toRating != null) 'toRating': toRating,
    if (fromFavorite != null) 'fromFavorite': fromFavorite,
    if (toFavorite != null) 'toFavorite': toFavorite,
    if (fromPinned != null) 'fromPinned': fromPinned,
    if (toPinned != null) 'toPinned': toPinned,
  };

  /// 反序列化（字段缺失时回退空值，历史记录可容忍）。
  factory AiBatchItem.fromJson(Map<String, Object?> json) => AiBatchItem(
    bookId: json['bookId'] as String? ?? '',
    title: json['title'] as String? ?? '',
    from: json['from'] as String?,
    to: json['to'] as String? ?? '',
    newTitle: json['newTitle'] as String?,
    fromAuthor: json['fromAuthor'] as String?,
    toAuthor: json['toAuthor'] as String?,
    fromTags: (json['fromTags'] as List?)?.whereType<String>().toList(),
    toTags: (json['toTags'] as List?)?.whereType<String>().toList(),
    fromReadStatus: json['fromReadStatus'] as String?,
    toReadStatus: json['toReadStatus'] as String?,
    fromRating: (json['fromRating'] as num?)?.toInt(),
    toRating: (json['toRating'] as num?)?.toInt(),
    fromFavorite: json['fromFavorite'] as bool?,
    toFavorite: json['toFavorite'] as bool?,
    fromPinned: json['fromPinned'] as bool?,
    toPinned: json['toPinned'] as bool?,
  );
}
