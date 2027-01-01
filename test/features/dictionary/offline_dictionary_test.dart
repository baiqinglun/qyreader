/// 离线词典解析、查询与本地持久化。
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:qy_reader/features/dictionary/offline_dictionary.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.root);

  final Directory root;

  @override
  Future<String?> getApplicationSupportPath() async =>
      Directory('${root.path}/support').path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('JSON 词典：map / 数组 / 新华字典字段', () {
    final map = parseDictionaryText(
      '{"阅读": "看书并理解内容", "词典": {"pinyin": "cí diǎn", "definition": "收集词语的工具书"}}',
      source: 'map.json',
    );
    expect(map.map((e) => e.word), ['阅读', '词典']);
    expect(map.last.pinyin, 'cí diǎn');
    expect(map.last.definition, '收集词语的工具书');

    final list = parseDictionaryText(
      '[{"word":"汉字","pinyin":"hàn zì","explanation":"记录汉语的文字"},'
      '{"ci":"词语","explanation":"词和短语"}]',
      source: 'xinhua.json',
    );
    expect(list, hasLength(2));
    expect(list.first.source, 'xinhua.json');
    expect(list.last.word, '词语');
    expect(list.last.definition, '词和短语');
  });

  test('TSV / CSV 解析、表头跳过与空值过滤', () {
    final tsv = parseDictionaryText(
      'word\tpinyin\tdefinition\n测试\tcè shì\t进行检查\n空词条\t\t\n',
      source: 'a.tsv',
    );
    expect(tsv, hasLength(1));
    expect(tsv.single.word, '测试');
    expect(tsv.single.pinyin, 'cè shì');

    final csv = parseDictionaryText(
      'word,pinyin,definition\n"书","shū","装订成册的著作"\n',
      source: 'a.csv',
    );
    expect(csv.single.definition, '装订成册的著作');
  });

  test('无效格式抛 DictionaryImportException', () {
    expect(
      () => parseDictionaryText('   ', source: 'a'),
      throwsA(isA<DictionaryImportException>()),
    );
    expect(
      () => parseDictionaryText('{bad', source: 'a'),
      throwsA(isA<DictionaryImportException>()),
    );
    expect(
      () => parseDictionaryText('只有一行', source: 'a'),
      throwsA(isA<DictionaryImportException>()),
    );
  });

  test('查询规范化与精确 / 前缀 / 包含匹配', () {
    expect(dictionaryQueryKey('  “阅读”。 '), '阅读');
    final dict = OfflineDictionary(const [
      DictionaryEntry(word: '阅读', pinyin: 'yuè dú', definition: '看书'),
      DictionaryEntry(word: '阅读器', definition: '阅读工具'),
      DictionaryEntry(word: '深阅读', definition: '深入阅读'),
      DictionaryEntry(word: 'Hello', definition: '你好'),
    ]);
    expect(dict.lookup('阅读').first.definition, '看书');
    expect(dict.lookup('阅读').map((e) => e.word), ['阅读', '阅读器']);
    expect(dict.lookup('hello').first.word, 'Hello');
    expect(dict.lookup('读').map((e) => e.word), contains('深阅读'));
    expect(dict.lookup('不存在的词'), isEmpty);
  });

  test('控制器导入 / 重载 / 删除来源 / 清空', () async {
    final root = await Directory.systemTemp.createTemp('qy-dict-');
    addTearDown(() => root.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(root);
    final source = File('${root.path}/sample.json')
      ..writeAsStringSync('{"测试": "进行试验", "阅读": "看书"}');

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(offlineDictionaryProvider.notifier);
    final count = await controller.importFromFile(source.path);
    expect(count, 2);
    final state = container.read(offlineDictionaryProvider);
    expect(state.sources, ['sample.json']);
    expect(await controller.lookup('测试'), hasLength(1));
    expect(controller.countForSource('sample.json'), 2);

    // 重新创建容器从 library.json 恢复
    final second = ProviderContainer();
    addTearDown(second.dispose);
    final secondController = second.read(offlineDictionaryProvider.notifier);
    await secondController.ensureLoaded();
    expect(await secondController.lookup('阅读'), hasLength(1));

    await controller.removeSource('sample.json');
    expect(container.read(offlineDictionaryProvider).entries, isEmpty);
    await controller.importFromFile(source.path);
    await controller.clearAll();
    expect(container.read(offlineDictionaryProvider).entries, isEmpty);
  });
}
