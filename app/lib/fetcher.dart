import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:http/http.dart' as http;

import 'api.dart';

/// Gets one file from the server onto the device.
abstract class Fetcher {
  factory Fetcher() => Platform.isAndroid ? BackgroundFetcher() : HttpFetcher();

  /// Completes once [target] is complete on disk. [id] names the download, so
  /// that asking again for one that is still running waits for it.
  Future<void> fetch(String id, Uri uri, File target,
      {required String title, required void Function(int) onPercent});

  Future<bool> isActive(String id);

  Future<void> cancel(List<String> ids);
}

/// A plain download, which lives and dies with the app.
class HttpFetcher implements Fetcher {
  @override
  Future<void> fetch(String id, Uri uri, File target,
      {required String title, required void Function(int) onPercent}) async {
    final client = http.Client();
    try {
      final response = await client.send(http.Request('GET', uri));
      if (response.statusCode != 200) {
        throw ApiException(response.statusCode, 'Download failed');
      }
      final total = response.contentLength ?? 0;
      var received = 0;
      var shown = -1;
      final partial = File('${target.path}.part');
      await response.stream.map((chunk) {
        received += chunk.length;
        final percent = total <= 0 ? 0 : received * 100 ~/ total;
        if (percent != shown) onPercent(shown = percent);
        return chunk;
      }).pipe(partial.openWrite());
      await partial.rename(target.path);
    } finally {
      client.close();
    }
  }

  @override
  Future<bool> isActive(String id) async => false;

  @override
  Future<void> cancel(List<String> ids) async {}
}

/// Hands the download to Android, so it carries on while the app is in the
/// background, with its progress in a notification.
class BackgroundFetcher implements Fetcher {
  static Future<void>? _setup;

  Future<void> _ready() => _setup ??= () async {
        final downloader = FileDownloader();
        // A foreground service has no 9 minute limit. It needs the
        // "running" notification below.
        await downloader.configure(
            androidConfig: [(Config.runInForeground, Config.always)]);
        downloader.configureNotification(
          running: const TaskNotification('{displayName}', 'Downloading…'),
          complete: const TaskNotification('{displayName}', 'Saved for offline use'),
          error: const TaskNotification('{displayName}', 'Download failed'),
          paused: const TaskNotification('{displayName}', 'Download paused'),
          progressBar: true,
        );
        await downloader.start();
      }();

  @override
  Future<void> fetch(String id, Uri uri, File target,
      {required String title, required void Function(int) onPercent}) async {
    await _ready();
    final downloader = FileDownloader();
    if (await isActive(id)) {
      // Started before the app was last closed: wait for that one.
      while (await isActive(id)) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (target.existsSync()) return;
    }
    final permissions = downloader.permissions;
    if (await permissions.status(PermissionType.notifications) !=
        PermissionStatus.granted) {
      // Downloads work without it; there is just no notification.
      await permissions.request(PermissionType.notifications);
    }
    final (baseDirectory, directory, filename) =
        await Task.split(filePath: target.path);
    final result = await downloader.download(
      DownloadTask(
        taskId: id,
        url: uri.toString(),
        baseDirectory: baseDirectory,
        directory: directory,
        filename: filename,
        displayName: title,
        updates: Updates.statusAndProgress,
        allowPause: true,
        retries: 3,
      ),
      onProgress: (progress) {
        if (progress >= 0) onPercent((progress * 100).floor());
      },
    );
    switch (result.status) {
      case TaskStatus.complete:
        return;
      case TaskStatus.canceled:
        throw ApiException(0, 'Download cancelled');
      default:
        throw ApiException(result.responseStatusCode ?? 0,
            result.exception?.description ?? 'Download failed');
    }
  }

  @override
  Future<bool> isActive(String id) async {
    await _ready();
    return await FileDownloader().taskForId(id) != null;
  }

  @override
  Future<void> cancel(List<String> ids) async {
    if (ids.isEmpty) return;
    await _ready();
    await FileDownloader().cancelTasksWithIds(ids);
  }
}
