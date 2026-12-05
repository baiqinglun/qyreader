/// 朗读风格提示词配置卡：支持自定义提示词，并提供「恢复默认」入口。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/reading_theme.dart';
import 'tts_playback.dart';
import 'tts_settings.dart';

/// 朗读风格提示词配置卡（MiMo 云端生效）。
class TtsPromptCard extends ConsumerStatefulWidget {
  /// 构造。
  const TtsPromptCard({required this.theme, super.key});

  /// 阅读主题（配色跟随）。
  final ReadingTheme theme;

  @override
  ConsumerState<TtsPromptCard> createState() => _TtsPromptCardState();
}

class _TtsPromptCardState extends ConsumerState<TtsPromptCard> {
  late final TextEditingController _controller;
  String? _lastSynced;

  @override
  void initState() {
    super.initState();
    final initial = ref.read(ttsSettingsControllerProvider).stylePrompt;
    _lastSynced = initial;
    _controller = TextEditingController(
      text: initial ?? kDefaultTtsStylePrompt,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final raw = _controller.text.trim();
    final next = raw == kDefaultTtsStylePrompt ? null : raw;
    await ref.read(ttsPlaybackProvider.notifier).updateStylePrompt(next);
    if (!mounted) return;
    _lastSynced = next;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('已保存朗读提示词')));
  }

  Future<void> _resetDefault() async {
    _controller.text = kDefaultTtsStylePrompt;
    await ref.read(ttsPlaybackProvider.notifier).updateStylePrompt(null);
    if (!mounted) return;
    _lastSynced = null;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('已恢复默认朗读提示词')));
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(ttsSettingsControllerProvider);
    if (settings.stylePrompt != _lastSynced) {
      _lastSynced = settings.stylePrompt;
      final desired = settings.stylePrompt ?? kDefaultTtsStylePrompt;
      if (_controller.text != desired) {
        _controller.text = desired;
      }
    }
    final fg = widget.theme.chromeForeground;
    final isDefault =
        settings.stylePrompt == null ||
        settings.stylePrompt!.trim() == kDefaultTtsStylePrompt;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.record_voice_over_rounded,
                size: 16,
                color: widget.theme.accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  isDefault ? '朗读提示词（默认）' : '朗读提示词（已自定义）',
                  style: TextStyle(
                    color: fg.withValues(alpha: 0.8),
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (!isDefault)
                TextButton(
                  key: const ValueKey('tts-prompt-reset'),
                  onPressed: () => unawaited(_resetDefault()),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text('恢复默认'),
                ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('tts-prompt-field'),
            controller: _controller,
            minLines: 2,
            maxLines: 3,
            style: TextStyle(color: fg, fontSize: 13),
            decoration: InputDecoration(
              isDense: true,
              hintText: '输入朗读风格提示词（留空则不附加提示词）',
              hintStyle: TextStyle(
                color: fg.withValues(alpha: 0.35),
                fontSize: 12,
              ),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              FilledButton.tonal(
                key: const ValueKey('tts-prompt-save'),
                onPressed: () => unawaited(_save()),
                child: const Text('应用提示词'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
