import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

class ApiException implements Exception {
  ApiException(this.status, this.message);
  final int status;
  final String message;
  @override
  String toString() => message;
}

/// The server tried to convert a file and could not. Unlike a lost
/// connection, waiting longer won't help.
class ConversionFailed extends ApiException {
  ConversionFailed(String message) : super(500, message);
}

/// The server connection and the logged-in session.
class Api extends ChangeNotifier {
  Api(this._prefs, {http.Client? client}) : _client = client ?? http.Client() {
    server = _prefs.getString('server') ?? '';
    token = _prefs.getString('token');
    username = _prefs.getString('username') ?? '';
    isAdmin = _prefs.getBool('is_admin') ?? false;
    // The web app is served by the server it talks to.
    if (kIsWeb) {
      const override = String.fromEnvironment('COOKSHELF_SERVER');
      server = override.isNotEmpty
          ? override
          : Uri.base.resolve('.').toString().replaceAll(RegExp(r'/$'), '');
    }
  }

  final SharedPreferences _prefs;
  final http.Client _client;

  late String server;
  String? token;
  late String username;
  late bool isAdmin;

  SharedPreferences get prefs => _prefs;

  /// null in preferences means "follow the device".
  ThemeMode get themeMode => switch (_prefs.getString('theme')) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };

  Future<void> setDarkMode(bool dark) async {
    await _prefs.setString('theme', dark ? 'dark' : 'light');
    notifyListeners();
  }

  bool get loggedIn => token != null;

  /// The user chose not to use the server at all: nothing is sent, and the
  /// app uses what is on the device. Changes are queued.
  bool get offlineMode => _prefs.getBool('offline_mode') ?? false;

  Future<void> setOfflineMode(bool on) async {
    await _prefs.setBool('offline_mode', on);
    notifyListeners();
  }

  Uri _uri(String path) => Uri.parse('$server/api$path');

  /// URL usable by video and PDF widgets.
  Uri fileUri(String itemId, {bool download = false, String? quality}) =>
      _uri('/items/$itemId/file').replace(queryParameters: {
        'token': token ?? '',
        if (download) 'download': '1',
        if (quality != null) 'quality': quality,
      });

  /// The lesson's cover picture. Lessons without one give a 404.
  Uri coverUri(String lessonId) => _uri('/lessons/$lessonId/cover')
      .replace(queryParameters: {'token': token ?? ''});

  Future<dynamic> call(String method, String path,
      [Object? body, Duration timeout = const Duration(seconds: 60)]) async {
    if (offlineMode && path != '/login') {
      throw ApiException(0, 'Offline mode is on');
    }
    final request = http.Request(method, _uri(path));
    if (token != null) request.headers['Authorization'] = 'Bearer $token';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final response = await http.Response.fromStream(
      await _client.send(request).timeout(timeout),
    );
    dynamic data;
    try {
      data = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      data = null;
    }
    if (response.statusCode >= 400) {
      if (response.statusCode == 401 && token != null) await _forget();
      final message = data is Map ? data['error'] as String? : null;
      throw ApiException(
          response.statusCode, message ?? 'Error ${response.statusCode}');
    }
    return data;
  }

  Future<void> login(
      String serverUrl, String user, String password, bool remember) async {
    if (!kIsWeb) {
      server = normaliseServerUrl(serverUrl);
    }
    final data = await call('POST', '/login', {
      'username': user,
      'password': password,
      'remember': remember,
    }) as Map<String, dynamic>;
    token = data['token'] as String;
    username = data['username'] as String;
    isAdmin = data['is_admin'] as bool;
    await _prefs.setString('server', server);
    await _prefs.setString('username', username);
    if (remember) {
      await _prefs.setString('token', token!);
      await _prefs.setBool('is_admin', isAdmin);
    } else {
      await _prefs.remove('token');
    }
    notifyListeners();
  }

  Future<void> logout() async {
    try {
      await call('POST', '/logout');
    } catch (_) {
      // Offline: still forget the session on this device.
    }
    await _forget();
  }

  Future<void> _forget() async {
    token = null;
    await _prefs.remove('token');
    notifyListeners();
  }
}
