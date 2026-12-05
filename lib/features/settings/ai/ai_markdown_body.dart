/// AI 问答回复的 Markdown 渲染组件，供书架助手与阅读「问 AI」共用。
library;

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// 将 AI 回复的 Markdown 文本渲染为可选择、适配当前配色的富文本视图。
class AiMarkdownBody extends StatelessWidget {
  const AiMarkdownBody({
    super.key,
    required this.data,
    this.textStyle,
    this.accentColor,
  });

  /// Markdown 原文。
  final String data;

  /// 正文基础样式；缺省时回退到当前主题的 `bodyMedium`。
  final TextStyle? textStyle;

  /// 强调色（用于链接、引用竖线等）；缺省时使用 `colorScheme.primary`。
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final base =
        textStyle ??
        theme.textTheme.bodyMedium?.copyWith(height: 1.5) ??
        const TextStyle(fontSize: 14, height: 1.5);
    final baseColor = base.color ?? scheme.onSurface;
    final baseSize = base.fontSize ?? 14;
    final accent = accentColor ?? scheme.primary;
    final codeBg = baseColor.withValues(alpha: 0.08);

    final styleSheet = MarkdownStyleSheet.fromTheme(theme).copyWith(
      p: base,
      h1: base.copyWith(
        fontSize: baseSize * 1.35,
        fontWeight: FontWeight.w700,
        height: 1.35,
      ),
      h2: base.copyWith(
        fontSize: baseSize * 1.2,
        fontWeight: FontWeight.w700,
        height: 1.35,
      ),
      h3: base.copyWith(
        fontSize: baseSize * 1.1,
        fontWeight: FontWeight.w600,
        height: 1.4,
      ),
      h4: base.copyWith(fontWeight: FontWeight.w600),
      h5: base.copyWith(fontWeight: FontWeight.w600),
      h6: base.copyWith(fontWeight: FontWeight.w600),
      strong: base.copyWith(fontWeight: FontWeight.w700),
      em: base.copyWith(fontStyle: FontStyle.italic),
      listBullet: base,
      a: base.copyWith(
        color: accent,
        decoration: TextDecoration.underline,
      ),
      code: base.copyWith(
        fontFamily: 'monospace',
        fontSize: baseSize * 0.9,
        backgroundColor: codeBg,
      ),
      codeblockPadding: const EdgeInsets.all(10),
      codeblockDecoration: BoxDecoration(
        color: codeBg,
        borderRadius: BorderRadius.circular(8),
      ),
      blockquote: base.copyWith(
        color: baseColor.withValues(alpha: 0.85),
      ),
      blockquotePadding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
      blockquoteDecoration: BoxDecoration(
        color: accent.withValues(alpha: 0.06),
        border: Border(
          left: BorderSide(color: accent, width: 3),
        ),
        borderRadius: const BorderRadius.horizontal(
          right: Radius.circular(6),
        ),
      ),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: baseColor.withValues(alpha: 0.16), width: 1),
        ),
      ),
      tableHead: base.copyWith(fontWeight: FontWeight.w600),
      tableBody: base,
      tableBorder: TableBorder.all(
        color: baseColor.withValues(alpha: 0.18),
        width: 1,
      ),
    );

    return MarkdownBody(
      data: data,
      selectable: true,
      styleSheet: styleSheet,
      onTapLink: (_, href, _) => _openLink(href),
    );
  }

  Future<void> _openLink(String? href) async {
    if (href == null || href.isEmpty) return;
    final uri = Uri.tryParse(href);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return;
    }
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // 忽略无效或无法打开的链接。
    }
  }
}
