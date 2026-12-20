import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/models.dart';

void main() {
  test('links and suggestions survive saving for offline use', () {
    final lesson = Lesson.fromJson({
      'id': 'l',
      'title': 'T',
      'items': <dynamic>[],
      'links': [
        {'media_id': 'v', 'document_id': 'p', 'page': 3}
      ],
      'suggestions': [
        {'media_id': 'w', 'document_id': 'q', 'page': 1}
      ],
    });
    final copy = Lesson.fromJson(lesson.toJson());
    expect(copy.links['v']!.documentId, 'p');
    expect(copy.links['v']!.page, 3);
    expect(copy.suggestions['w']!.documentId, 'q');
  });
}
