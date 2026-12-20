import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../models.dart';

/// Searches inside every book, not just titles. Pops with the result tapped:
/// a page, or (page 0) just a book.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key, required this.api, this.initial = ''});

  final Api api;
  final String initial;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  late final _controller = TextEditingController(text: widget.initial);
  Timer? _wait;
  List<SearchHit> _pages = [];
  List<Map<String, dynamic>> _books = [];
  bool _loading = false;
  String? _error;
  String _shown = '';

  @override
  void initState() {
    super.initState();
    if (widget.initial.trim().isNotEmpty) _search(widget.initial);
  }

  @override
  void dispose() {
    _wait?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _typed(String text) {
    _wait?.cancel();
    _wait = Timer(const Duration(milliseconds: 350), () => _search(text));
  }

  Future<void> _search(String text) async {
    final query = text.trim();
    if (query.isEmpty) {
      setState(() {
        _pages = [];
        _books = [];
        _error = null;
        _shown = '';
      });
      return;
    }
    if (widget.api.offlineMode) {
      setState(() => _error = 'La recherche dans les livres demande le serveur.');
      return;
    }
    setState(() => _loading = true);
    try {
      final data = await widget.api.call(
          'GET', '/search?q=${Uri.encodeQueryComponent(query)}') as Map;
      if (!mounted || _controller.text.trim() != query) return;
      setState(() {
        _shown = query;
        _error = null;
        _books = List<Map<String, dynamic>>.from(data['books'] as List);
        _pages = [
          for (final p in data['pages'] as List)
            SearchHit.fromJson(p as Map<String, dynamic>),
        ];
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
    if (mounted) setState(() => _loading = false);
  }

  /// The snippet with the matched words in bold.
  Widget _snippet(String snippet) {
    final style = Theme.of(context).textTheme.bodyMedium;
    final spans = <TextSpan>[];
    final parts = snippet.replaceAll('\n', ' ').split('\x02');
    spans.add(TextSpan(text: parts.first));
    for (final part in parts.skip(1)) {
      final end = part.split('\x03');
      spans.add(TextSpan(
          text: end.first, style: const TextStyle(fontWeight: FontWeight.bold)));
      if (end.length > 1) spans.add(TextSpan(text: end.skip(1).join()));
    }
    return Text.rich(TextSpan(style: style, children: spans),
        maxLines: 3, overflow: TextOverflow.ellipsis);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _controller,
          autofocus: true,
          decoration: const InputDecoration(
              hintText: 'Chercher une recette, un ingrédient…',
              border: InputBorder.none),
          textInputAction: TextInputAction.search,
          onChanged: _typed,
          onSubmitted: _search,
        ),
        bottom: _loading
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator())
            : null,
      ),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!)))
          : _shown.isEmpty
              ? const Center(
                  child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                      'Cherche dans le texte de tous vos livres. Les accents sont ignorés.\\n'
                      'Les livres scannés doivent d’abord être lus par OCR.',
                      textAlign: TextAlign.center),
                ))
              : _pages.isEmpty && _books.isEmpty
                  ? const Center(child: Text('Aucun résultat'))
                  : ListView(
                      children: [
                        if (_books.isNotEmpty) ...[
                          const ListTile(
                              dense: true,
                              title: Text('Livres',
                                  style: TextStyle(fontWeight: FontWeight.bold))),
                          for (final b in _books)
                            ListTile(
                              leading: const Icon(Icons.menu_book_outlined),
                              title: Text(b['title'] as String),
                              subtitle: (b['author'] as String).isEmpty
                                  ? null
                                  : Text(b['author'] as String),
                              onTap: () => Navigator.pop(
                                  context,
                                  SearchHit(
                                      itemId: '',
                                      bookId: b['id'] as String,
                                      bookTitle: b['title'] as String,
                                      bookAuthor: b['author'] as String,
                                      page: 0,
                                      snippet: '')),
                            ),
                        ],
                        if (_pages.isNotEmpty) ...[
                          const ListTile(
                              dense: true,
                              title: Text('Dans les pages',
                                  style: TextStyle(fontWeight: FontWeight.bold))),
                          for (final hit in _pages)
                            ListTile(
                              title: Text(
                                  '${hit.bookTitle} · p. ${hit.page}'),
                              subtitle: _snippet(hit.snippet),
                              onTap: () => Navigator.pop(context, hit),
                            ),
                        ],
                      ],
                    ),
    );
  }
}
