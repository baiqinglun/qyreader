/// 阅读选区「划词翻译」底部弹窗。
///
/// 复用「AI 书架助手」的模型配置（`ai.shelf.url` / `ai.shelf.model` /
/// `ai.shelf.key`）；打开后按选中文字自动选择默认目标语言并立即翻译，
/// 可切换目标语言、复制译文或重试；未配置模型时引导前往设置页。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/widgets/app_sheet.dart';
import '../../../app/theme/reading_theme.dart';
import '../../settings/ai/ai_model_client.dart';
import '../../settings/ai/ai_shelf_page.dart';
import '../language_detect.dart';

/// 测试可注入的翻译请求回调。
typedef TranslationSendFn =
    Future<String> Function(
      String baseUrl,
      String model,
      String apiKey,
      List<Map<String, String>> messages,
    );

/// 弹出阅读选区「划词翻译」面板。
Future<void> showTranslationSheet(
  BuildContext context, {
  required ReadingTheme theme,
  required String selectedText,
  TranslationSendFn? sendOverride,
}) {
  return showAppSheet<void>(
    context: context,
    backgroundColor: theme.chromeSurface,
    builder: (_) => TranslationSheet(
      theme: theme,
      selectedText: selectedText,
      sendOverride: sendOverride,
    ),
  );
}

/// 清理模型回复里偶尔包裹的 Markdown 代码块或首尾引号。
String normalizeTranslationReply(String raw) {
  var text = raw.trim();
  final fenced = RegExp(
    r'^```[a-zA-Z0-9_-]*\s*\n?([\s\S]*?)\n?```$',
  ).firstMatch(text);
  if (fenced != null) text = fenced.group(1)!.trim();
  if (text.length >= 2) {
    final first = text[0];
    final last = text[text.length - 1];
    const quotePairs = <String, String>{
      '「': '」',
      '“': '”',
      '"': '"',
      '‘': '’',
      "'": "'",
    };
    if (quotePairs[first] == last) {
      final inner = text.substring(1, text.length - 1).trim();
      // 仅在整段被引号完整包裹时去掉；“他说“你好””这类保留。
      if (inner.isNotEmpty && !inner.contains(last)) text = inner;
    }
  }
  return text.trim();
}

/// 划词翻译可选的目标语言。
const List<String> kTranslationTargets = <String>['中文', '英文', '日文', '韩文'];

/// 阅读选区「划词翻译」面板。
class TranslationSheet extends StatefulWidget {
  /// 构造。
  const TranslationSheet({
    required this.theme,
    required this.selectedText,
    this.sendOverride,
    super.key,
  });

  final ReadingTheme theme;
  final String selectedText;
  final TranslationSendFn? sendOverride;

  @override
  State<TranslationSheet> createState() => _TranslationSheetState();
}

class _TranslationSheetState extends State<TranslationSheet> {
  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  String _url = 'https://api.openai.com/v1';
  String _model = '';
  String _apiKey = '';
  bool _loadingConfig = true;
  bool _busy = false;
  String _result = '';
  String? _error;
  late String _target;
  int _generation = 0;

  bool get _hasConfig =>
      _url.trim().startsWith('https://') &&
      _model.trim().isNotEmpty &&
      _apiKey.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _target = defaultTranslationTarget(widget.selectedText);
    unawaited(_loadConfig());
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
    if (_hasConfig && _result.isEmpty && !_busy) {
      await _translate();
    }
  }

  Future<void> _openSettings() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const AiShelfPage()));
    if (!mounted) return;
    await _loadConfig();
  }

  Future<void> _translate() async {
    if (_busy || _loadingConfig || !_hasConfig) return;
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _error = null;
      _result = '';
    });
    final messages = <Map<String, String>>[
      {
        'role': 'system',
        'content':
            '你是专业翻译。请把用户提供的文本翻译成$_target。'
            '只输出译文，保持原文语气与格式，不要解释，也不要添加引号或前后缀。',
      },
      {'role': 'user', 'content': widget.selectedText},
    ];
    try {
      final reply = widget.sendOverride != null
          ? await widget.sendOverride!(
              _url.trim(),
              _model.trim(),
              _apiKey.trim(),
              messages,
            )
          : await AiModelClient(
              baseUrl: _url.trim(),
              apiKey: _apiKey.trim(),
            ).chat(_model.trim(), messages);
      if (!mounted || generation != _generation) return;
      setState(() {
        _busy = false;
        _result = normalizeTranslationReply(reply);
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _busy = false;
        _error = '翻译失败：$e';
      });
    }
  }

  void _selectTarget(String target) {
    if (target == _target && _error == null && _result.isNotEmpty) return;
    setState(() => _target = target);
    unawaited(_translate());
  }

  Future<void> _copyResult() async {
    if (_result.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _result));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('已复制译文')));
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final fg = theme.chromeForeground;
    final accent = theme.accent;
    final errorColor = Theme.of(context).colorScheme.error;
    return SheetLayout(
      maxHeightFactor: .78,
      header: SheetHeader(
        '划词翻译',
        icon: Icons.translate_rounded,
        foreground: fg,
        accent: accent,
        trailing: !_loadingConfig && _hasConfig
            ? Text(
                _model,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: fg.withValues(alpha: .55),
                  fontSize: 12,
                ),
              )
            : null,
      ),
      bodyPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: fg.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '原文',
                  style: TextStyle(
                    color: fg.withValues(alpha: 0.5),
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.selectedText,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: fg.withValues(alpha: 0.85),
                    fontSize: 13,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 40,
                child: Padding(
                  padding: const EdgeInsets.only(top: 9),
                  child: Text(
                    '译为',
                    style: TextStyle(color: fg.withValues(alpha: 0.85)),
                  ),
                ),
              ),
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final target in kTranslationTargets)
                      AppFilterChip(
                        key: ValueKey('translation-target-$target'),
                        label: target,
                        selected: _target == target,
                        readingTheme: theme,
                        enabled: !_busy,
                        onTap: () => _selectTarget(target),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_loadingConfig)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: CircularProgressIndicator(color: accent, strokeWidth: 2),
              ),
            )
          else if (!_hasConfig)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: fg.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(12),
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
                    key: const ValueKey('translation-open-settings'),
                    onPressed: _openSettings,
                    child: const Text('去配置 AI 模型'),
                  ),
                ],
              ),
            )
          else
            Container(
              constraints: const BoxConstraints(minHeight: 96),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: accent.withValues(alpha: 0.18)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text(
                        '译文',
                        style: TextStyle(
                          color: fg.withValues(alpha: 0.55),
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      if (!_busy && _result.isNotEmpty)
                        IconButton(
                          key: const ValueKey('translation-copy'),
                          tooltip: '复制译文',
                          visualDensity: VisualDensity.compact,
                          iconSize: 18,
                          color: accent,
                          onPressed: _copyResult,
                          icon: const Icon(Icons.copy_rounded),
                        ),
                    ],
                  ),
                  if (_busy)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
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
                            '正在翻译…',
                            style: TextStyle(
                              color: fg.withValues(alpha: 0.65),
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    )
                  else if (_error != null)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _error!,
                          style: TextStyle(color: errorColor, fontSize: 13),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton(
                          key: const ValueKey('translation-retry'),
                          onPressed: () => unawaited(_translate()),
                          child: const Text('重试'),
                        ),
                      ],
                    )
                  else
                    SelectableText(
                      _result,
                      key: const ValueKey('translation-result'),
                      style: TextStyle(color: fg, fontSize: 15, height: 1.55),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 10),
          Text(
            '由已配置的 AI 模型翻译，译文仅供参考。',
            style: TextStyle(
              color: fg.withValues(alpha: 0.45),
              fontSize: 11,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }
}
