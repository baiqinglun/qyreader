/// EPUB 内嵌图片的运行时支撑：按需解压 zip 条目、读图片头拿尺寸、
/// 解码位图（带缓存与淘汰）。
///
/// 为什么不用 `ZipDecoder().decodeBytes(整本书)`：一本带插图的书图片
/// 解压后可达上百 MB，整包解压会把真机内存打爆。这里自己读 zip 中央
/// 目录，只把当前要显示的条目按偏移读出来、按条目做 raw inflate，
/// 原始字节与解码后的位图各挂一层 LRU。
///
/// 尺寸读取只解析 PNG/JPEG/GIF/WebP 的文件头（不整图解码），一章几
/// 张图的尺寸在几十毫秒内就绪；尺寸没就绪时排版用 4:3 满宽兜底，
/// 尺寸到位后 [NativeImageLibrary.revision] 递增，阅读面整章重排。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/parsers/epub/epub_image_ref.dart';
import '../../../domain/entities/book.dart';
import 'native_chapter_source.dart';

/// 原始图片字节的缓存上限（近似值；超出淘汰最早访问的条目）。
const int _kRawCacheBytes = 48 << 20;

/// 解码位图的缓存上限（近似字节；按 w×h×4 估算）。
const int _kDecodedCacheBytes = 64 << 20;

/// EPUB 图片库。一次打开对应一本书，`autoDispose` 离开阅读页时释放。
class NativeImageLibrary extends ChangeNotifier implements ImageDimsSource {
  NativeImageLibrary._(this._raf, this._entries, this._entriesLower);

  final RandomAccessFile _raf;
  bool _disposed = false;
  final Map<String, _ZipEntry> _entries;
  final Map<String, _ZipEntry> _entriesLower;

  /// 打开书籍文件并解析 zip 中央目录；失败（非 zip / 读不出）返回 null。
  static Future<NativeImageLibrary?> open(String filePath) async {
    RandomAccessFile? raf;
    var retained = false;
    try {
      raf = await File(filePath).open();
      final length = await raf.length();
      if (length < 22) return null;
      // EOCD 固定 22 字节起，往前最多扫 64KB（zip 注释）。
      final tailLen = math.min(length, 65557);
      await raf.setPosition(length - tailLen);
      final tail = await raf.read(tailLen);
      var eocd = -1;
      for (var i = tail.length - 22; i >= 0; i--) {
        if (tail[i] == 0x50 &&
            tail[i + 1] == 0x4B &&
            tail[i + 2] == 0x05 &&
            tail[i + 3] == 0x06) {
          eocd = i;
          break;
        }
      }
      if (eocd < 0) return null;
      final cdSize = _le32(tail, eocd + 12);
      final cdOffset = _le32(tail, eocd + 16);
      if (cdSize <= 0 || cdOffset < 0 || cdOffset + cdSize > length) {
        return null;
      }
      await raf.setPosition(cdOffset);
      final cd = await raf.read(cdSize);
      final entries = <String, _ZipEntry>{};
      var p = 0;
      while (p + 46 <= cd.length &&
          cd[p] == 0x50 &&
          cd[p + 1] == 0x4B &&
          cd[p + 2] == 0x01 &&
          cd[p + 3] == 0x02) {
        final method = _le16(cd, p + 10);
        final compressedSize = _le32(cd, p + 20);
        final nameLen = _le16(cd, p + 28);
        final extraLen = _le16(cd, p + 30);
        final commentLen = _le16(cd, p + 32);
        final localOffset = _le32(cd, p + 42);
        if (p + 46 + nameLen > cd.length) break;
        final name = utf8.decode(
          cd.sublist(p + 46, p + 46 + nameLen),
          allowMalformed: true,
        );
        if (name.isNotEmpty && localOffset >= 0) {
          entries[name] = _ZipEntry(
            method: method,
            compressedSize: compressedSize,
            localOffset: localOffset,
          );
        }
        p += 46 + nameLen + extraLen + commentLen;
      }
      if (entries.isEmpty) return null;
      retained = true;
      return NativeImageLibrary._(raf, entries, _lowerIndex(entries));
    } catch (_) {
      return null;
    } finally {
      if (!retained) await raf?.close();
    }
  }

  static Map<String, _ZipEntry> _lowerIndex(Map<String, _ZipEntry> entries) {
    final out = <String, _ZipEntry>{};
    entries.forEach((name, entry) => out.putIfAbsent(name.toLowerCase(), () => entry));
    return out;
  }

  // ---- 条目读取 ----

  final Map<String, Uint8List> _rawCache = <String, Uint8List>{};
  var _rawCacheBytes = 0;

  /// zip 里是否真的有这个条目（缺图直接不发起解码）。
  bool canLoad(String src) =>
      _entries.containsKey(src) || _entriesLower.containsKey(src.toLowerCase());

  /// 读一个 zip 条目的原始字节（store / deflate 都支持）；失败返回 null。
  Future<Uint8List?> readEntry(String src) async {
    if (_disposed) return null;
    final cached = _rawCache[src];
    if (cached != null) {
      // 触碰一次：挪到队尾（LinkedHashMap 按插入序淘汰）。
      _rawCache.remove(src);
      _rawCache[src] = cached;
      return cached;
    }
    final entry =
        _entries[src] ?? _entriesLower[src.toLowerCase()];
    if (entry == null) return null;
    RandomAccessFile? reader;
    try {
      // Each read owns its cursor: parallel dimension/decode requests cannot
      // interleave seek/read operations on a shared RandomAccessFile.
      reader = await File(_raf.path).open();
      // 局部文件头 30 字节起：文件名长度 + 扩展长度之后才是数据区。
      await reader.setPosition(entry.localOffset);
      final header = await reader.read(30);
      if (header.length < 30 ||
          header[0] != 0x50 ||
          header[1] != 0x4B ||
          header[2] != 0x03 ||
          header[3] != 0x04) {
        return null;
      }
      final nameLen = _le16(header, 26);
      final extraLen = _le16(header, 28);
      await reader.setPosition(entry.localOffset + 30 + nameLen + extraLen);
      final compressed = await reader.read(entry.compressedSize);
      if (compressed.length < entry.compressedSize) return null;
      Uint8List bytes;
      if (entry.method == 0) {
        bytes = compressed;
      } else if (entry.method == 8) {
        final inflated = ZLibCodec(raw: true).decoder.convert(compressed);
        bytes = Uint8List.fromList(inflated);
      } else {
        return null;
      }
      if (_disposed) return null;
      final previous = _rawCache.remove(src);
      if (previous != null) _rawCacheBytes -= previous.length;
      _rawCache[src] = bytes;
      _rawCacheBytes += bytes.length;
      while (_rawCacheBytes > _kRawCacheBytes && _rawCache.length > 1) {
        final oldest = _rawCache.keys.first;
        _rawCacheBytes -= _rawCache.remove(oldest)!.length;
      }
      return bytes;
    } catch (_) {
      return null;
    } finally {
      await reader?.close();
    }
  }

  // ---- 尺寸 ----

  /// src → 内在尺寸；null = 已确认解析失败/缺图。未加载过的 src 不在表里。
  final Map<String, (int, int)?> _dims = <String, (int, int)?>{};
  final Map<String, Future<void>> _dimsInFlight = <String, Future<void>>{};
  int _revision = 0;

  /// 尺寸表的版本号：每次有新尺寸（含「确认缺图」）落表就递增。
  /// 阅读面监听它触发整章重排。
  int get revision => _revision;

  /// 内在尺寸；没加载过返回 null（调用方用兜底尺寸，到位后重排）。
  @override
  (int, int)? dimsOf(String src) => _dims[src];

  /// 是否已确认缺图/解析失败（排版按极小占位处理，不再等重排）。
  @override
  bool isBroken(String src) => _dims.containsKey(src) && _dims[src] == null;

  /// [refs] 是否都已拿到尺寸（含确认缺图的）。
  bool hasDimsFor(Iterable<EpubImageRef> refs) {
    for (final ref in refs) {
      if (!_dims.containsKey(ref.src)) return false;
    }
    return true;
  }

  /// 确保一批引用的尺寸就绪（去重、跳过在途请求）。每张图完成都会
  /// 递增 [revision] 并通知监听者。
  Future<void> ensureDims(Iterable<EpubImageRef> refs) async {
    if (_disposed) return;
    final srcs = <String>{for (final ref in refs) ref.src};
    final pending = <Future<void>>[];
    for (final src in srcs) {
      if (_dims.containsKey(src)) continue;
      final inFlight = _dimsInFlight[src];
      if (inFlight != null) {
        pending.add(inFlight);
        continue;
      }
      final task = _loadDims(src);
      _dimsInFlight[src] = task;
      pending.add(task);
    }
    if (pending.isNotEmpty) {
      await Future.wait(pending);
    }
  }

  Future<void> _loadDims(String src) async {
    try {
      final bytes = await readEntry(src);
      final size = bytes == null ? null : imageSizeOf(bytes);
      if (_disposed) return;
      _dims[src] = size;
      _revision++;
      notifyListeners();
    } catch (_) {
      if (_disposed) return;
      _dims[src] = null;
      _revision++;
      notifyListeners();
    } finally {
      _dimsInFlight.remove(src)?.ignore();
    }
  }

  // ---- 解码 ----

  final Map<String, ui.Image> _decoded = <String, ui.Image>{};
  final Map<String, Future<ui.Image?>> _decoding = <String, Future<ui.Image?>>{};
  var _decodedBytes = 0;

  /// 已解码位图（同步取；没有则返回 null，调用方发起 [decode]）。
  ui.Image? decodedSync(String src, int targetWidth) =>
      _decoded['$src|$targetWidth'];

  /// 解码一张图片到目标宽度（等比缩放；用于按显示宽度省内存）。
  /// 失败/缺图返回 null（不重复尝试，由 [canLoad] 先行过滤）。
  /// Returns an owned handle. The caller must dispose it; cache eviction
  /// cannot invalidate an image still being displayed.
  Future<ui.Image?> decode(String src, {required int targetWidth}) async {
    if (_disposed || isBroken(src)) return null;
    final key = '$src|$targetWidth';
    final cached = _decoded.remove(key);
    if (cached != null) {
      _decoded[key] = cached;
      return cached.clone();
    }
    final task = _decoding.putIfAbsent(
      key, () => _decode(key, src, targetWidth),
    );
    try {
      await task;
      if (_disposed) return null;
      return _decoded[key]?.clone();
    } finally {
      _decoding.remove(key)?.ignore();
    }
  }

  Future<ui.Image?> _decode(String key, String src, int targetWidth) async {
    ui.Codec? codec;
    try {
      final bytes = await readEntry(src);
      if (_disposed || bytes == null) return null;
      codec = await ui.instantiateImageCodec(
        bytes, targetWidth: targetWidth > 0 ? targetWidth : null,
      );
      final frame = await codec.getNextFrame();
      final image = frame.image;
      if (_disposed) {
        image.dispose();
        return null;
      }
      _decoded[key] = image;
      _decodedBytes += image.width * image.height * 4;
      while (_decodedBytes > _kDecodedCacheBytes && _decoded.length > 1) {
        final evicted = _decoded.remove(_decoded.keys.first)!;
        _decodedBytes -= evicted.width * evicted.height * 4;
        evicted.dispose();
      }
      return image;
    } catch (_) {
      if (!_disposed && !isBroken(src)) {
        _dims[src] = null;
        _revision++;
        notifyListeners();
      }
      return null;
    } finally {
      codec?.dispose();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final image in _decoded.values) {
      image.dispose();
    }
    _decoded.clear();
    _decodedBytes = 0;
    _rawCache.clear();
    _rawCacheBytes = 0;
    _dimsInFlight.clear();
    _raf.closeSync();
    super.dispose();
  }
}

/// zip 条目（来自中央目录；大小与偏移都以中央目录为准）。
class _ZipEntry {
  const _ZipEntry({
    required this.method,
    required this.compressedSize,
    required this.localOffset,
  });

  final int method;
  final int compressedSize;
  final int localOffset;
}

int _le16(Uint8List b, int at) => b[at] | (b[at + 1] << 8);

int _le32(Uint8List b, int at) =>
    b[at] |
    (b[at + 1] << 8) |
    (b[at + 2] << 16) |
    (b[at + 3] << 24);

/// 解析 PNG/JPEG/GIF/WebP 文件头拿内在尺寸（不解码整图）。
/// 解析不了返回 null（调用方按兜底尺寸处理）。
(int, int)? imageSizeOf(Uint8List b) {
  if (b.length >= 24 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4E &&
      b[3] == 0x47) {
    // PNG：IHDR 固定在 16~23（宽/高各 4 字节大端）。
    final w = _be32(b, 16);
    final h = _be32(b, 20);
    return w > 0 && h > 0 ? (w, h) : null;
  }
  if (b.length >= 10 &&
      b[0] == 0x47 &&
      b[1] == 0x49 &&
      b[2] == 0x46) {
    // GIF：逻辑屏幕尺寸在 6~9（小端）。
    final w = b[6] | (b[7] << 8);
    final h = b[8] | (b[9] << 8);
    return w > 0 && h > 0 ? (w, h) : null;
  }
  if (b.length >= 25 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50) {
    return _webpSize(b);
  }
  if (b.length >= 4 && b[0] == 0xFF && b[1] == 0xD8) {
    return _jpegSize(b);
  }
  return null;
}

int _be32(Uint8List b, int at) =>
    (b[at] << 24) |
    (b[at + 1] << 16) |
    (b[at + 2] << 8) |
    b[at + 3];

(int, int)? _jpegSize(Uint8List b) {
  var i = 2;
  while (i + 4 < b.length) {
    if (b[i] != 0xFF) {
      i++;
      continue;
    }
    final marker = b[i + 1];
    if (marker == 0xFF || marker == 0x00) {
      i++;
      continue;
    }
    // 无载荷段（SOI/EOI/RST）。
    if (marker == 0xD8 ||
        marker == 0xD9 ||
        (marker >= 0xD0 && marker <= 0xD7)) {
      i += 2;
      continue;
    }
    if (i + 4 > b.length) return null;
    final len = (b[i + 2] << 8) | b[i + 3];
    final isSof =
        marker >= 0xC0 &&
        marker <= 0xCF &&
        marker != 0xC4 && // DHT
        marker != 0xC8 && // JPG
        marker != 0xCC; // DAC
    if (isSof) {
      if (i + 9 > b.length) return null;
      final h = (b[i + 5] << 8) | b[i + 6];
      final w = (b[i + 7] << 8) | b[i + 8];
      return w > 0 && h > 0 ? (w, h) : null;
    }
    i += 2 + len;
  }
  return null;
}

(int, int)? _webpSize(Uint8List b) {
  final fourcc = String.fromCharCodes(b.sublist(12, 16));
  if (fourcc == 'VP8X') {
    if (b.length < 30) return null;
    final w = 1 + (b[24] | (b[25] << 8) | (b[26] << 16));
    final h = 1 + (b[27] | (b[28] << 8) | (b[29] << 16));
    return w > 0 && h > 0 ? (w, h) : null;
  }
  if (fourcc == 'VP8 ') {
    if (b.length < 30) return null;
    if (b[23] != 0x9D || b[24] != 0x01 || b[25] != 0x2A) return null;
    final w = ((b[26] | (b[27] << 8)) & 0x3FFF);
    final h = ((b[28] | (b[29] << 8)) & 0x3FFF);
    return w > 0 && h > 0 ? (w, h) : null;
  }
  if (fourcc == 'VP8L') {
    if (b.length < 25 || b[20] != 0x2F) return null;
    final bits =
        b[21] | (b[22] << 8) | (b[23] << 16) | (b[24] << 24);
    final w = (bits & 0x3FFF) + 1;
    final h = ((bits >> 14) & 0x3FFF) + 1;
    return w > 0 && h > 0 ? (w, h) : null;
  }
  return null;
}

/// 图片尺寸查询的最小接口（[NativeImageLibrary] 实现；测试用假源替换）。
abstract class ImageDimsSource {
  /// 内在尺寸；没加载过返回 null。
  (int, int)? dimsOf(String src);

  /// 是否已确认缺图/解析失败。
  bool isBroken(String src);
}

/// 图片排版上下文：把原书引用换算成显示尺寸（排版与渲染共用一套口径，
/// 保证「预留的行高」与「画出来的图片」一致）。
class ImageLayoutContext {
  const ImageLayoutContext({
    required this.library,
    required this.contentWidth,
    required this.maxHeight,
  });

  final ImageDimsSource library;

  /// 版心宽度（正文可用宽度；CSS 百分比与满宽缩放按它算）。
  final double contentWidth;

  /// 单页正文高度上限（图片高超过它会被等比压到一页内）。
  final double maxHeight;

  /// 显示尺寸 `(宽, 高)`。缩放规则与 HTML 一致：显式尺寸优先（超宽按比
  /// 例压回版心内），否则按内在尺寸满宽显示，小图不放大；高度封顶到一页。
  (double, double) sizeFor(EpubImageRef ref) {
    final cw = contentWidth.clamp(40.0, 4096.0);
    final maxH = math.max(1.0, maxHeight - 48);
    (double, double) clamp2(double w, double h) {
      if (w > cw) {
        final k = cw / w;
        w = cw;
        h *= k;
      }
      if (h > maxH) {
        final k = maxH / h;
        h = maxH;
        w *= k;
      }
      return (math.max(1.0, w), math.max(1.0, h));
    }
    // 已确认缺图/坏图：只占一个极小的位置，不再等重排。
    if (library.isBroken(ref.src)) return (4, 1);

    final dims = library.dimsOf(ref.src);
    final aspect = dims != null && dims.$1 > 0 ? dims.$2 / dims.$1 : 0.75;

    final wPct = ref.widthPct;
    final wPx = ref.widthPx;
    final hPx = ref.heightPx;
    if (wPct != null) {
      final w = cw * wPct.clamp(0.05, 1.0);
      return clamp2(w, w * aspect);
    }
    if (wPx != null && hPx != null && hPx > 0) {
      return clamp2(wPx, hPx);
    }
    if (wPx != null) {
      return clamp2(wPx, wPx * aspect);
    }
    if (hPx != null && hPx > 0) {
      return clamp2(hPx / aspect, hPx);
    }
    if (dims != null && dims.$1 > 0) {
      return clamp2(dims.$1.toDouble(), dims.$2.toDouble());
    }
    // 尺寸未就绪：按 4:3 满宽兜底，尺寸到位后 revision 递增触发重排。
    return clamp2(cw, cw * 0.75);
  }
}

/// 每本书一个图片库（离开阅读页自动释放）。
final nativeImageLibraryProvider =
    FutureProvider.autoDispose.family<NativeImageLibrary?, NativeChaptersKey>((
      ref,
      key,
    ) async {
      // EPUB 精排插图与 CBZ 漫画页共用一套按需读取链路。
      if (key.format != BookFormat.epub && key.format != BookFormat.cbz) {
        return null;
      }
      NativeImageLibrary? library;
      var disposed = false;
      ref.onDispose(() {
        disposed = true;
        library?.dispose();
      });
      final opened = await NativeImageLibrary.open(key.path);
      if (disposed) {
        opened?.dispose();
        return null;
      }
      library = opened;
      return opened;
    });
