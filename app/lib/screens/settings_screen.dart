import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../downloads.dart';
import '../file_tree.dart';
import '../offline.dart';

/// Downloads storage on the device, and for the admin the server's library:
/// resync, search indexing, OCR and cache.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.offline, this.api});

  final Offline offline;

  /// Given for the server's admin: shows the library tools.
  final Api? api;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late String _storage = widget.offline.storage;
  String? _externalPath;
  bool _checked = false;
  String? _moving;
  String? _cache; // what the server's cache holds, in words
  bool _clearing = false;
  Map<dynamic, dynamic>? _index; // text indexing and OCR progress
  bool _scanning = false;
  Timer? _poll;

  Api? get _admin {
    final api = widget.api;
    return api != null && api.isAdmin && !api.offlineMode ? api : null;
  }

  @override
  void initState() {
    super.initState();
    if (widget.offline.supported) _findExternal();
    _loadCache();
    _loadIndex();
    _poll = Timer.periodic(const Duration(seconds: 4), (_) => _loadIndex());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  String _describe(dynamic data) {
    final files = data['files'] as int;
    if (files == 0) return 'Vide';
    return '$files fichier${files == 1 ? '' : 's'}, '
        '${formatBytes(data['size'] as int)}';
  }

  Future<void> _loadCache() async {
    final api = _admin;
    if (api == null) return;
    try {
      final data = await api.call('GET', '/cache');
      if (mounted) setState(() => _cache = _describe(data));
    } on Object {
      if (mounted) setState(() => _cache = null);
    }
  }

  Future<void> _loadIndex() async {
    final api = _admin;
    if (api == null) return;
    try {
      final data = await api.call('GET', '/index') as Map;
      if (mounted) setState(() => _index = data);
    } on Object {
      // Not reachable right now: keep what is shown.
    }
  }

  void _say(String text) =>
      messengerKey.currentState?.showSnackBar(SnackBar(content: Text(text)));

  Future<void> _resync() async {
    final api = _admin;
    if (api == null || _scanning) return;
    setState(() => _scanning = true);
    try {
      final data = await api.call(
          'POST', '/scan', null, const Duration(minutes: 5)) as Map;
      _say('${data['books']} livres trouvés. Le texte des nouveaux livres '
          'est lu en arrière-plan.');
      await _loadIndex();
    } catch (e) {
      _say('Échec : $e');
    }
    if (mounted) setState(() => _scanning = false);
  }

  Future<void> _ocrAll() async {
    final api = _admin;
    if (api == null) return;
    final todo = _index?['scans_to_ocr'] ?? 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Lire tous les livres scannés ?'),
        content: Text('$todo livre(s) sans texte seront lus par OCR en '
            'arrière-plan sur le serveur. Cela peut prendre longtemps (de '
            'quelques secondes à plusieurs minutes par livre). Vous pouvez '
            'quitter l’application.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Annuler')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Lancer')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final data = await api.call('POST', '/ocr') as Map;
      _say('${data['queued']} livre(s) en file pour l’OCR');
      await _loadIndex();
    } catch (e) {
      _say('$e');
    }
  }

  String _indexText() {
    final index = _index;
    if (index == null) return 'Chargement…';
    final lines = <String>[
      '${index['indexed']} livres sur ${index['total']} lus pour la recherche',
    ];
    final current = index['current'] as String?;
    if (current != null) {
      final pages = index['pages'] as int? ?? 0;
      final name = current.split('/').last;
      lines.add(pages > 0
          ? 'En cours : $name (page ${index['page']}/$pages)'
          : 'En cours : $name');
    }
    final queued = (index['queued_text'] as int) + (index['queued_ocr'] as int);
    if (queued > 0) lines.add('$queued en attente');
    if (index['ocr_available'] != true) {
      lines.add('OCR non installé sur le serveur');
    } else if ((index['scans_to_ocr'] as int) > 0) {
      lines.add('${index['scans_to_ocr']} livre(s) scanné(s) sans texte');
    }
    return lines.join('\n');
  }

  Future<void> _clearCache() async {
    final api = _admin;
    if (api == null || _clearing) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Vider le cache du serveur ?'),
        content: const Text('Les couvertures et les livres de photos '
            'assemblés sont supprimés du serveur. Ils sont refaits au besoin. '
            'Votre bibliothèque n’est pas touchée.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Annuler')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Vider')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _clearing = true);
    try {
      final data = await api.call('DELETE', '/cache');
      if (mounted) setState(() => _cache = _describe(data));
      _say('Cache du serveur vidé');
    } catch (e) {
      _say('Impossible de le vider : $e');
    }
    if (mounted) setState(() => _clearing = false);
  }

  Future<void> _findExternal() async {
    final dir = await widget.offline.externalRoot();
    if (!mounted) return;
    setState(() {
      _externalPath = (dir as dynamic)?.path as String?;
      _checked = true;
    });
  }

  Future<void> _choose(String target) async {
    if (target == _storage || _moving != null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Déplacer les téléchargements vers le stockage ${target == 'external' ? 'externe' : 'interne'} ?'),
        content: const Text('Vos livres téléchargés sont copiés, puis supprimés de '
            'l’ancien emplacement. Cela peut prendre du temps ; gardez '
            'l’application ouverte.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Annuler')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Déplacer')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _moving = 'Démarrage…');
    try {
      await widget.offline
          .moveStorage(target, (s) => mounted ? setState(() => _moving = s) : null);
      _storage = target;
      messengerKey.currentState?.showSnackBar(
          const SnackBar(content: Text('Téléchargements déplacés')));
    } catch (e) {
      messengerKey.currentState
          ?.showSnackBar(SnackBar(content: Text('Impossible de déplacer les téléchargements : $e')));
    }
    if (mounted) setState(() => _moving = null);
  }

  @override
  Widget build(BuildContext context) {
    final busy = _moving != null;
    final index = _index;
    final working = index != null && index['busy'] == true;
    return Scaffold(
      appBar: AppBar(title: const Text('Réglages')),
      body: ListView(
        children: [
          if (widget.offline.supported) ...[
            const ListTile(
                title: Text('Où garder les téléchargements'),
                subtitle: Text('Livres hors ligne et couvertures')),
            if (busy)
              ListTile(
                  leading: const CircularProgressIndicator(),
                  title: Text(_moving!)),
            RadioGroup<String>(
              groupValue: _storage,
              onChanged: (v) => busy || v == null ? null : _choose(v),
              child: Column(
                children: [
                  const RadioListTile<String>(
                    value: 'internal',
                    title: Text('Stockage interne'),
                    subtitle: Text('Privé à l’application. Le plus rapide.'),
                  ),
                  RadioListTile<String>(
                    value: 'external',
                    enabled: _externalPath != null,
                    title: const Text('Stockage externe'),
                    subtitle: Text(!_checked
                        ? 'Recherche…'
                        : _externalPath ??
                            'Aucune carte SD ni stockage externe trouvé'),
                  ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Les fichiers du stockage externe sont supprimés '
                  'si l’application est désinstallée, comme ceux du stockage '
                  'interne.'),
            ),
          ],
          if (_admin != null) ...[
            const Divider(),
            ListTile(
              leading: const Icon(Icons.sync),
              title: const Text('Resynchroniser la bibliothèque'),
              subtitle: const Text('À utiliser après de gros changements. '
                  'La bibliothèque est aussi relue chaque jour.'),
              trailing: _scanning
                  ? const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : null,
              onTap: _resync,
            ),
            ListTile(
              leading: working
                  ? const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.find_in_page_outlined),
              title: const Text('Recherche dans les livres'),
              subtitle: Text(_indexText()),
              isThreeLine: true,
            ),
            ListTile(
              leading: const Icon(Icons.document_scanner_outlined),
              title: const Text('Lire tous les livres scannés (OCR)'),
              subtitle: const Text('Rend les livres en images cherchables '
                  'et permet d’en copier le texte.'),
              enabled: index?['ocr_available'] == true,
              onTap: _ocrAll,
            ),
            ListTile(
              title: const Text('Cache du serveur'),
              subtitle: Text('${_cache ?? 'Chargement…'}\n'
                  'Couvertures et livres de photos assemblés.'),
              isThreeLine: true,
              trailing: _clearing
                  ? const CircularProgressIndicator()
                  : TextButton(
                      onPressed: _cache == null || _cache == 'Vide'
                          ? null
                          : _clearCache,
                      child: const Text('Vider')),
            ),
          ],
        ],
      ),
    );
  }
}
