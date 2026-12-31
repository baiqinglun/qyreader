/// OPDS 书源列表持久化与安全凭据存储。
///
/// 书源元数据（名称 / URL / 用户名）存在 SharedPreferences；
/// 密码统一进 flutter_secure_storage，不进明文 prefs、不写日志。
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'opds_models.dart';

const String kOpdsServersPrefsKey = 'opds.servers.v1';
const String _kOpdsPasswordPrefix = 'opds.password.';

/// 书源仓库（读写元数据 + 密码）。
class OpdsStore {
  OpdsStore({
    FlutterSecureStorage? secure,
    Future<SharedPreferences>? prefs,
  }) : _secure = secure ?? const FlutterSecureStorage(),
       _prefsFuture = prefs ?? SharedPreferences.getInstance();

  final FlutterSecureStorage _secure;
  final Future<SharedPreferences> _prefsFuture;

  /// 读取全部已保存的书源。
  Future<List<OpdsServer>> loadServers() async {
    final prefs = await _prefsFuture;
    final raw = prefs.getString(kOpdsServersPrefsKey);
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final servers = <OpdsServer>[];
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          final server = OpdsServer.fromJson(item);
          if (server.id.isNotEmpty && server.url.isNotEmpty) {
            servers.add(server);
          }
        }
      }
      return servers;
    } catch (_) {
      return const [];
    }
  }

  Future<void> _saveServers(List<OpdsServer> servers) async {
    final prefs = await _prefsFuture;
    await prefs.setString(
      kOpdsServersPrefsKey,
      jsonEncode([for (final s in servers) s.toJson()]),
    );
  }

  /// 读取指定书源的密码（未保存返回 null）。
  Future<String?> readPassword(String serverId) async {
    try {
      final value = await _secure.read(key: '$_kOpdsPasswordPrefix$serverId');
      return (value == null || value.isEmpty) ? null : value;
    } catch (_) {
      return null;
    }
  }

  /// 保存或更新一个书源。
  ///
  /// [password]：
  /// - 传 `null` 表示保持原密码不变（编辑场景）；
  /// - 传空串 `''` 表示清除密码；
  /// - 传非空串表示覆盖写入新密码。
  Future<OpdsServer> upsert({
    String? id,
    required String name,
    required String url,
    String? username,
    String? password,
  }) async {
    final servers = List<OpdsServer>.from(await loadServers());
    final cleanName = name.trim();
    final cleanUrl = url.trim();
    final cleanUser = username?.trim();
    final targetId = (id == null || id.trim().isEmpty)
        ? const Uuid().v4()
        : id.trim();
    final existingIdx = servers.indexWhere((s) => s.id == targetId);
    final existing = existingIdx >= 0 ? servers[existingIdx] : null;

    var hasPassword = existing?.hasPassword ?? false;
    if (password != null) {
      if (password.isEmpty) {
        try {
          await _secure.delete(key: '$_kOpdsPasswordPrefix$targetId');
        } catch (_) {}
        hasPassword = false;
      } else {
        await _secure.write(
          key: '$_kOpdsPasswordPrefix$targetId',
          value: password,
        );
        hasPassword = true;
      }
    }

    final saved = OpdsServer(
      id: targetId,
      name: cleanName.isEmpty ? cleanUrl : cleanName,
      url: cleanUrl,
      username: (cleanUser == null || cleanUser.isEmpty) ? null : cleanUser,
      hasPassword: hasPassword,
      addedAt: existing?.addedAt ?? DateTime.now().millisecondsSinceEpoch,
    );

    if (existingIdx >= 0) {
      servers[existingIdx] = saved;
    } else {
      servers.add(saved);
    }
    await _saveServers(servers);
    return saved;
  }

  /// 删除书源及其安全存储中的密码。
  Future<void> remove(String serverId) async {
    final servers = List<OpdsServer>.from(await loadServers());
    servers.removeWhere((s) => s.id == serverId);
    await _saveServers(servers);
    try {
      await _secure.delete(key: '$_kOpdsPasswordPrefix$serverId');
    } catch (_) {}
  }
}

/// 全局 OPDS 存储实例 Provider。
final opdsStoreProvider = Provider<OpdsStore>((ref) => OpdsStore());

/// 响应式书源列表状态。
class OpdsServersNotifier extends AsyncNotifier<List<OpdsServer>> {
  @override
  Future<List<OpdsServer>> build() => ref.watch(opdsStoreProvider).loadServers();

  Future<OpdsServer> upsert({
    String? id,
    required String name,
    required String url,
    String? username,
    String? password,
  }) async {
    final saved = await ref
        .read(opdsStoreProvider)
        .upsert(
          id: id,
          name: name,
          url: url,
          username: username,
          password: password,
        );
    state = AsyncData(await ref.read(opdsStoreProvider).loadServers());
    return saved;
  }

  Future<void> remove(String serverId) async {
    await ref.read(opdsStoreProvider).remove(serverId);
    state = AsyncData(await ref.read(opdsStoreProvider).loadServers());
  }
}

/// 全局 OPDS 书源列表 Provider。
final opdsServersProvider =
    AsyncNotifierProvider<OpdsServersNotifier, List<OpdsServer>>(
      OpdsServersNotifier.new,
    );
