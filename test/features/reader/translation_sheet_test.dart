import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/features/reader/widgets/translation_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const secureChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  void mockConfigured() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'ai.shelf.url': 'https://api.example.com/v1',
      'ai.shelf.model': 'gpt-test',
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async {
          if (call.method == 'read') return 'secret-key';
          return null;
        });
  }

  testWidgets('未配置 AI 模型时提示去配置', (tester) async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async => null);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TranslationSheet(
            theme: ReadingTheme.paper,
            selectedText: 'Hello world.',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('划词翻译'), findsOneWidget);
    expect(find.text('Hello world.'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('translation-open-settings')),
      findsOneWidget,
    );
  });

  testWidgets('已配置时自动翻译，按原文选择目标语言并展示译文', (tester) async {
    mockConfigured();
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
    List<Map<String, String>>? captured;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TranslationSheet(
            theme: ReadingTheme.paper,
            selectedText: '给岁月以文明，而不是给文明以岁月。',
            sendOverride: (url, model, key, messages) async {
              captured = messages;
              expect(url, 'https://api.example.com/v1');
              expect(model, 'gpt-test');
              expect(key, 'secret-key');
              return '```\nGive years to civilization, not years to civilization.\n```';
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(captured, isNotNull);
    expect(captured!.first['content'], contains('翻译成英文'));
    expect(captured!.last['content'], '给岁月以文明，而不是给文明以岁月。');
    expect(
      find.text('Give years to civilization, not years to civilization.'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('translation-result')), findsOneWidget);
    expect(find.byKey(const ValueKey('translation-copy')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('translation-copy')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(copied, 'Give years to civilization, not years to civilization.');
    expect(find.text('已复制译文'), findsOneWidget);
  });

  testWidgets('切换目标语言会重新翻译；英文原文默认译中文', (tester) async {
    mockConfigured();
    final requestedTargets = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TranslationSheet(
            theme: ReadingTheme.paper,
            selectedText: 'The quick brown fox.',
            sendOverride: (url, model, key, messages) async {
              final system = messages.first['content']!;
              final target = RegExp(
                r'翻译成([^。]+)',
              ).firstMatch(system)!.group(1)!;
              requestedTargets.add(target);
              return '译文-$target';
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(requestedTargets, ['中文']);
    expect(find.text('译文-中文'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('translation-target-日文')));
    await tester.pumpAndSettle();
    expect(requestedTargets, ['中文', '日文']);
    expect(find.text('译文-日文'), findsOneWidget);
  });

  test('normalizeTranslationReply 清理代码块与整段引号', () {
    expect(normalizeTranslationReply('  hello  '), 'hello');
    expect(normalizeTranslationReply('```text\n你好\n```'), '你好');
    expect(normalizeTranslationReply('“你好”'), '你好');
    expect(normalizeTranslationReply('"hello"'), 'hello');
    expect(normalizeTranslationReply('"it\'s"'), "it's");
    expect(normalizeTranslationReply('他说“你好”'), '他说“你好”');
  });
}
