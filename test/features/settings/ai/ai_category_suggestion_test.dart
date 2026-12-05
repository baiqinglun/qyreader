import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/domain/entities/book.dart';
import 'package:qy_reader/features/settings/ai/ai_category_suggestion.dart';

void main() {
  test('解析有效分类建议并去除空白', () {
    final result = parseAiCategorySuggestions(
      '{"suggestions":[{"bookId":"a","category":" 小说 "}]}',
      {'a'},
    );
    expect(result.single.category, '小说');
  });

  test('拒绝未知及重复书籍', () {
    expect(
      () => parseAiCategorySuggestions(
        '{"suggestions":[{"bookId":"b","category":"小说"}]}',
        {'a'},
      ),
      throwsFormatException,
    );
    expect(
      () => parseAiCategorySuggestions(
        '{"suggestions":[{"bookId":"a","category":"小说"},{"bookId":"a","category":"历史"}]}',
        {'a'},
      ),
      throwsFormatException,
    );
  });

  test('只有显式空标签列表表示清空，拒绝损坏的标签列表', () {
    expect(
      () => parseAiBookPlanSuggestions(
        '{"suggestions":[{"bookId":"a","tags":[false]}]}',
        {'a'},
      ),
      throwsFormatException,
    );
    expect(
      parseAiBookPlanSuggestions('{"suggestions":[{"bookId":"a","tags":[]}]}', {
        'a',
      }).single.tags,
      isEmpty,
    );
  });

  test('parseAiBookPlanSuggestions 支持代码块包裹与多字段书籍操作', () {
    const raw = '''```json
{
  "suggestions": [
    {
      "bookId": "a",
      "category": "科幻",
      "tags": ["硬科幻", "必读"],
      "title": "三体（全集）",
      "author": "刘慈欣",
      "readStatus": "finished",
      "rating": 5,
      "favorite": true,
      "pinned": true
    }
  ]
}
```''';
    final result = parseAiBookPlanSuggestions(raw, {'a'});
    expect(result, hasLength(1));
    final item = result.single;
    expect(item.category, '科幻');
    expect(item.tags, ['硬科幻', '必读']);
    expect(item.title, '三体（全集）');
    expect(item.author, '刘慈欣');
    expect(item.readStatus, BookReadStatus.finished);
    expect(item.rating, 5);
    expect(item.favorite, isTrue);
    expect(item.pinned, isTrue);
  });
}
