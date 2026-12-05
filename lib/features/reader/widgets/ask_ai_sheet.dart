/// 阅读选区「问 AI」底部弹窗：针对选中段落进行提问、解释、翻译或追问。
///
/// 复用「AI 书架助手」的模型配置（`ai.shelf.url` / `ai.shelf.model` / `ai.shelf.key`）；
/// 未配置时引导前往设置页完成配置。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../app/theme/motion.dart';
import '../../../app/theme/reading_theme.dart';
import '../../settings/ai/ai_markdown_body.dart';
import '../../settings/ai/ai_model_client.dart';
import '../../settings/ai/ai_shelf_page.dart';

/// 测试可注入的模型请求回调。
typedef AskAiSendFn =
    Future<String> Function(
      String baseUrl,
      String model,
      String apiKey,
      List<Map<String, String>> messages,
    );

/// 弹出阅读选区「问 AI」面板。
Future<void> showAskAiSheet(
  BuildContext context, {
  required ReadingTheme theme,
  required String bookTitle,
  required String selectedText,
  AskAiSendFn? sendOverride,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    sheetAnimationStyle: kSmoothSheetAnimation,
    backgroundColor: theme.chromeSurface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => AskAiSheet(
      theme: theme,
      bookTitle: bookTitle,
      selectedText: selectedText,
      sendOverride: sendOverride,
    ),
  );
}

/// 阅读选区「问 AI」面板。
class AskAiSheet extends StatefulWidget {
  /// 构造。
  const AskAiSheet({
    required this.theme,
    required this.bookTitle,
    required this.selectedText,
    this.sendOverride,
    super.key,
  });

  final ReadingTheme theme;
  final String bookTitle;
  final String selectedText;
  final AskAiSendFn? sendOverride;

  @override
  State<AskAiSheet> createState() => _AskAiSheetState();
}

class _AskAiSheetState extends State<AskAiSheet> {
  static const List<String> _quickPrompts = <String>[
    '解释这段话',
    '总结要点',
    '翻译成白话/中文',
    '分析背景与人物',
  ];

  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  final List<({String role, String content})> _messages = [];

  String _url = 'https://api.openai.com/v1';
  String _model = '';
  String _apiKey = '';
  bool _loadingConfig = true;
  bool _busy = false;
  String? _error;

  bool get _hasConfig =>
      _url.trim().startsWith('https://') &&
      _model.trim().isNotEmpty &&
      _apiKey.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _loadConfig();
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadConfig() async {
    final prefs = await SharedPreferences.getInstance();
    String? key;
    try {
      key = await _storage.read(key: 'ai.shelf.key');
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _url = prefs.getString('ai.shelf.url') ?? _url;
      _model = prefs.getString('ai.shelf.model') ?? '';
      _apiKey = key ?? '';
      _loadingConfig = false;
    });
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const AiShelfPage()),
    );
    if (mounted) await _loadConfig();
  }

  Future<void> _ask(String question) async {
    final q = question.trim();
    if (q.isEmpty || _busy || !_hasConfig) return;
    _input.clear();
    setState(() {
      _busy = true;
      _error = null;
      _messages.add((role: 'user', content: q));
    });
    _scrollToBottom();

    final apiMessages = <Map<String, String>>[
      {
        'role': 'system',
        'content':
            '你是阅读助手。用户正在阅读《${widget.bookTitle}》，并选中了以下原文：\n'
            '「${widget.selectedText}」\n'
            '请结合选中文段清晰、简洁地回答用户的问题。',
      },
      for (final m in _messages) {'role': m.role, 'content': m.content},
    ];

    try {
      final reply = widget.sendOverride != null
          ? await widget.sendOverride!(
              _url.trim(),
              _model.trim(),
              _apiKey.trim(),
              apiMessages,
            )
          : await AiModelClient(
              baseUrl: _url.trim(),
              apiKey: _apiKey.trim(),
            ).chat(_model.trim(), apiMessages);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _messages.add((role: 'assistant', content: reply));
      });
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '请求失败：$e';
      });
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final fg = widget.theme.chromeForeground;
    final accent = widget.theme.accent;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.78,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.auto_awesome_outlined, size: 20, color: accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '问 AI',
                        style: TextStyle(
                          color: fg,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (!_loadingConfig && _hasConfig)
                      Text(
                        _model,
                        style: TextStyle(
                          color: fg.withValues(alpha: 0.55),
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: fg.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    widget.selectedText,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg.withValues(alpha: 0.8),
                      fontSize: 13,
                      height: 1.4,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                if (!_loadingConfig && !_hasConfig) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: fg.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '尚未配置 AI 模型服务（与「AI 书架助手」共用配置）。',
                          style: TextStyle(
                            color: fg.withValues(alpha: 0.8),
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 8),
                        FilledButton.tonal(
                          key: const ValueKey('ask-ai-open-settings'),
                          onPressed: _openSettings,
                          child: const Text('去配置 AI 模型'),
                        ),
                      ],
                    ),
                  ),
                ] else ...[
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final prompt in _quickPrompts) ...[
                          ActionChip(
                            key: ValueKey('ask-ai-quick-$prompt'),
                            label: Text(
                              prompt,
                              style: TextStyle(color: fg, fontSize: 12),
                            ),
                            onPressed: _busy ? null : () => _ask(prompt),
                          ),
                          const SizedBox(width: 6),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (_messages.isNotEmpty || _busy || _error != null)
                    Flexible(
                      child: ListView(
                        controller: _scroll,
                        shrinkWrap: true,
                        children: [
                          for (final m in _messages)
                            Align(
                              alignment: m.role == 'user'
                                  ? Alignment.centerRight
                                  : Alignment.centerLeft,
                              child: Container(
                                margin: const EdgeInsets.only(bottom: 8),
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: m.role == 'user'
                                      ? accent.withValues(alpha: 0.16)
                                      : fg.withValues(alpha: 0.06),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: m.role == 'user'
                                    ? SelectableText(
                                        m.content,
                                        style: TextStyle(
                                          color: fg,
                                          fontSize: 14,
                                          height: 1.45,
                                        ),
                                      )
                                    : AiMarkdownBody(
                                        data: m.content,
                                        accentColor: accent,
                                        textStyle: TextStyle(
                                          color: fg,
                                          fontSize: 14,
                                          height: 1.45,
                                        ),
                                      ),
                              ),
                            ),
                          if (_busy)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: accent,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    'AI 正在思考…',
                                    style: TextStyle(
                                      color: fg.withValues(alpha: 0.65),
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          if (_error != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(
                                _error!,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey('ask-ai-input'),
                          controller: _input,
                          enabled: !_busy && !_loadingConfig,
                          minLines: 1,
                          maxLines: 3,
                          textInputAction: TextInputAction.send,
                          onSubmitted: _ask,
                          style: TextStyle(color: fg, fontSize: 14),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: '针对选中内容向 AI 提问…',
                            hintStyle: TextStyle(
                              color: fg.withValues(alpha: 0.4),
                              fontSize: 13,
                            ),
                            border: const OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        key: const ValueKey('ask-ai-send'),
                        tooltip: '发送',
                        onPressed: _busy || _loadingConfig
                            ? null
                            : () => _ask(_input.text),
                        icon: const Icon(Icons.send_rounded),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
