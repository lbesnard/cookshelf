import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// The text of an EPUB, one entry per chapter in reading order. Pictures and
/// styling are left out: this is for reading a recipe and copying it.
List<String> epubChapters(Uint8List bytes) {
  final book = ZipDecoder().decodeBytes(bytes);

  String? read(String name) {
    final file = book.findFile(name);
    return file == null ? null : utf8.decode(file.content, allowMalformed: true);
  }

  final container = read('META-INF/container.xml') ?? '';
  final opfPath =
      RegExp(r'full-path\s*=\s*"([^"]+)"').firstMatch(container)?.group(1);
  if (opfPath == null) return [];
  final opf = read(opfPath) ?? '';
  final base = opfPath.contains('/')
      ? opfPath.substring(0, opfPath.lastIndexOf('/') + 1)
      : '';

  String? attribute(String tag, String name) =>
      RegExp('$name\\s*=\\s*"([^"]*)"').firstMatch(tag)?.group(1);

  final manifest = <String, String>{};
  for (final item in RegExp(r'<item\b[^>]*>').allMatches(opf)) {
    final id = attribute(item.group(0)!, 'id');
    final href = attribute(item.group(0)!, 'href');
    if (id != null && href != null) manifest[id] = href;
  }
  final chapters = <String>[];
  for (final ref in RegExp(r'<itemref\b[^>]*>').allMatches(opf)) {
    final href = manifest[attribute(ref.group(0)!, 'idref')];
    if (href == null) continue;
    final html = read(Uri.decodeFull('$base${href.split('#').first}'));
    chapters.add(html == null ? '' : htmlToText(html));
  }
  return chapters;
}

const _entities = {
  '&amp;': '&',
  '&lt;': '<',
  '&gt;': '>',
  '&quot;': '"',
  '&apos;': "'",
  '&nbsp;': ' ',
  '&#39;': "'",
};

String htmlToText(String html) {
  var text = html
      .replaceAll(RegExp(r'<(script|style)\b.*?</\1>', dotAll: true), '')
      .replaceAll(RegExp(r'</?(p|div|br|li|tr|h[1-6]|section)\b[^>]*>'), '\n')
      .replaceAll(RegExp(r'<[^>]+>'), '');
  _entities.forEach((entity, char) => text = text.replaceAll(entity, char));
  text = text.replaceAllMapped(RegExp(r'&#(\d+);'),
      (m) => String.fromCharCode(int.parse(m.group(1)!)));
  return text
      .replaceAll(RegExp(r'[ \t\r\f]+'), ' ')
      .replaceAll(RegExp(r'\n\s*\n+'), '\n\n')
      .trim();
}
