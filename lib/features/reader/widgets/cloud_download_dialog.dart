/// 打开「云端才有」的书时的确认与下载中弹窗（按需下载，v2.33.0）。
library;

import '../../../core/widgets/app_dialog.dart';
import 'package:flutter/material.dart';

import '../../../domain/entities/book.dart';

/// 询问是否从云端下载这本书；返回用户是否同意（取消 / 点外部 = false）。
Future<bool> showCloudDownloadConfirm(BuildContext context, Book book) async {
  final sizeText = _sizeText(book.fileSize);
  return showAppConfirmDialog(
    context: context,
    title: '从云端下载',
    message:
        '《${book.title}》还没有下载到本地（约 $sizeText）。'
        '阅读前需要先从云端下载这本书。',
    confirmLabel: '下载',
    confirmKey: const ValueKey('reader-download-confirm'),
  );
}

/// 下载中的弹窗内容：转圈 + 「正在下载《书名》的书籍…」。
Widget cloudDownloadProgress(Book book) {
  return AlertDialog(
    title: const Text('正在下载'),
    content: Row(
      children: [
        const SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2.5),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Text(
            '正在下载《${book.title}》的书籍…',
            style: const TextStyle(height: 1.4),
          ),
        ),
      ],
    ),
  );
}

String _sizeText(int bytes) {
  if (bytes >= 1024 * 1024) {
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) {
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }
  return '$bytes B';
}
