/// CBZ 漫画容器：读取 zip 中央目录，列出图片页并按需解压单页。
///
/// CBZ 本质是「装了一堆图片的 zip」。这里只扫中央目录（不整包解压），
/// 页列表按自然顺序排（page2 排在 page10 前面），跳过 `__MACOSX/`、
/// 隐藏文件与非图片条目。读取单页支持 store 与 deflate（raw inflate）。
library;

import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data';

import '../../../domain/entities/book.dart' show BookFormat;

/// 支持作为漫画页的图片扩展名。
const Set<String> kCbzImageExtensions = {
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.gif',
  '.bmp',
};

/// 一份打开的 CBZ。
class CbzArchive {
  CbzArchive._(this._file, this._entries);

  final File _file;

  /// 中央目录条目：zip 内路径 → (压缩方式, 压缩大小, 本地头偏移)。
  final Map<String, ({int method, int compressedSize, int localOffset})>
  _entries;

  bool _closed = false;

  /// 打开并解析中央目录；失败（非 zip / 读不出 / 无条目）返回 null。
  static Future<CbzArchive?> open(String filePath) async {
    RandomAccessFile? raf;
    try {
      final file = File(filePath);
      if (!await file.exists()) return null;
      raf = await file.open();
      final length = await raf.length();
      if (length < 22) return null;
      // EOCD 固定 22 字节起，往前最多扫 64KB（zip 注释）。
      final tailLen = length < 65557 ? length : 65557;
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
      final entries =
          <String, ({int method, int compressedSize, int localOffset})>{};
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
          entries[name] = (
            method: method,
            compressedSize: compressedSize,
            localOffset: localOffset,
          );
        }
        p += 46 + nameLen + extraLen + commentLen;
      }
      if (entries.isEmpty) return null;
      return CbzArchive._(file, entries);
    } catch (_) {
      return null;
    } finally {
      await raf?.close();
    }
  }

  void close() => _closed = true;

  /// 漫画页列表（zip 内路径，自然顺序升序；空 = 没有可用图片页）。
  List<String> imagePages() {
    final out = <String>[];
    _entries.forEach((name, _) {
      if (_isComicPageName(name)) out.add(name);
    });
    out.sort(compareNatural);
    return out;
  }

  /// 读取一个条目的完整字节（store / deflate）；失败返回 null。
  Future<Uint8List?> readEntry(String src) async {
    if (_closed) return null;
    final entry =
        _entries[src] ??
        (() {
          final lower = src.toLowerCase();
          for (final e in _entries.entries) {
            if (e.key.toLowerCase() == lower) return e.value;
          }
          return null;
        })();
    if (entry == null) return null;
    RandomAccessFile? reader;
    try {
      reader = await _file.open();
      await reader.setPosition(entry.localOffset);
      final header = await reader.read(30);
      if (header.length < 30 ||
          header[0] != 0x50 ||
          header[1] != 0x4B ||
          header[2] != 0x03 ||
          header[3] != 0x04) {
        return null;
      }
      final nameLen = (header[26] | (header[27] << 8));
      final extraLen = (header[28] | (header[29] << 8));
      await reader.setPosition(entry.localOffset + 30 + nameLen + extraLen);
      final compressed = await reader.read(entry.compressedSize);
      if (compressed.length != entry.compressedSize) return null;
      if (entry.method == 0) return compressed;
      if (entry.method == 8) {
        return Uint8List.fromList(
          ZLibDecoder(raw: true).convert(compressed),
        );
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      await reader?.close();
    }
  }
}

/// 条目名是否像一张漫画页（扩展名 + 跳过 __MACOSX 与隐藏文件）。
bool _isComicPageName(String name) {
  if (name.startsWith('__MACOSX/') || name.startsWith('.')) return false;
  final base = name.split('/').last;
  if (base.startsWith('.')) return false;
  final dot = base.lastIndexOf('.');
  if (dot < 0) return false;
  final ext = base.substring(dot).toLowerCase();
  return kCbzImageExtensions.contains(ext);
}

int _le16(Uint8List b, int i) => b[i] | (b[i + 1] << 8);

int _le32(Uint8List b, int i) =>
    b[i] | (b[i + 1] << 8) | (b[i + 2] << 16) | (b[i + 3] << 24);

/// 「文件名自然顺序」比较：把连续数字当整数比（page2 < page10），
/// 其余按逐字符比较；数字段与非数字段交错时数字段优先按数值排。
int compareNatural(String a, String b) {
  var i = 0;
  var j = 0;
  while (i < a.length && j < b.length) {
    final ca = a.codeUnitAt(i);
    final cb = b.codeUnitAt(j);
    final aDigit = ca >= 0x30 && ca <= 0x39;
    final bDigit = cb >= 0x30 && cb <= 0x39;
    if (aDigit && bDigit) {
      // 各取完整数字段
      var i2 = i;
      var j2 = j;
      while (i2 < a.length && _isDigit(a.codeUnitAt(i2))) {
        i2++;
      }
      while (j2 < b.length && _isDigit(b.codeUnitAt(j2))) {
        j2++;
      }
      final na = int.tryParse(a.substring(i, i2));
      final nb = int.tryParse(b.substring(j, j2));
      if (na != null && nb != null && na != nb) return na.compareTo(nb);
      final c = a.substring(i, i2).compareTo(b.substring(j, j2));
      if (c != 0) return c;
      i = i2;
      j = j2;
      continue;
    }
    if (ca != cb) return ca - cb;
    i++;
    j++;
  }
  return a.length - b.length;
}

bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

/// CBZ 相关的导入错误码（与 ImportException 的 code 对齐）。
const String kCbzEmptyError = 'import.cbz_empty';

/// 阅读器用：格式是否需要图片库（EPUB 精排插图 + CBZ 漫画页）。
bool formatNeedsImageLibrary(BookFormat format) =>
    format == BookFormat.epub || format == BookFormat.cbz;
