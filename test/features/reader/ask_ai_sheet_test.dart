import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/features/reader/widgets/ask_ai_sheet.dart';
import 'package:qy_reader/features/settings/ai/ai_markdown_body.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const secureChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, null);
  });

  testWidgets('AskAiSheet 未配置模型时提示去配置 AI 模型', (tester) async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async => null);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AskAiSheet(
            theme: ReadingTheme.paper,
            bookTitle: '三体',
            selectedText: '给岁月以文明，而不是给文明以岁月。',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('给岁月以文明，而不是给文明以岁月。'), findsOneWidget);
    expect(find.byKey(const ValueKey('ask-ai-open-settings')), findsOneWidget);
  });

  testWidgets('AskAiSheet 已配置时支持快捷提问与自定义追问', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'ai.shelf.url': 'https://api.example.com/v1',
      'ai.shelf.model': 'gpt-test',
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async {
          if (call.method == 'read') return 'secret-key';
          return null;
        });

    List<Map<String, String>>? captured;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AskAiSheet(
            theme: ReadingTheme.paper,
            bookTitle: '三体',
            selectedText: '给岁月以文明，而不是给文明以岁月。',
            sendOverride: (url, model, key, messages) async {
              captured = messages;
              return '这句话强调文明发展应注重质量而非单纯延续时间。';
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('ask-ai-quick-解释这段话')));
    await tester.pumpAndSettle();

    expect(captured, isNotNull);
    expect(captured!.first['content'], contains('三体'));
    expect(captured!.first['content'], contains('给岁月以文明'));
    expect(captured!.last['content'], '解释这段话');
    expect(
      find.text('这句话强调文明发展应注重质量而非单纯延续时间。'),
      findsOneWidget,
    );
  });

  testWidgets('AskAiSheet 使用 Markdown 渲染 AI 回答内容', (tester) async {
    SharedPreferences.setMockInitialValues({
      'ai.shelf.url': 'https://api.example.com/v1',
      'ai.shelf.model': 'gpt-4o-mini',
    });
    const secureChannel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async {
          if (call.method == 'read') return 'secret-key';
          return null;
        });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AskAiSheet(
            theme: ReadingTheme.paper,
            bookTitle: '三体',
            selectedText: '给岁月以文明，而不是给文明以岁月。',
            sendOverride: (url, model, key, messages) async {
              return '## 核心观点\n- **文明质量**优先于单纯延续';
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('ask-ai-quick-总结要点')));
    await tester.pumpAndSettle();

    expect(find.byType(AiMarkdownBody), findsOneWidget);
    expect(find.byType(MarkdownBody), findsOneWidget);
    expect(find.textContaining('**文明质量**'), findsNothing);
    expect(find.textContaining('核心观点'), findsOneWidget);
  });
}
