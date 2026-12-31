import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/opds/opds_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeSecureStorage extends FlutterSecureStorage {
  final Map<String, String> _data = {};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => _data[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      _data.remove(key);
    } else {
      _data[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _data.remove(key);
  }
}

void main() {
  test('OpdsStore upserts, keeps password on null, clears on empty, removes', () async {
    SharedPreferences.setMockInitialValues({});
    final fakeSecure = _FakeSecureStorage();
    final store = OpdsStore(secure: fakeSecure);

    final created = await store.upsert(
      name: '我的书库',
      url: 'http://127.0.0.1:8080/opds',
      username: 'user',
      password: 'pw1',
    );
    expect(created.hasPassword, isTrue);
    expect(await store.readPassword(created.id), 'pw1');

    // password: null -> 保留原密码
    final updated = await store.upsert(
      id: created.id,
      name: '家庭书库',
      url: 'http://127.0.0.1:8080/opds',
      username: 'user',
      password: null,
    );
    expect(updated.name, '家庭书库');
    expect(updated.hasPassword, isTrue);
    expect(await store.readPassword(created.id), 'pw1');

    // password: '' -> 清除密码
    final cleared = await store.upsert(
      id: created.id,
      name: '家庭书库',
      url: 'http://127.0.0.1:8080/opds',
      username: 'user',
      password: '',
    );
    expect(cleared.hasPassword, isFalse);
    expect(await store.readPassword(created.id), isNull);

    await store.remove(created.id);
    expect(await store.loadServers(), isEmpty);
  });
}
