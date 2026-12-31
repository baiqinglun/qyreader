/// 对象存储抽象（S3 语义子集）。
///
/// v1 先用 [LocalObjectStore]（本地目录模拟桶）；接入真实 S3（minio SDK）
/// 时实现同一接口即可替换，同步引擎不感知存储形态。
library;

/// 对象存储。
abstract interface class ObjectStore {
  /// 写入对象（同 key 覆盖）。
  Future<void> put(String key, List<int> bytes);

  /// 读取对象；不存在返回 null。
  Future<List<int>?> get(String key);

  /// 对象是否存在（只查元数据，不下载内容）。
  Future<bool> exists(String key);

  /// 列举某前缀下的全部 key（递归）。
  Future<List<String>> list(String prefix);

  /// 列举某前缀下的 key 与对象最后修改时间（递归）。
  ///
  /// 用于增量拉取：只下载比上次拉取更新的对象，避免每次同步把
  /// 全量 ops 重新下载一遍。实现不了时间的后端可以返回 0。
  Future<List<({String key, int modifiedAtMs})>> listDetailed(String prefix);

  /// 删除对象（不存在视为成功）。
  Future<void> delete(String key);
}

/// 对象元数据摘要（用于下载与缓存清理完整性校验）。
typedef ObjectStat = ({int size, String? sha256});

/// 可选能力：查询对象元数据而不下载全文。
abstract interface class ObjectStatStore {
  /// 返回对象大小（字节）与可选 sha256；对象不存在返回 null。
  Future<ObjectStat?> stat(String key);
}
