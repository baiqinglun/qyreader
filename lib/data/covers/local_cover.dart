/// 本地封面读取与规范化：校验大小、真实图片格式与像素尺寸，
/// 纠正 EXIF 方向并缩放压缩为 JPEG，避免坏图或超大文件替换现有封面。
library;

import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'douban_cover.dart';

const int kLocalCoverMaxBytes = 15 * 1024 * 1024;
const int kLocalCoverMaxPixels = 16000000;
const int kLocalCoverMinDimension = 40;
const int kLocalCoverMaxDimension = 8000;
const int kLocalCoverMaxEdge = 512;
const int kLocalCoverJpegQuality = 82;

const _kMissingFile = CoverError('图片文件不存在或无法访问');
const _kEmptyFile = CoverError('图片文件为空');
const _kOversizeFile = CoverError('图片文件过大（上限 15 MB）');
const _kUnsupportedOrCorrupt = CoverError('无法解析该图片，请选择有效的 JPG、PNG 或 WebP 图片');
const _kBadDimensions = CoverError('图片尺寸不合适或过大，请选择其他图片');

bool _isAllowedDecoder(img.Decoder decoder) =>
    decoder is img.JpegDecoder ||
    decoder is img.PngDecoder ||
    decoder is img.WebPDecoder ||
    decoder is img.GifDecoder ||
    decoder is img.BmpDecoder;

/// 校验并规范化本地图片字节为 JPEG 封面字节。
Uint8List normalizeLocalCover(Uint8List data) {
  if (data.isEmpty) throw _kEmptyFile;
  if (data.length > kLocalCoverMaxBytes) throw _kOversizeFile;
  try {
    final decoder = img.findDecoderForData(data);
    if (decoder == null || !_isAllowedDecoder(decoder)) {
      throw _kUnsupportedOrCorrupt;
    }
    final info = decoder.startDecode(data);
    if (info == null) throw _kUnsupportedOrCorrupt;
    final width = info.width;
    final height = info.height;
    if (width < kLocalCoverMinDimension ||
        height < kLocalCoverMinDimension ||
        width > kLocalCoverMaxDimension ||
        height > kLocalCoverMaxDimension ||
        width * height > kLocalCoverMaxPixels) {
      throw _kBadDimensions;
    }
    final raw = decoder.decodeFrame(0);
    if (raw == null) throw _kUnsupportedOrCorrupt;
    final decoded = img.bakeOrientation(raw);
    final resized =
        decoded.width <= kLocalCoverMaxEdge &&
            decoded.height <= kLocalCoverMaxEdge
        ? decoded
        : img.copyResize(
            decoded,
            width: decoded.width >= decoded.height ? kLocalCoverMaxEdge : null,
            height: decoded.height > decoded.width ? kLocalCoverMaxEdge : null,
            interpolation: img.Interpolation.average,
          );
    return Uint8List.fromList(
      img.encodeJpg(resized, quality: kLocalCoverJpegQuality),
    );
  } on CoverError {
    rethrow;
  } catch (_) {
    throw _kUnsupportedOrCorrupt;
  }
}

/// 读取并规范化本地图片文件。
Future<Uint8List> loadLocalCoverFile(String path) async {
  final trimmed = path.trim();
  if (trimmed.isEmpty) throw _kMissingFile;
  final file = File(trimmed);
  if (!await file.exists()) throw _kMissingFile;
  final int length;
  try {
    length = await file.length();
  } on FileSystemException {
    throw _kMissingFile;
  }
  if (length <= 0) throw _kEmptyFile;
  if (length > kLocalCoverMaxBytes) throw _kOversizeFile;
  final Uint8List bytes;
  try {
    bytes = await file.readAsBytes();
  } on FileSystemException {
    throw _kMissingFile;
  }
  return Isolate.run(() => normalizeLocalCover(bytes));
}
