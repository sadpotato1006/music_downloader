import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

typedef CoverBytesFetcher =
    Future<Uint8List?> Function(String url, Map<String, String> headers);

/// Lightweight bounded disk cache for online track covers.
class CoverCacheService {
  CoverCacheService({
    Future<Directory?> Function()? directory,
    CoverBytesFetcher? fetcher,
    this.maxBytes = 64 * 1024 * 1024,
    this.maxAge = const Duration(days: 14),
    this.maxEntryBytes = 5 * 1024 * 1024,
  }) : _directory = directory ?? _defaultDirectory,
       _fetcher = fetcher ?? _defaultFetch;

  static final CoverCacheService instance = CoverCacheService();

  final Future<Directory?> Function() _directory;
  final CoverBytesFetcher _fetcher;
  final int maxBytes;
  final Duration maxAge;
  final int maxEntryBytes;

  final Map<String, File> _memoryHits = {};
  final Map<String, Future<File?>> _inFlight = {};
  Future<Directory?>? _rootFuture;
  Future<void>? _pruning;

  static String cacheKey(String url) =>
      sha256.convert(utf8.encode(url)).toString();

  static Future<Directory?> _defaultDirectory() async {
    try {
      final support = await getApplicationSupportDirectory();
      return Directory(p.join(support.path, 'cover_cache'));
    } on Object {
      return null;
    }
  }

  static Future<Uint8List?> _defaultFetch(
    String url,
    Map<String, String> headers,
  ) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return null;
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.getUrl(uri);
      headers.forEach(request.headers.set);
      final response = await request.close().timeout(
        const Duration(seconds: 12),
      );
      if (response.statusCode >= 400) {
        await response.drain<void>();
        return null;
      }
      if (response.contentLength > 5 * 1024 * 1024) {
        await response.drain<void>();
        return null;
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (builder.length + chunk.length > 5 * 1024 * 1024) {
          return null;
        }
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      return bytes.isEmpty ? null : bytes;
    } on Object {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  File? peek(String url) => _memoryHits[cacheKey(url)];

  Future<File?> getOrFetch(
    String url, {
    Map<String, String> headers = const {},
  }) {
    final key = cacheKey(url);
    final existing = _memoryHits[key];
    if (existing != null) return Future.value(existing);
    return _inFlight[key] ??= _resolve(url, key, headers).whenComplete(() {
      _inFlight.remove(key);
    });
  }

  Future<File?> _resolve(
    String url,
    String key,
    Map<String, String> headers,
  ) async {
    final root = await (_rootFuture ??= _directory());
    if (root == null) return null;
    try {
      if (!await root.exists()) {
        await root.create(recursive: true);
      }
      final target = File(p.join(root.path, '$key.img'));
      if (await target.exists()) {
        final stat = await target.stat();
        if (stat.size > 0 &&
            stat.size <= maxEntryBytes &&
            DateTime.now().difference(stat.modified) <= maxAge) {
          try {
            await target.setLastModified(DateTime.now());
          } on Object {
            // Touching mtime is best-effort.
          }
          _memoryHits[key] = target;
          return target;
        }
        try {
          await target.delete();
        } on Object {
          // Ignore stale cleanup failures.
        }
      }

      final bytes = await _fetcher(url, headers);
      if (bytes == null || bytes.isEmpty || bytes.length > maxEntryBytes) {
        return null;
      }
      final temp = File(
        p.join(root.path, '$key.${DateTime.now().microsecondsSinceEpoch}.tmp'),
      );
      await temp.writeAsBytes(bytes, flush: true);
      try {
        await temp.rename(target.path);
      } on FileSystemException {
        if (await target.exists()) await target.delete();
        await temp.rename(target.path);
      }
      _memoryHits[key] = target;
      unawaited(_pruneBestEffort(root));
      return target;
    } on Object {
      return null;
    }
  }

  Future<void> _pruneBestEffort(Directory root) async {
    try {
      await (_pruning ??= _prune(root).whenComplete(() => _pruning = null));
    } on Object {
      // Cache pruning is best-effort.
    }
  }

  Future<void> _prune(Directory root) async {
    if (!await root.exists()) return;
    final entries = <(File, int, DateTime)>[];
    var totalBytes = 0;
    await for (final entity in root.list()) {
      if (entity is! File) continue;
      final ext = p.extension(entity.path);
      if (ext == '.tmp') {
        try {
          final stat = await entity.stat();
          if (DateTime.now().difference(stat.modified) >
              const Duration(minutes: 10)) {
            await entity.delete();
          }
        } on Object {
          // Ignore in-flight temp files.
        }
        continue;
      }
      if (ext != '.img') continue;
      final stat = await entity.stat();
      totalBytes += stat.size;
      entries.add((entity, stat.size, stat.modified));
    }
    entries.sort((a, b) => a.$3.compareTo(b.$3));
    for (final (file, size, modified) in entries) {
      if (totalBytes <= maxBytes &&
          DateTime.now().difference(modified) <= maxAge) {
        continue;
      }
      final key = p.basenameWithoutExtension(file.path);
      if (_inFlight.containsKey(key)) continue;
      try {
        if (await file.exists()) await file.delete();
        _memoryHits.remove(key);
        totalBytes -= size;
      } on Object {
        // Ignore deletion races.
      }
    }
  }
}
