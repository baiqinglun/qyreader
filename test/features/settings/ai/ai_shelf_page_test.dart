import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/providers.dart';
import 'package:qy_reader/core/widgets/app_menu.dart';
import 'package:qy_reader/domain/entities/book.dart';
import 'package:qy_reader/domain/entities/ai_batch_item.dart';
import 'package:qy_reader/domain/repositories/book_repository.dart';
import 'package:qy_reader/features/settings/ai/ai_shelf_page.dart';
import 'package:qy_reader/features/settings/ai/ai_shelf_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Books implements BookRepository, ConditionalCategoryRepository {
  @override
  Future<Map<String, (String, String?, String)>> loadAiCategoryUndo() async =>
      {};
  final applied = <String>[];
  @override
  Stream<List<ShelfItem>> watchShelf() => Stream.value([]);
  @override
  Future<bool> applyAiBookEdit(AiBatchItem item) async {
    applied.add(item.bookId);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async => null,
        );
  });
  testWidgets('配置模型后点发送直接发起请求', (tester) async {
    SharedPreferences.setMockInitialValues({
      'ai.shelf.model': '测试模型',
      'ai.shelf.url': 'https://example.test/v1',
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async => call.method == 'read' ? 'test' : null,
        );
    var requests = 0;
    AiShelfController.debugRequester =
        ({
          required uri,
          required model,
          required apiKey,
          required messages,
        }) async {
          requests++;
          return '收到';
        };
    addTearDown(() => AiShelfController.debugRequester = null);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bookRepositoryProvider.overrideWith((ref) async => _Books()),
        ],
        child: const MaterialApp(home: AiShelfPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('ai-shelf-input')),
      '分析书架',
    );
    await tester.tap(find.byTooltip('发送消息'));
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(find.text('发送书架信息'), findsNothing);
  });

  for (final brightness in Brightness.values) {
    testWidgets('窄屏配置与对话入口可用 $brightness', (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            bookRepositoryProvider.overrideWith((ref) async => _Books()),
          ],
          child: MaterialApp(
            theme: ThemeData(brightness: brightness, useMaterial3: true),
            home: const AiShelfPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('从书架开始聊聊'), findsOneWidget);
      expect(find.text('批量整理'), findsOneWidget);
      await tester.tap(find.byTooltip('模型配置'));
      await tester.pumpAndSettle();
      expect(find.text('API 密钥'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('进入有长历史的页面时自动定位到最后的问答', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final history = [
      [
        for (var i = 0; i < 20; i++) ...[
          {'role': 'user', 'content': '第$i个问题：书架上有哪些科幻小说？'},
          {'role': 'assistant', 'content': '第$i条回答：这里有一批科幻作品，内容比较长用于撑开列表高度。'},
        ],
        {'role': 'user', 'content': '最后一个问题'},
        {'role': 'assistant', 'content': '最后一条回答_LATEST_MARKER'},
      ],
    ];
    SharedPreferences.setMockInitialValues(<String, Object>{
      'ai.shelf.history': jsonEncode(history),
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bookRepositoryProvider.overrideWith((ref) async => _Books()),
        ],
        child: const MaterialApp(home: AiShelfPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('最后一条回答_LATEST_MARKER'), findsOneWidget);
    expect(find.text('第0个问题：书架上有哪些科幻小说？'), findsNothing);
    // 在底部时不显示回到底部按钮
    expect(find.byKey(const ValueKey('ai-shelf-scroll-bottom')), findsNothing);

    // 向上滑动一段距离 → 出现「回到底部」按钮；点击后回到最后问答并隐藏按钮
    await tester.drag(find.byType(ListView), const Offset(0, 600));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('ai-shelf-scroll-bottom')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('ai-shelf-scroll-bottom')));
    await tester.pumpAndSettle();
    expect(find.text('最后一条回答_LATEST_MARKER'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-shelf-scroll-bottom')), findsNothing);
  });

  testWidgets('悬浮入口汇总当前与历史审批卡；返回保留卡片，按勾选应用后更新数量', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Map<String, Object?> card(String title) => {
      'role': 'assistant',
      'content': title,
      'card': {
        'planTitle': title,
        'batchIndex': 1,
        'batchCount': 1,
        'rangeStart': 1,
        'rangeEnd': 2,
        'items': [
          {
            'bookId': 'a',
            'title': '三体',
            'fromTags': ['小说'],
            'toTags': ['科幻'],
          },
          {
            'bookId': 'b',
            'title': '流浪地球',
            'fromTags': [],
            'toTags': ['科幻'],
          },
        ],
      },
    };
    SharedPreferences.setMockInitialValues({
      'ai.shelf.history': jsonEncode([
        [card('历史标签方案')],
        [card('当前标签方案')],
      ]),
    });
    final books = _Books();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookRepositoryProvider.overrideWith((ref) async => books)],
        child: const MaterialApp(home: AiShelfPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('查看待审批卡'));
    await tester.pumpAndSettle();
    expect(find.text('待审批（2 张）'), findsOneWidget);
    final historical = find.widgetWithText(AppMenuItemButton, '历史标签方案 · 第 1/1 批');
    await tester.tap(historical);
    await tester.pumpAndSettle();
    expect(find.text('标签：小说 → 科幻'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('待审批（2 张）'), findsOneWidget);
    expect(books.applied, isEmpty);
    await tester.tap(historical);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckboxListTile, '流浪地球'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认修改（1）'));
    await tester.pumpAndSettle();
    expect(books.applied, ['a']);
    expect(find.text('待审批（1 张）'), findsOneWidget);
    await tester.tap(find.widgetWithText(AppMenuItemButton, '当前标签方案 · 第 1/1 批'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('跳过本卡'));
    await tester.pumpAndSettle();
    expect(find.text('待审批（0 张）'), findsOneWidget);
    expect(find.text('暂无待审批卡'), findsOneWidget);
    expect(books.applied, ['a']);
  });

  testWidgets('输入 / 显示「方案」指令菜单，待确认卡片提供暂不应用与查看并应用按钮', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final history = [
      [
        {'role': 'user', 'content': '帮我按题材整理'},
        {
          'role': 'assistant',
          'content': '第 1 批建议',
          'card': {
            'batchIndex': 1,
            'batchCount': 1,
            'rangeStart': 1,
            'rangeEnd': 1,
            'status': 'pending',
            'items': [
              {'bookId': 'b1', 'title': '三体', 'from': null, 'to': '科幻'},
            ],
          },
        },
      ],
    ];
    SharedPreferences.setMockInitialValues(<String, Object>{
      'ai.shelf.history': jsonEncode(history),
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bookRepositoryProvider.overrideWith((ref) async => _Books()),
        ],
        child: const MaterialApp(home: AiShelfPage()),
      ),
    );
    await tester.pumpAndSettle();

    // 待确认卡片展示「暂不应用」和「查看并应用」
    expect(find.byKey(const ValueKey('ai-card-dismiss')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-card-apply')), findsOneWidget);

    // 输入 / 显示「/方案」「/分类」「/标签」「/信息」指令菜单
    await tester.enterText(find.byKey(const ValueKey('ai-shelf-input')), '/');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ai-slash-menu')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-slash-plan')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-slash-category')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-slash-tags')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-slash-meta')), findsOneWidget);

    // 清空输入收起菜单后，点「暂不应用」使卡片转为已跳过
    await tester.enterText(find.byKey(const ValueKey('ai-shelf-input')), '');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ai-slash-menu')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('ai-card-dismiss')));
    await tester.pumpAndSettle();
    expect(find.text('已跳过'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-card-dismiss')), findsNothing);
  });
}
