/// 从本地选择并预览更换书籍封面。
library;

import '../../../core/widgets/app_dialog.dart';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../data/covers/douban_cover.dart';
import '../../../data/covers/local_cover.dart';
import '../../../domain/entities/book.dart';

typedef LocalCoverFilePicker = Future<String?> Function();

Future<String?> _defaultPickLocalCoverPath() async {
  final picked = await FilePicker.pickFiles(
    type: FileType.image,
    allowMultiple: false,
    withData: false,
  );
  if (picked == null || picked.files.isEmpty) return null;
  final path = picked.files.single.path;
  return (path == null || path.isEmpty) ? null : path;
}

/// 选择本地图片、校验解码、弹窗预览并经用户确认后替换封面。
///
/// 返回 `true` 表示封面已成功写入并更新数据库。
Future<bool> showLocalCoverPicker(
  BuildContext context,
  WidgetRef ref,
  Book book, {
  LocalCoverFilePicker? pickFile,
  Future<Uint8List> Function(String path)? loadFile,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final String? sourcePath;
  try {
    sourcePath = await (pickFile ?? _defaultPickLocalCoverPath)();
  } catch (_) {
    if (messenger != null && messenger.mounted) {
      messenger.showSnackBar(const SnackBar(content: Text('无法打开图片选择器，请重试')));
    }
    return false;
  }
  if (sourcePath == null || sourcePath.isEmpty || !context.mounted) {
    return false;
  }

  final Uint8List jpeg;
  try {
    jpeg = await (loadFile ?? loadLocalCoverFile)(sourcePath);
  } catch (e) {
    if (messenger != null && messenger.mounted) {
      messenger.showSnackBar(
        SnackBar(content: Text(e is CoverError ? e.message : '无法读取该图片，请重试')),
      );
    }
    return false;
  }
  if (!context.mounted) return false;

  final confirm = await showAppConfirmDialog(
    context: context,
    title: '更换封面？',
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Image.memory(jpeg, height: 240, fit: BoxFit.contain),
        const SizedBox(height: 12),
        Text('仅替换《${book.title}》的封面，保留书名、作者和阅读进度。'),
      ],
    ),
    confirmLabel: '确认更换',
  );
  if (!confirm || !context.mounted) return false;

  try {
    final repo = await ref.read(bookRepositoryProvider.future);
    await repo.replaceCover(book, jpeg);
    if (messenger != null && messenger.mounted) {
      messenger.showSnackBar(const SnackBar(content: Text('已更换封面')));
    }
    return true;
  } catch (_) {
    if (messenger != null && messenger.mounted) {
      messenger.showSnackBar(
        const SnackBar(content: Text('封面保存失败，请检查存储空间或重新打开书籍')),
      );
    }
    return false;
  }
}
