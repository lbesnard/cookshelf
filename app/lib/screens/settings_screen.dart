import 'package:flutter/material.dart';

import '../api.dart';
import '../downloads.dart';
import '../file_tree.dart';
import '../offline.dart';

/// Where downloaded lessons are kept.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.offline, this.api});

  final Offline offline;

  /// Given for the server's admin: shows the server's cache.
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

  Api? get _admin {
    final api = widget.api;
    return api != null && api.isAdmin && !api.offlineMode ? api : null;
  }

  @override
  void initState() {
    super.initState();
    _findExternal();
    _loadCache();
  }

  String _describe(dynamic data) {
    final files = data['files'] as int;
    if (files == 0) return 'Empty';
    return '$files converted ${files == 1 ? 'file' : 'files'}, '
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

  Future<void> _clearCache() async {
    final api = _admin;
    if (api == null || _clearing) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear the server cache?'),
        content: const Text('Converted videos are deleted from the server for '
            'everyone. They are made again when someone needs them. Your '
            'library is not touched.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Clear')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _clearing = true);
    try {
      final data = await api.call('DELETE', '/cache');
      if (mounted) setState(() => _cache = _describe(data));
      messengerKey.currentState
          ?.showSnackBar(const SnackBar(content: Text('Server cache cleared')));
    } catch (e) {
      messengerKey.currentState
          ?.showSnackBar(SnackBar(content: Text('Could not clear it: $e')));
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
        title: Text('Move downloads to ${target == 'external' ? 'external' : 'internal'} storage?'),
        content: const Text('Your downloaded lessons are copied over, then '
            'removed from the old place. This can take a while; keep the app '
            'open.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Move')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _moving = 'Starting…');
    try {
      await widget.offline
          .moveStorage(target, (s) => mounted ? setState(() => _moving = s) : null);
      _storage = target;
      messengerKey.currentState?.showSnackBar(
          const SnackBar(content: Text('Downloads moved')));
    } catch (e) {
      messengerKey.currentState
          ?.showSnackBar(SnackBar(content: Text('Could not move downloads: $e')));
    }
    if (mounted) setState(() => _moving = null);
  }

  @override
  Widget build(BuildContext context) {
    final busy = _moving != null;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          const ListTile(
              title: Text('Where to keep downloads'),
              subtitle: Text('Offline lessons, videos and covers')),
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
                  title: Text('Internal storage'),
                  subtitle: Text('Private to the app. Fastest.'),
                ),
                RadioListTile<String>(
                  value: 'external',
                  enabled: _externalPath != null,
                  title: const Text('External storage'),
                  subtitle: Text(!_checked
                      ? 'Looking…'
                      : _externalPath ??
                          'No SD card or external storage found'),
                ),
              ],
            ),
          ),
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Files on external storage are removed when the app '
                'is uninstalled, like those on internal storage.'),
          ),
          if (_admin != null) ...[
            const Divider(),
            ListTile(
              title: const Text('Server cache'),
              subtitle: Text('${_cache ?? 'Looking…'}\n'
                  'Converted videos. Ones unused for a while are removed '
                  'automatically.'),
              isThreeLine: true,
              trailing: _clearing
                  ? const CircularProgressIndicator()
                  : TextButton(
                      onPressed: _cache == null || _cache == 'Empty'
                          ? null
                          : _clearCache,
                      child: const Text('Clear')),
            ),
          ],
        ],
      ),
    );
  }
}
