/// AI 书架助手控制器：分批卡片流程、问答脱离页面继续、跨进程恢复。
///
/// 控制器不依赖 widget，用普通 `test()` 跑真实异步；
/// 不要改成 `testWidgets`——FakeAsync 里 `Future.delayed` 不会推进，
/// 轮询进度的写法会直接挂死。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/providers.dart';
import 'package:qy_reader/domain/entities/book.dart';
import 'package:qy_reader/domain/entities/ai_batch_item.dart';
import 'package:qy_reader/domain/repositories/book_repository.dart';
import 'package:qy_reader/features/settings/ai/ai_shelf_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Repo implements BookRepository, ConditionalCategoryRepository {
  final applied = <String, (String?, String)>{};
  final _undo = <String, (String, String?, String)>{};

  final edits = <AiBatchItem>[];
  @override
  Future<bool> applyAiBookEdit(AiBatchItem item) async {
    edits.add(item);
    if (item.categoryChanged) {
      return applyAiCategory(item.bookId, item.from, item.to);
    }
    return true;
  }

  @override
  Future<bool> applyAiCategory(String id, String? expected, String next) async {
    applied[id] = (expected, next);
    _undo[id] = ('《书$id》', expected, next);
    return true;
  }

  @override
  Future<Map<String, (String, String?, String)>> loadAiCategoryUndo() async =>
      Map.of(_undo);

  @override
  Future<bool> undoAiCategory(String id) async {
    _undo.remove(id);
    return true;
  }

  @override
  Future<bool> setCategoryIfUnchanged(
    String id,
    String? expected,
    String next,
  ) async => true;

  @override
  Future<void> importAiCategoryUndo(
    Map<String, (String, String?, String)> records,
  ) async {
    _undo.addAll(records);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ShelfItem _item(String id, {String? category}) => ShelfItem(
  book: Book(
    id: id,
    title: '书$id',
    format: BookFormat.epub,
    filePath: 'p/$id.epub',
    fileSha256: 'sha-$id',
    fileSize: 1,
    addedAt: 0,
    updatedAt: 0,
    hlc: 'h-$id',
    deviceId: 'dev-test',
    category: category,
  ),
);

List<ShelfItem> _items(int count, {String? category}) => [
  for (var i = 0; i < count; i++) _item('b$i', category: category),
];

/// 模型请求替身：每本书都建议「小说」分类（当前未分类 → 全部算修改）。
/// [gate] 非 null 时第一批请求挂起，等待外部放行（用于断言进行中状态）。
AiChatRequester _suggestAll({
  List<String>? systemPromptsSeen,
  Completer<void>? gate,
  bool throwFirstBatch = false,
}) {
  return ({
    required uri,
    required model,
    required apiKey,
    required messages,
  }) async {
    systemPromptsSeen?.add(messages.first['content'] ?? '');
    final payload =
        jsonDecode(
              (messages.last['content'] as String).substring('书架数据：'.length),
            )
            as List;
    // 首批的载荷以 b0 开头；按 id 判定让 3 次重试全部失败。
    if (throwFirstBatch && (payload.first as Map)['id'] == 'b0') {
      throw Exception('网络错误');
    }
    if (gate != null && !gate.isCompleted) await gate.future;
    return jsonEncode({
      'suggestions': [
        for (final b in payload) {'bookId': b['id'], 'category': '小说'},
      ],
    });
  };
}

/// 反复让出事件循环，直到 [check] 满足或超时（真实异步，勿在 FakeAsync 用）。
Future<void> _waitUntil(bool Function() check) async {
  for (var i = 0; i < 200; i++) {
    if (check()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('条件未在限时内满足');
}

ProviderContainer _container(_Repo repo) {
  final container = ProviderContainer(
    overrides: [bookRepositoryProvider.overrideWith((ref) async => repo)],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => AiShelfController.debugRequester = null);

  const config = AiModelConfig(
    url: 'https://api.test.com/v1',
    model: 'm',
    key: 'k',
  );

  test('120 本自动产生三张审批卡，可任意顺序处理，仅写入勾选项', () async {
    final repo = _Repo();
    final items = _items(120);
    AiShelfController.debugRequester = _suggestAll();
    final container = _container(repo);
    final controller = container.read(aiShelfControllerProvider.notifier);
    expect(
      await controller.startClassify(config: config, items: items),
      isTrue,
    );
    AiShelfState current() => container.read(aiShelfControllerProvider);
    final cards = current().pendingCards;
    expect(cards.map((c) => (c.rangeStart, c.rangeEnd)), [
      (1, 50),
      (51, 100),
      (101, 120),
    ]);
    expect(current().classifyRemaining, 0);
    expect(repo.edits, isEmpty);

    expect(await controller.decideCard(cards[1], apply: false), isNotNull);
    expect(
      await controller.decideCard(
        cards[0],
        apply: true,
        selectedIds: {'b0', 'b1', 'b119'},
      ),
      isNotNull,
    );
    expect(
      await controller.decideCard(cards[0], apply: true, selectedIds: {'b0'}),
      isNull,
    );
    expect(repo.applied.keys, ['b0', 'b1']);
    expect(current().undo.keys.toSet(), {'b0', 'b1'});
    expect(current().pendingCards, [cards[2]]);
    // 待审期间还能生成其它方案，无改动的批次不占用审批卡。
    expect(
      await controller.startClassify(
        config: config,
        items: _items(2, category: '小说'),
      ),
      isTrue,
    );
    expect(current().pendingCards, [cards[2]]);
    expect(current().messages.last.content, contains('无需修改'));
  });

  test('聊天中要求批量打标签会生成审批卡', () async {
    final repo = _Repo();
    final container = _container(repo);
    final controller = container.read(aiShelfControllerProvider.notifier);
    AiShelfController.debugRequester =
        ({
          required uri,
          required model,
          required apiKey,
          required messages,
        }) async {
          if (messages.first['content']!.contains('organizeShelf')) {
            return '{"organizeShelf":"tags"}';
          }
          expect(messages[1]['content'], '帮我按题材打标签');
          return '{"suggestions":[{"bookId":"b0","tags":["悬疑"]}]}';
        };
    await controller.sendChat('帮我按题材打标签', config: config, items: _items(1));
    final state = container.read(aiShelfControllerProvider);
    expect(state.messages, hasLength(2));
    expect(state.pendingCards.single.items.single.toTags, ['悬疑']);
    expect(repo.edits, isEmpty);
  });

  test('问答在页面之外继续完成，状态与回复落库', () async {
    final repo = _Repo();
    final items = _items(55);
    final systemPrompts = <String>[];
    final gate = Completer<void>();
    AiShelfController.debugRequester = _suggestAll(
      systemPromptsSeen: systemPrompts,
      gate: gate,
    );
    final container = _container(repo);
    final controller = container.read(aiShelfControllerProvider.notifier);
    await controller.waitRestored();

    final done = controller.sendChat('我的书架怎么样', config: config, items: items);
    await _waitUntil(
      () => container
          .read(aiShelfControllerProvider)
          .statusText
          .contains('第 1/2'),
    );
    var state = container.read(aiShelfControllerProvider);
    expect(state.busy, isTrue);
    expect(state.thinking, isTrue);
    expect(state.statusText, contains('第 1/2 批'));

    // 模拟页面已退出：这里没有任何 widget 挂载，直接放行请求。
    gate.complete();
    expect(await done, isTrue);
    state = container.read(aiShelfControllerProvider);
    expect(state.busy, isFalse);
    expect(state.messages.last.role, 'assistant');
    expect(state.messages.last.content, contains('suggestions'));

    final prefs = await SharedPreferences.getInstance();
    final saved =
        jsonDecode(prefs.getString('ai.shelf.history')!)['conversations']
            as List;
    expect(saved.last.last['role'], 'assistant');
    expect(systemPrompts.length, 2); // 55 本 → 2 批
  });

  test('连续两批通过同一条 HTTP 连接发送', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final ports = <int>[];
    server.listen((request) async {
      await request.drain<void>();
      ports.add(request.connectionInfo!.remotePort);
      final response = utf8.encode(
        jsonEncode({
          'choices': [
            {
              'message': {'content': '{"suggestions":[]}'},
            },
          ],
        }),
      );
      request.response
        ..contentLength = response.length
        ..add(response);
      await request.response.close();
    });
    final controller = _container(
      _Repo(),
    ).read(aiShelfControllerProvider.notifier);
    await controller.startClassify(
      config: AiModelConfig(
        url: 'http://127.0.0.1:${server.port}',
        model: 'm',
        key: 'test',
      ),
      items: _items(51),
    );
    expect(ports, hasLength(2));
    expect(ports.toSet(), hasLength(1));
  });

  for (final chat in [false, true]) {
    test('${chat ? '问答' : '整理'}第二批 DNS 失败时保留进度，重启从第二批继续', () async {
      final repo = _Repo();
      final first = _container(repo);
      final controller = first.read(aiShelfControllerProvider.notifier);
      final calls = <String>[];
      var offline = true;
      AiShelfController.debugRequester =
          ({
            required uri,
            required model,
            required apiKey,
            required messages,
          }) async {
            final data =
                jsonDecode(messages.last['content']!.substring('书架数据：'.length))
                    as List;
            final id = data.first['id'] as String;
            calls.add(id);
            if (offline && id == 'b50') {
              throw const SocketException('Failed host lookup');
            }
            return chat
                ? '回答 $id'
                : jsonEncode({
                    'suggestions': [
                      {'bookId': id, 'category': '小说'},
                    ],
                  });
          };
      final items = _items(101);
      if (chat) {
        await controller.sendChat('分析书架', config: config, items: items);
      } else {
        await controller.startClassify(config: config, items: items);
      }
      final paused = first.read(aiShelfControllerProvider);
      expect(paused.busy, isFalse);
      expect(paused.classifyRemaining, 51);
      expect(paused.messages.last.content, contains('第 2/3 批暂停'));
      expect(paused.messages.last.content, contains('api.test.com'));
      expect(calls, ['b0', 'b50', 'b50', 'b50']);
      offline = false;
      final second = _container(repo);
      await second
          .read(aiShelfControllerProvider.notifier)
          .continueClassify(config: config, items: items.reversed.toList());
      final done = second.read(aiShelfControllerProvider);
      expect(calls.skip(4), ['b50', 'b100']);
      expect(done.classifyRemaining, 0);
      if (!chat) {
        expect(done.pendingCards.map((card) => card.batchIndex), [1, 2, 3]);
      }
    });
  }

  test('失败批次记录原因并继续推进下一批', () async {
    final repo = _Repo();
    final items = _items(100);
    AiShelfController.debugRequester = _suggestAll(throwFirstBatch: true);
    final container = _container(repo);
    final controller = container.read(aiShelfControllerProvider.notifier);
    await controller.waitRestored();

    await controller.startClassify(config: config, items: items);
    final state = container.read(aiShelfControllerProvider);
    expect(
      state.messages.map((m) => m.content).join('\n'),
      contains('第 1 批失败'),
    );
    expect(state.messages.last.card!.batchIndex, 2);
    expect(state.messages.last.card!.rangeStart, 51);
    expect(state.classifyRemaining, 0);
  });

  test('后续批次仍在生成时可审批；重启按原书序和类型续批', () async {
    final repo = _Repo();
    final items = _items(55);
    final gate = Completer<void>();
    final entered = Completer<void>();
    var calls = 0;
    final payloads = <List<String>>[];
    AiShelfController.debugRequester =
        ({
          required uri,
          required model,
          required apiKey,
          required messages,
        }) async {
          expect(messages.first['content'], contains('打标签'));
          final data =
              jsonDecode(messages.last['content']!.substring('书架数据：'.length))
                  as List;
          final ids = [for (final book in data) book['id'] as String];
          payloads.add(ids);
          if (++calls == 2) {
            entered.complete();
            await gate.future;
          }
          return jsonEncode({
            'suggestions': [
              for (final id in ids)
                {
                  'bookId': id,
                  'tags': ['历史'],
                  'category': '范围外',
                },
            ],
          });
        };
    final first = _container(repo);
    final controller = first.read(aiShelfControllerProvider.notifier);
    final done = controller.startClassify(
      config: config,
      items: items,
      kind: AiPlanKind.tags,
    );
    await entered.future;
    final card = first.read(aiShelfControllerProvider).pendingCards.single;
    expect(card.items.first.categoryChanged, isFalse);
    await controller.decideCard(card, apply: true, selectedIds: {'b0'});
    expect(repo.edits.single.toTags, ['历史']);
    final prefs = await SharedPreferences.getInstance();
    final checkpoint = prefs.getString('ai.shelf.history')!;
    gate.complete();
    await done;
    SharedPreferences.setMockInitialValues({'ai.shelf.history': checkpoint});

    final second = _container(repo);
    final restored = second.read(aiShelfControllerProvider.notifier);
    await restored.waitRestored();
    expect(second.read(aiShelfControllerProvider).classifyRemaining, 5);
    expect(
      await restored.continueClassify(
        config: config,
        items: [_item('extra'), ...items.reversed],
      ),
      isTrue,
    );
    expect(payloads.last, ['b50', 'b51', 'b52', 'b53', 'b54']);
    expect(
      second.read(aiShelfControllerProvider).pendingCards.single.batchIndex,
      2,
    );
    expect(repo.edits, hasLength(1));

    await restored.newConversation();
    final third = _container(repo);
    final again = third.read(aiShelfControllerProvider.notifier);
    await again.waitRestored();
    final state = third.read(aiShelfControllerProvider);
    expect(state.messages, isEmpty);
    expect(
      await again.decideCard(state.pendingCards.single, apply: false),
      isNotNull,
    );
    expect(third.read(aiShelfControllerProvider).pendingCards, isEmpty);
    expect(
      third.read(aiShelfControllerProvider).history.single.last.card!.status,
      AiCardStatus.dismissed,
    );
  });

  test('撤销走仓储并回写会话', () async {
    final repo = _Repo();
    // 先种一条撤销记录（模拟此前流程留下的状态），再触发控制器恢复。
    await repo.applyAiCategory('b0', null, '小说');
    final container = _container(repo);
    final controller = container.read(aiShelfControllerProvider.notifier);
    await controller.waitRestored();
    expect(container.read(aiShelfControllerProvider).undo.keys, contains('b0'));

    expect(await controller.undoChanges(), isTrue);
    expect(repo._undo, isEmpty);
    expect(
      container.read(aiShelfControllerProvider).messages.last.content,
      contains('已恢复：'),
    );
  });
}
