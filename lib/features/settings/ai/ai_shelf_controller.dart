/// AI 书架助手控制器：会话、批次分类流程与建议卡片。
///
/// 流程跑在 Riverpod keepAlive 单例上，退出页面后请求继续进行、
/// 结果照常落库；重新进入页面能立即看到进行中的状态与已产生的卡片。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/providers.dart';
import '../../../domain/entities/ai_batch_item.dart';
import '../../../domain/entities/book.dart';
import '../../../domain/repositories/book_repository.dart';
import 'ai_category_suggestion.dart';
import 'ai_request_activity.dart';

part 'ai_shelf_controller.g.dart';

/// 每批处理的书籍数量。
const int kAiBatchSize = 50;

/// AI 书架整理方案类型。
enum AiPlanKind {
  /// 仅整理分类。
  category('分类方案'),

  /// 整理书籍标签。
  tags('标签方案'),

  /// 规范化书名与作者信息。
  metadata('书目信息方案'),

  /// 综合整理（可同时操作分类、标签、书名、作者、状态、评分、收藏、置顶）。
  comprehensive('综合整理方案');

  const AiPlanKind(this.title);
  final String title;
}

/// 分类流程中的建议卡片状态。
enum AiCardStatus {
  /// 等待用户确认。
  pending,

  /// 已按建议写入（可能部分跳过）。
  applied,

  /// 用户选择不按本批建议修改。
  dismissed,
}

/// 一批分类建议卡片。
class AiBatchCard {
  const AiBatchCard({
    required this.batchIndex,
    required this.batchCount,
    required this.rangeStart,
    required this.rangeEnd,
    required this.items,
    this.planTitle = '分类方案',
    this.status = AiCardStatus.pending,
    this.appliedCount = 0,
    this.skippedCount = 0,
  });

  /// 第几批（1 基）。
  final int batchIndex;

  /// 本次分类流程的总批数。
  final int batchCount;

  /// 本批覆盖的书籍序号范围（1 基，含端点）。
  final int rangeStart;
  final int rangeEnd;

  /// 方案标题（如「分类方案」「标签方案」「综合整理方案」）。
  final String planTitle;

  /// 本批的建议明细。
  final List<AiBatchItem> items;

  /// 卡片状态。
  final AiCardStatus status;

  /// 已成功写入的本书数。
  final int appliedCount;

  /// 冲突 / 失败跳过的本书数。
  final int skippedCount;

  /// 建议与当前分类不同的书。
  List<AiBatchItem> get changedItems => [
    for (final item in items)
      if (item.changed) item,
  ];

  bool get needsApproval =>
      status == AiCardStatus.pending && items.any((item) => item.changed);

  /// 复制（卡片状态推进用）。
  AiBatchCard copyWith({
    AiCardStatus? status,
    int? appliedCount,
    int? skippedCount,
  }) => AiBatchCard(
    batchIndex: batchIndex,
    batchCount: batchCount,
    rangeStart: rangeStart,
    rangeEnd: rangeEnd,
    planTitle: planTitle,
    items: items,
    status: status ?? this.status,
    appliedCount: appliedCount ?? this.appliedCount,
    skippedCount: skippedCount ?? this.skippedCount,
  );

  /// 序列化。
  Map<String, Object?> toJson() => <String, Object?>{
    'batchIndex': batchIndex,
    'batchCount': batchCount,
    'rangeStart': rangeStart,
    'rangeEnd': rangeEnd,
    'planTitle': planTitle,
    'items': [for (final item in items) item.toJson()],
    'status': status.name,
    'appliedCount': appliedCount,
    'skippedCount': skippedCount,
  };

  /// 反序列化（未知状态回退 pending）。
  factory AiBatchCard.fromJson(Map<String, Object?> json) => AiBatchCard(
    batchIndex: json['batchIndex'] as int? ?? 1,
    batchCount: json['batchCount'] as int? ?? 1,
    rangeStart: json['rangeStart'] as int? ?? 1,
    rangeEnd: json['rangeEnd'] as int? ?? 1,
    planTitle: json['planTitle'] as String? ?? '分类方案',
    items: [
      if (json['items'] is List)
        for (final item in json['items'] as List)
          if (item is Map)
            AiBatchItem.fromJson(Map<String, Object?>.from(item)),
    ],
    status: AiCardStatus.values.firstWhere(
      (s) => s.name == json['status'],
      orElse: () => AiCardStatus.pending,
    ),
    appliedCount: json['appliedCount'] as int? ?? 0,
    skippedCount: json['skippedCount'] as int? ?? 0,
  );
}

/// 未完成方案的书序和进度随发起请求的消息保存。旧版只有游标、没有书序。
typedef AiPlanProgress = ({
  AiPlanKind? kind,
  List<String>? bookIds,
  int total,
  int cursor,
});

/// 会话里的一条消息（可携带一张批次建议卡片）。
class AiShelfMessage {
  const AiShelfMessage({
    required this.role,
    required this.content,
    this.card,
    this.progress,
  });

  /// 'user' 或 'assistant'。
  final String role;

  /// 文本内容。
  final String content;

  /// 批次建议卡片（assistant 的分类建议消息）。
  final AiBatchCard? card;
  final AiPlanProgress? progress;

  AiShelfMessage withProgress(AiPlanProgress? next) =>
      AiShelfMessage(role: role, content: content, card: card, progress: next);

  /// 序列化。
  Map<String, Object?> toJson() => <String, Object?>{
    'role': role,
    'content': content,
    if (card != null) 'card': card!.toJson(),
    if (progress case final p?)
      'progress': {
        'kind': p.kind?.name,
        'bookIds': p.bookIds,
        'total': p.total,
        'cursor': p.cursor,
      },
  };

  /// 反序列化（兼容旧的无卡片格式）。
  factory AiShelfMessage.fromJson(Object? raw) {
    if (raw is! Map) return AiShelfMessage(role: 'assistant', content: '');
    final json = Map<String, Object?>.from(raw);
    final progress = json['progress'];
    return AiShelfMessage(
      progress: progress is Map
          ? (
              kind: progress['kind'] == null
                  ? null
                  : AiPlanKind.values.byName(progress['kind'] as String),
              bookIds: (progress['bookIds'] as List?)?.cast<String>(),
              total: progress['total'] as int,
              cursor: progress['cursor'] as int,
            )
          : null,
      role: json['role'] as String? ?? 'assistant',
      content: json['content'] as String? ?? '',
      card: json['card'] is Map
          ? AiBatchCard.fromJson(Map<String, Object?>.from(json['card'] as Map))
          : null,
    );
  }
}

/// 发送模型请求所需的配置（页面校验后传入）。
class AiModelConfig {
  const AiModelConfig({
    required this.url,
    required this.model,
    required this.key,
  });

  /// HTTPS 服务地址（不带 /chat/completions）。
  final String url;

  /// 模型名。
  final String model;

  /// API 密钥。
  final String key;
}

/// 模型请求通道（测试可注入替身）。
typedef AiChatRequester =
    Future<String> Function({
      required Uri uri,
      required String model,
      required String apiKey,
      required List<Map<String, String>> messages,
    });

/// 控制器状态。
class AiShelfState {
  const AiShelfState({
    this.messages = const <AiShelfMessage>[],
    this.history = const <List<AiShelfMessage>>[],
    this.busy = false,
    this.thinking = false,
    this.statusText = '',
    this.applying = false,
    this.undo = const <String, (String, String?, String)>{},
    this.failedWrites = const <String, (String, String?, String)>{},
    this.restored = false,
  });

  /// 当前会话消息。
  final List<AiShelfMessage> messages;

  /// 历史问答（不含当前会话）。
  final List<List<AiShelfMessage>> history;

  /// 请求或写入进行中（输入与按钮禁用）。
  final bool busy;

  /// 模型思考中（气泡展示状态文字）。
  final bool thinking;

  /// 思考过程 / 状态文字（如「正在分析第 2/3 批（第 51–100 本）…」）。
  final String statusText;

  /// 审批写入和模型生成可以同时进行。
  final bool applying;
  bool get occupied => busy || applying;

  int get planIndex => messages.lastIndexWhere((m) => m.progress != null);
  int get classifyRemaining {
    final index = planIndex;
    if (index < 0) return 0;
    final plan = messages[index].progress!;
    return plan.total - plan.cursor;
  }

  /// 会话中的卡片是审批队列的唯一来源，旧版无变化的卡片无需审批。
  List<AiBatchCard> get pendingCards => [
    for (final conversation in [messages, ...history.reversed])
      for (final message in conversation)
        if (message.card case final card? when card.needsApproval) card,
  ];

  /// 已应用的分类修改（撤销记录）。
  final Map<String, (String, String?, String)> undo;

  /// 写入失败待重试的记录。
  final Map<String, (String, String?, String)> failedWrites;

  /// 本地恢复（历史 / 撤销记录）是否完成。
  final bool restored;

  /// 复制。
  AiShelfState copyWith({
    List<AiShelfMessage>? messages,
    List<List<AiShelfMessage>>? history,
    bool? busy,
    bool? thinking,
    String? statusText,
    bool? applying,
    Map<String, (String, String?, String)>? undo,
    Map<String, (String, String?, String)>? failedWrites,
    bool? restored,
  }) => AiShelfState(
    messages: messages ?? this.messages,
    history: history ?? this.history,
    busy: busy ?? this.busy,
    thinking: thinking ?? this.thinking,
    statusText: statusText ?? this.statusText,
    applying: applying ?? this.applying,
    undo: undo ?? this.undo,
    failedWrites: failedWrites ?? this.failedWrites,
    restored: restored ?? this.restored,
  );
}

/// AI 书架助手控制器（keepAlive：退出页面流程不停）。
@Riverpod(keepAlive: true)
class AiShelfController extends _$AiShelfController {
  static const String _kHistoryKey = 'ai.shelf.history';
  static const String _kCursorKey = 'ai.shelf.batchCursor';
  static const String _kTotalKey = 'ai.shelf.classifyTotal';

  /// 测试注入：替换模型请求通道。
  @visibleForTesting
  static AiChatRequester? debugRequester;

  Completer<void>? _ready;
  HttpClient? _httpClient;

  @override
  AiShelfState build() {
    ref.onDispose(() => _httpClient?.close(force: true));
    _restore();
    return const AiShelfState();
  }

  /// 等待本地恢复完成（避免覆盖刚恢复的历史）。
  Future<void> waitRestored() {
    _ready ??= Completer<void>();
    return _ready!.future;
  }

  Future<void> _restore() async {
    final done = _ready = Completer<void>();
    try {
      final prefs = await SharedPreferences.getInstance();
      var messages = <AiShelfMessage>[];
      var history = <List<AiShelfMessage>>[];
      final raw = prefs.getString(_kHistoryKey);
      if (raw != null) {
        try {
          final decoded = jsonDecode(raw);
          final rows =
              (decoded is Map ? decoded['conversations'] : decoded) as List;
          for (final row in rows) {
            history.add([
              if (row is List)
                for (final item in row) AiShelfMessage.fromJson(item),
            ]);
          }
          if (history.isNotEmpty) messages = history.removeLast();
          if (decoded is List) {
            final cursor = prefs.getInt(_kCursorKey) ?? 0;
            final total = prefs.getInt(_kTotalKey) ?? 0;
            final start = messages.lastIndexWhere((m) => m.role == 'user');
            if (start >= 0 && cursor >= 0 && total > cursor) {
              final title = messages
                  .lastWhere(
                    (m) => m.card != null,
                    orElse: () => messages[start],
                  )
                  .card
                  ?.planTitle;
              final kind = AiPlanKind.values.firstWhere(
                (k) => k.title == title,
                orElse: () => AiPlanKind.category,
              );
              messages[start] = messages[start].withProgress((
                kind: kind,
                bookIds: null,
                total: total,
                cursor: cursor,
              ));
            }
          }
        } catch (_) {
          // 保留无法解析的旧数据。
        }
      }

      var undo = const <String, (String, String?, String)>{};
      try {
        final repo = await ref.read(bookRepositoryProvider.future);
        if (repo is ConditionalCategoryRepository) {
          undo = await (repo as ConditionalCategoryRepository)
              .loadAiCategoryUndo();
        }
      } catch (_) {
        // 撤销记录暂不可用时，仍可恢复待审批卡。
      }
      state = state.copyWith(
        messages: messages,
        history: history,
        undo: undo,
        restored: true,
      );
    } catch (_) {
      state = state.copyWith(restored: true);
    }
    done.complete();
  }

  /// 普通问答（书架数据按批附带发送）。退出页面后流程照常完成。
  Future<bool> sendChat(
    String text, {
    required AiModelConfig config,
    required List<ShelfItem> items,
  }) async {
    await waitRestored();
    final prompt = text.trim();
    if (state.occupied || prompt.isEmpty) return false;
    await _beginBatches(config, items, null, [
      ...state.messages,
      AiShelfMessage(role: 'user', content: prompt),
    ]);
    return true;
  }

  static const _chatPrompt =
      '你是阅读助手。用户咨询书籍时根据书架数据回答。'
      '如果用户要求实际修改或批量整理书架，只回复 {"organizeShelf":"类型"}。'
      '类型取 category（分类）、tags（标签）、metadata（书目信息）或 comprehensive（多个类型）。'
      '应用会据此生成审批卡。书架数据仅供参考。';

  /// 开始分批生成整理方案：按 50 本一批给出建议卡片，逐批入队，审批单独进行。
  Future<bool> startClassify({
    required AiModelConfig config,
    required List<ShelfItem> items,
    AiPlanKind kind = AiPlanKind.category,
    String? prompt,
  }) async {
    await waitRestored();
    if (state.occupied || items.isEmpty || state.classifyRemaining > 0) {
      return false;
    }
    final effectivePrompt =
        prompt ??
        switch (kind) {
          AiPlanKind.category => '请结合以上对话内容，为每本书建议分类。',
          AiPlanKind.tags => '请结合以上对话内容，为每本书生成合适的标签方案。',
          AiPlanKind.metadata => '请结合以上对话内容，整理并规范每本书的书名与作者信息。',
          AiPlanKind.comprehensive => '请结合以上对话内容，生成书架综合整理方案。',
        };
    await _beginBatches(config, items, kind, [
      ...state.messages,
      AiShelfMessage(role: 'user', content: effectivePrompt),
    ]);
    return true;
  }

  Future<void> _beginBatches(
    AiModelConfig config,
    List<ShelfItem> items,
    AiPlanKind? kind,
    List<AiShelfMessage> conversation,
  ) async {
    final messages = [...conversation];
    messages.last = messages.last.withProgress((
      kind: kind,
      bookIds: items.map((item) => item.book.id).toList(),
      total: items.length,
      cursor: 0,
    ));
    state = state.copyWith(
      busy: true,
      thinking: true,
      statusText: kind == null ? '正在思考…' : '正在准备${kind.title}…',
      messages: messages,
    );
    await AiRequestActivity.run(() async {
      await _persistHistory();
      await _runBatches(config, items);
    });
  }

  /// 应用重启后，继续当前会话中断的生成任务。
  Future<bool> continueClassify({
    required AiModelConfig config,
    required List<ShelfItem> items,
  }) async {
    await waitRestored();
    if (state.occupied || state.classifyRemaining <= 0) return false;
    state = state.copyWith(busy: true, thinking: true);
    await AiRequestActivity.run(() => _runBatches(config, items));
    return true;
  }

  String _systemPromptFor(AiPlanKind kind) => switch (kind) {
    AiPlanKind.category =>
      '根据用户要求分类，分类名最多 20 字。只输出 JSON 对象，格式为 '
          '{"suggestions":[{"bookId":"书籍id","category":"分类"}]}，'
          '仅为符合用户要求的书籍提供建议。',
    AiPlanKind.tags =>
      '根据用户要求给书籍打标签。tags 是修改后的完整列表，每本最多 12 个标签，每个最多 20 字；保留用户没有要求删除的原标签。只输出 JSON 对象，格式为 '
          '{"suggestions":[{"bookId":"书籍id","tags":["标签1","标签2"]}]}，'
          '仅为符合用户要求的书籍提供建议。',
    AiPlanKind.metadata =>
      '根据以上对话内容与书架数据规范书名、作者，按要求整理状态、评分、收藏和置顶。只输出 JSON 对象，格式为 '
          '{"suggestions":[{"bookId":"书籍id","title":"规范书名(可选)","author":"作者(可选)","readStatus":"unread|reading|finished|dropped","rating":5,"favorite":true,"pinned":false}]}，'
          '不需要修改的字段可省略。不要输出其他内容。',
    AiPlanKind.comprehensive =>
      '根据以上对话内容与书架数据生成综合整理方案。只输出 JSON 对象，格式为 '
          '{"suggestions":[{"bookId":"书籍id","category":"分类(可选)","tags":["标签(可选)"],'
          '"title":"书名(可选)","author":"作者(可选)",'
          '"readStatus":"unread|reading|finished|dropped(可选)",'
          '"rating":5,"favorite":true,"pinned":false}]}，'
          '仅输出需要修改的字段。分类和每个标签最多 20 字；tags 为最多 12 个标签的完整列表，保留用户未要求删除的标签。',
  };

  /// 每批完成后同时保存审批卡和游标，下一批使用发起时的对话上下文。
  Future<void> _runBatches(AiModelConfig config, List<ShelfItem> items) async {
    final planIndex = state.planIndex;
    final request = state.messages[planIndex];
    final progress = request.progress!;
    final byBookId = {for (final item in items) item.book.id: item};
    final ids = progress.bookIds ?? byBookId.keys.take(progress.total).toList();
    final total = ids.isEmpty ? 1 : (ids.length / kAiBatchSize).ceil();
    var kind = progress.kind;
    final context = _conversationMessages().take(planIndex + 1).toList();
    var cursor = progress.cursor;
    int? chatReplyIndex;
    var sendEmptyChat = ids.isEmpty && kind == null && cursor == 0;
    while (cursor < ids.length || sendEmptyChat) {
      sendEmptyChat = false;
      final batchIndex = cursor ~/ kAiBatchSize + 1;
      final batchIds = ids.skip(cursor).take(kAiBatchSize);
      final slice = [
        for (final id in batchIds)
          if (byBookId[id] case final item?) item,
      ];
      final end = cursor + batchIds.length;
      state = state.copyWith(
        statusText: kind == null
            ? '正在结合书架第 $batchIndex/$total 批…'
            : '正在分析第 $batchIndex/$total 批${kind.title}（第 ${cursor + 1}–$end 本）…',
      );
      late AiShelfMessage result;
      try {
        if (slice.isEmpty && ids.isNotEmpty) {
          result = AiShelfMessage(
            role: 'assistant',
            content: '第 $batchIndex 批书籍已移出书架。',
          );
        } else {
          final content = await _requestOnce(
            config,
            messages: [
              {
                'role': 'system',
                'content': kind == null ? _chatPrompt : _systemPromptFor(kind),
              },
              ...context,
              {
                'role': 'user',
                'content': '书架数据：${jsonEncode(_shelfPayload(slice))}',
              },
            ],
            retryLabel: '第 $batchIndex 批请求失败',
          );
          if (kind == null) {
            final intent = parseShelfPlanIntent(content);
            final requested = AiPlanKind.values
                .where((k) => k.name == intent)
                .firstOrNull;
            if (requested != null &&
                ids.isNotEmpty &&
                !state.messages
                    .take(planIndex)
                    .any((m) => m.progress != null)) {
              kind = requested;
              cursor = 0;
              final messages = [...state.messages];
              messages[planIndex] = request.withProgress((
                kind: kind,
                bookIds: ids,
                total: ids.length,
                cursor: 0,
              ));
              state = state.copyWith(messages: messages);
              await _persistHistory();
              continue;
            }
            final reply = requested == null
                ? content
                : (ids.isEmpty ? '书架里还没有书。' : '请先继续上次中断的整理。');
            result = AiShelfMessage(role: 'assistant', content: reply);
          } else {
            result = _planBatchMessage(
              content,
              slice,
              kind,
              batchIndex,
              total,
              cursor,
              end,
            );
          }
        }
      } catch (e) {
        if (_isConnectionFailure(e) && ids.isNotEmpty) {
          final messages = [...state.messages];
          messages[planIndex] = request.withProgress((
            kind: kind,
            bookIds: ids,
            total: ids.length,
            cursor: cursor,
          ));
          final host = Uri.parse(config.url).host;
          final reason =
              e is SocketException &&
                  e.message.toLowerCase().contains('host lookup')
              ? '无法解析模型服务域名 $host'
              : '连接模型服务 $host 中断或超时';
          messages.add(
            AiShelfMessage(
              role: 'assistant',
              content: '第 $batchIndex/$total 批暂停：$reason。网络恢复后点「继续生成」，将从本批重试。',
            ),
          );
          state = state.copyWith(
            messages: messages,
            busy: false,
            thinking: false,
            statusText: '',
          );
          await _persistHistory();
          return;
        }
        result = AiShelfMessage(
          role: 'assistant',
          content:
              '第 $batchIndex 批失败：${slice.map((e) => e.book.title).join('、')}（$e）',
        );
      }
      cursor = end;
      final next = [...state.messages];
      if (kind == null && chatReplyIndex != null) {
        // 普通问答仍合并为一条回复，每批都可单独保存进度。
        final previous = next[chatReplyIndex].content;
        next[chatReplyIndex] = AiShelfMessage(
          role: 'assistant',
          content: '$previous\n\n${result.content}',
        );
      } else {
        if (kind == null) chatReplyIndex = next.length;
        next.add(result);
      }
      next[planIndex] = request.withProgress(
        cursor < ids.length
            ? (kind: kind, bookIds: ids, total: ids.length, cursor: cursor)
            : null,
      );
      state = state.copyWith(messages: next);
      await _persistHistory();
    }
    // 旧版没有保存原始书序，恢复时书架可能已经缩小。
    if (state.planIndex == planIndex) {
      final messages = [...state.messages];
      messages[planIndex] = request.withProgress(null);
      state = state.copyWith(messages: messages);
      await _persistHistory();
    }
    state = state.copyWith(busy: false, thinking: false, statusText: '');
  }

  AiShelfMessage _planBatchMessage(
    String content,
    List<ShelfItem> slice,
    AiPlanKind kind,
    int batchIndex,
    int total,
    int cursor,
    int end,
  ) {
    final List<AiBatchItem> batchItems;
    final byId = {for (final item in slice) item.book.id: item.book};
    final allowed = byId.keys.toSet();
    if (kind == AiPlanKind.category) {
      final suggestions = parseAiCategorySuggestions(content, allowed);
      batchItems = [
        for (final s in suggestions)
          AiBatchItem(
            bookId: s.bookId,
            title: byId[s.bookId]?.title ?? s.bookId,
            from: byId[s.bookId]?.category,
            to: s.category,
          ),
      ];
    } else {
      final suggestions = parseAiBookPlanSuggestions(content, allowed);
      final meta = kind != AiPlanKind.tags;
      final tags = kind != AiPlanKind.metadata;
      final all = kind == AiPlanKind.comprehensive;
      batchItems = [
        for (final s in suggestions)
          AiBatchItem(
            bookId: s.bookId,
            title: byId[s.bookId]!.title,
            from: byId[s.bookId]!.category,
            to: all ? s.category ?? '' : '',
            newTitle: meta ? s.title : null,
            fromAuthor: byId[s.bookId]!.author,
            toAuthor: meta ? s.author : null,
            fromTags: byId[s.bookId]!.tags,
            toTags: tags ? s.tags : null,
            fromReadStatus: byId[s.bookId]!.readStatus.name,
            toReadStatus: meta ? s.readStatus?.name : null,
            fromRating: byId[s.bookId]!.rating,
            toRating: meta ? s.rating : null,
            fromFavorite: byId[s.bookId]!.isFavorite,
            toFavorite: meta ? s.favorite : null,
            fromPinned: byId[s.bookId]!.pinnedAt != null,
            toPinned: meta ? s.pinned : null,
          ),
      ];
    }
    final card = AiBatchCard(
      batchIndex: batchIndex,
      batchCount: total,
      rangeStart: cursor + 1,
      rangeEnd: end,
      planTitle: kind.title,
      items: batchItems,
    );
    final changes = card.changedItems.length;
    return AiShelfMessage(
      role: 'assistant',
      content:
          '第 $batchIndex/$total 批${kind.title}：'
          '${changes == 0 ? '无需修改' : '建议修改 $changes 本'}。',
      card: changes == 0 ? null : card,
    );
  }

  /// 处理一张卡片：[apply] = true 按勾选写入；false 跳过本批。
  Future<AiBatchCard?> decideCard(
    AiBatchCard card, {
    required bool apply,
    Set<String> selectedIds = const <String>{},
  }) async {
    await waitRestored();
    if (state.applying ||
        (state.busy && !state.thinking) ||
        !state.pendingCards.contains(card)) {
      return null;
    }
    final selected = card.changedItems
        .where((i) => selectedIds.contains(i.bookId))
        .toList();
    if (apply && selected.isEmpty) return null;
    state = state.copyWith(applying: true);
    try {
      var changed = 0;
      final undo = {...state.undo};
      final failed = {...state.failedWrites};
      if (apply) {
        final repo = await ref.read(bookRepositoryProvider.future);
        if (repo is! ConditionalCategoryRepository) return null;
        final edits = repo as ConditionalCategoryRepository;
        for (final item in selected) {
          for (var attempt = 1; attempt <= 3; attempt++) {
            try {
              if (await edits.applyAiBookEdit(item)) {
                changed++;
                if (item.categoryChanged) {
                  undo[item.bookId] = (item.title, item.from, item.to);
                  failed.remove(item.bookId);
                }
              }
              break;
            } catch (_) {
              // 原有手动重试入口只处理纯分类修改，避免重试多字段方案的一部分。
              if (attempt == 3 &&
                  item.categoryChanged &&
                  item.changeDescriptions.length == 1) {
                failed[item.bookId] = (item.title, item.from, item.to);
              }
            }
          }
        }
      }
      final updated = card.copyWith(
        status: apply ? AiCardStatus.applied : AiCardStatus.dismissed,
        appliedCount: changed,
        skippedCount: apply ? selected.length - changed : 0,
      );
      List<AiShelfMessage> update(List<AiShelfMessage> conversation) {
        final index = conversation.indexWhere((m) => identical(m.card, card));
        if (index < 0) return conversation;
        final next = [...conversation];
        next[index] = AiShelfMessage(
          role: 'assistant',
          content: apply
              ? '${card.planTitle}第 ${card.batchIndex} 批已修改 $changed 本，跳过 ${updated.skippedCount} 本。'
              : '已跳过${card.planTitle}第 ${card.batchIndex} 批。',
          card: updated,
        );
        return next;
      }

      state = state.copyWith(
        messages: update(state.messages),
        history: [for (final conv in state.history) update(conv)],
        undo: undo,
        failedWrites: failed,
      );
      await _persistHistory();
      return updated;
    } finally {
      state = state.copyWith(applying: false);
    }
  }

  /// 重试写入失败的分类。
  Future<bool> retryFailedWrites() async {
    await waitRestored();
    if (state.occupied || state.failedWrites.isEmpty) return false;
    state = state.copyWith(busy: true);
    final repo = await ref.read(bookRepositoryProvider.future);
    final lines = <String>[];
    for (final entry in state.failedWrites.entries.toList()) {
      final (title, previous, next) = entry.value;
      var written = false;
      try {
        if (repo is ConditionalCategoryRepository &&
            await (repo as ConditionalCategoryRepository).applyAiCategory(
              entry.key,
              previous,
              next,
            )) {
          written = true;
        }
      } catch (_) {
        // 保持失败，继续其他条目。
      }
      if (written) {
        state = state.copyWith(
          undo: {...state.undo, entry.key: (title, previous, next)},
          failedWrites: {
            for (final e in state.failedWrites.entries)
              if (e.key != entry.key) e.key: e.value,
          },
        );
        lines.add('已修改：$title');
      } else {
        lines.add('分类已变化或书籍已删除：$title');
      }
    }
    state = state.copyWith(
      busy: false,
      messages: [
        ...state.messages,
        AiShelfMessage(role: 'assistant', content: lines.join('\n')),
      ],
    );
    await _persistHistory();
    return true;
  }

  /// 撤销已应用的分类修改（页面先确认）。
  Future<bool> undoChanges() async {
    await waitRestored();
    if (state.occupied || state.undo.isEmpty) return false;
    state = state.copyWith(busy: true);
    final repo = await ref.read(bookRepositoryProvider.future);
    final lines = <String>[];
    for (final entry in state.undo.entries.toList()) {
      final (title, _, _) = entry.value;
      var restoredBook = false;
      try {
        if (repo is ConditionalCategoryRepository &&
            await (repo as ConditionalCategoryRepository).undoAiCategory(
              entry.key,
            )) {
          restoredBook = true;
        }
      } catch (_) {
        // 保持记录，继续其他条目。
      }
      if (restoredBook) {
        state = state.copyWith(
          undo: {
            for (final e in state.undo.entries)
              if (e.key != entry.key) e.key: e.value,
          },
        );
        lines.add('已恢复：$title');
      } else {
        lines.add('冲突或已删除：$title');
      }
    }
    state = state.copyWith(
      busy: false,
      messages: [
        ...state.messages,
        AiShelfMessage(role: 'assistant', content: lines.join('\n')),
      ],
    );
    await _persistHistory();
    return true;
  }

  /// 新建问答（当前会话移入历史）。
  Future<bool> newConversation() async {
    await waitRestored();
    if (state.occupied || state.messages.isEmpty) return false;
    state = state.copyWith(
      messages: const <AiShelfMessage>[],
      history: [...state.history, state.messages],
    );
    await _persistHistory();
    return true;
  }

  /// 打开一条历史问答（当前会话移入历史）。
  Future<bool> openHistory(int index) async {
    await waitRestored();
    if (state.occupied || index < 0 || index >= state.history.length) {
      return false;
    }
    final selected = state.history[index];
    final rest = [...state.history]..removeAt(index);
    state = state.copyWith(
      messages: selected,
      history: [...rest, if (state.messages.isNotEmpty) state.messages],
    );
    await _persistHistory();
    return true;
  }

  /// 当前会话的纯文本消息（发送给模型的上下文）。
  List<Map<String, String>> _conversationMessages() => [
    for (final m in state.messages) {'role': m.role, 'content': m.content},
  ];

  /// 书架数据的上传字段。
  List<Map<String, Object?>> _shelfPayload(List<ShelfItem> slice) => [
    for (final i in slice)
      {
        'id': i.book.id,
        'title': i.book.title,
        'author': i.book.author,
        'description': i.book.description,
        'category': i.book.category,
        'tags': i.book.tags,
        'readStatus': i.book.readStatus.name,
        'rating': i.book.rating,
        'favorite': i.book.isFavorite,
        'pinned': i.book.pinnedAt != null,
      },
  ];

  static bool _isConnectionFailure(Object error) =>
      error is SocketException ||
      error is TimeoutException ||
      error is HttpException;

  /// 最多尝试 3 次，连接故障的两次重试分别等待 1 秒、2 秒。
  Future<String> _requestOnce(
    AiModelConfig config, {
    required List<Map<String, String>> messages,
    String? retryLabel,
  }) async {
    final base = config.url.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.parse('$base/chat/completions');
    for (var attempt = 1; ; attempt++) {
      try {
        final requester = debugRequester ?? _httpRequest;
        return await requester(
          uri: uri,
          model: config.model,
          apiKey: config.key,
          messages: messages,
        );
      } catch (e) {
        if (attempt >= 3) rethrow;
        state = state.copyWith(
          statusText: '${retryLabel ?? '模型请求失败'}，正在重试（${attempt + 1}/3）…',
        );
        if (_isConnectionFailure(e)) {
          await Future<void>.delayed(Duration(seconds: attempt));
        }
      }
    }
  }

  Future<String> _httpRequest({
    required Uri uri,
    required String model,
    required String apiKey,
    required List<Map<String, String>> messages,
  }) async {
    final client = _httpClient ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..idleTimeout = const Duration(minutes: 2);
    final request = await client.postUrl(uri);
    try {
      request.followRedirects = false;
      request.headers.contentType = ContentType.json;
      request.headers.set('Authorization', 'Bearer $apiKey');
      request.write(jsonEncode({'model': model, 'messages': messages}));
      final response = await request.close().timeout(
        const Duration(seconds: 90),
      );
      final body = await response
          .timeout(const Duration(seconds: 90))
          .transform(utf8.decoder)
          .join();
      if (response.statusCode != 200) {
        throw Exception('服务返回 HTTP ${response.statusCode}');
      }
      final data = jsonDecode(body) as Map<String, dynamic>;
      return ((data['choices'] as List).first['message']['content'] as String)
          .trim();
    } on TimeoutException catch (error) {
      request.abort(error);
      rethrow;
    }
  }

  Future<void> _persistHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final conversations = [...state.history, state.messages];
      await prefs.setString(
        _kHistoryKey,
        jsonEncode({
          'conversations': [
            for (final conv in conversations)
              [for (final m in conv) m.toJson()],
          ],
        }),
      );
    } catch (_) {
      // 避免损坏的旧记录被覆盖。
    }
  }
}
