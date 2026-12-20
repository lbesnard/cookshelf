import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cookshelf/epub_text.dart';

Uint8List epub(List<String> chapters) {
  final archive = Archive();
  void add(String name, String text) {
    final bytes = utf8.encode(text);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add('META-INF/container.xml',
      '<container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>');
  add(
      'OEBPS/content.opf',
      '<package><manifest>'
      '${[for (var n = 0; n < chapters.length; n++) '<item id="c$n" href="c$n.xhtml"/>'].join()}'
      '</manifest><spine>'
      '${[for (var n = 0; n < chapters.length; n++) '<itemref idref="c$n"/>'].join()}'
      '</spine></package>');
  for (var n = 0; n < chapters.length; n++) {
    add('OEBPS/c$n.xhtml',
        '<html><head><style>p{}</style></head><body><h1>Titre</h1><p>${chapters[n]}</p></body></html>');
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  test('chapters come out in reading order as plain text', () {
    final chapters = epubChapters(
        epub(['Un souffle au <b>fromage</b> &amp; au thym', 'Des crêpes']));
    expect(chapters.length, 2);
    expect(chapters[0], contains('Un souffle au fromage & au thym'));
    expect(chapters[0], isNot(contains('<')));
    expect(chapters[0], isNot(contains('p{}')));
    expect(chapters[1], contains('Des crêpes'));
  });

  test('something that is not an EPUB gives no chapters', () {
    final archive = Archive()..addFile(ArchiveFile('x.txt', 1, [65]));
    expect(epubChapters(Uint8List.fromList(ZipEncoder().encode(archive))), isEmpty);
  });
}
