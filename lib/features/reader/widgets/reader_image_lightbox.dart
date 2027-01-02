/// 阅读器正文插图全屏灯箱（支持双指缩放、双击放大/还原、保存到相册）
/// 以及暗色主题下的柔和压暗滤镜。
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:gal/gal.dart';

import '../../../app/theme/reading_theme.dart';
import '../native/native_images.dart';

/// 暗色主题下柔和压暗图片的矩阵滤镜（避免白底插图刺眼）。
const ColorFilter kNightImageDimFilter = ColorFilter.matrix(<double>[
  0.76, 0, 0, 0, 0, //
  0, 0.76, 0, 0, 0, //
  0, 0, 0.74, 0, 0, //
  0, 0, 0, 1, 0, //
]);

/// 打开全屏看图灯箱（从 EPUB/CBZ 图片库按需读取原图字节）。
Future<void> showReaderImageLightbox(
  BuildContext context, {
  required NativeImageLibrary library,
  required String src,
  String alt = '',
  required ReadingTheme theme,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭图片预览',
    barrierColor: Colors.black.withValues(alpha: 0.92),
    transitionDuration: const Duration(milliseconds: 200),
    pageBuilder: (dialogContext, _, _) => _ReaderImageLightbox(
      library: library,
      src: src,
      alt: alt,
      theme: theme,
    ),
    transitionBuilder: (_, animation, _, child) => FadeTransition(
      opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
      child: child,
    ),
  );
}

class _ReaderImageLightbox extends StatefulWidget {
  const _ReaderImageLightbox({
    required this.library,
    required this.src,
    required this.alt,
    required this.theme,
  });

  final NativeImageLibrary library;
  final String src;
  final String alt;
  final ReadingTheme theme;

  @override
  State<_ReaderImageLightbox> createState() => _ReaderImageLightboxState();
}

class _ReaderImageLightboxState extends State<_ReaderImageLightbox> {
  final TransformationController _transform = TransformationController();
  Uint8List? _bytes;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final bytes = await widget.library.readEntry(widget.src);
    if (!mounted) return;
    setState(() {
      _bytes = bytes;
      _loading = false;
    });
  }

  void _toggleZoom() {
    final current = _transform.value.getMaxScaleOnAxis();
    if (current > 1.2) {
      _transform.value = Matrix4.identity();
    } else {
      _transform.value = Matrix4.diagonal3Values(2.5, 2.5, 1);
    }
  }

  Future<void> _saveImage() async {
    final bytes = _bytes;
    if (bytes == null || _saving) return;
    setState(() => _saving = true);
    try {
      await Gal.putImageBytes(bytes);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已保存到相册')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('保存失败：$e')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    return Material(
      key: const ValueKey('reader-image-lightbox'),
      type: MaterialType.transparency,
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            onTap: () => Navigator.of(context).maybePop(),
            onDoubleTap: _bytes == null ? null : _toggleZoom,
            child: Center(
              child: _loading
                  ? const CircularProgressIndicator(color: Colors.white70)
                  : _bytes == null
                  ? const Text(
                      '图片读取失败',
                      style: TextStyle(color: Colors.white70, fontSize: 14),
                    )
                  : InteractiveViewer(
                      transformationController: _transform,
                      minScale: 1,
                      maxScale: 5,
                      child: Image.memory(
                        _bytes!,
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                      ),
                    ),
            ),
          ),
          // 顶部操作栏
          Positioned(
            top: safe.top + 8,
            left: 12,
            right: 12,
            child: Row(
              children: [
                IconButton(
                  tooltip: '关闭',
                  color: Colors.white,
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black.withValues(alpha: 0.45),
                  ),
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: const Icon(Icons.close_rounded),
                ),
                const Spacer(),
                if (_bytes != null)
                  IconButton(
                    key: const ValueKey('reader-image-lightbox-save'),
                    tooltip: '保存到相册',
                    color: Colors.white,
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black.withValues(alpha: 0.45),
                    ),
                    onPressed: _saving ? null : _saveImage,
                    icon: _saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.download_rounded),
                  ),
              ],
            ),
          ),
          // 图片说明
          if (widget.alt.trim().isNotEmpty)
            Positioned(
              left: 20,
              right: 20,
              bottom: safe.bottom + 16,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    widget.alt.trim(),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
