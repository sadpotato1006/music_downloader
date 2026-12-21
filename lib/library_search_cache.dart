import 'dart:io';

import 'package:path/path.dart' as p;

import 'coalescing_write_queue.dart';
import 'storage_json_codec.dart';

/// Rebuildable local search data. Each entry holds two strings: either pinyin
/// initials and full spelling, or a file signature and normalized lyric text.
class LibrarySearchCache {
  LibrarySearchCache(
    this.directory,
    this.fileName, {
    this.maxCodeUnits = 16 * 1024 * 1024,
  });

  final Future<Directory> Function() directory;
  final String fileName;
  final int maxCodeUnits;
  final _entries = <String, List<String>>{};
  final _writes = CoalescingWriteQueue();
  static const _codec = StorageJsonCodec();
  int _units = 0;
  bool _dirty = false;
  bool _closed = false;
  File? _file;
  Future<void>? _loading;

  Map<String, List<String>> get entries => _entries;
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final file = _file = File(p.join((await directory()).path, fileName));
      if (!await file.exists()) return;
      final data = await _codec.decode(await file.readAsString(), _decode);
      for (final entry in data.entries) {
        if (!_entries.containsKey(entry.key)) _insert(entry.key, entry.value);
      }
    } catch (_) {
      // A missing plugin, unreadable cache or outdated format is a cache miss.
    }
  }

  static Map<String, List<String>> _decode(Object? json) => {
    if (json is Map<String, dynamic>)
      for (final entry in json.entries)
        if (entry.value case [String first, String second])
          entry.key: [first, second],
  };

  void put(String key, List<String> value) {
    if (_closed) return;
    _insert(key, value);
    _dirty = true;
  }

  void close() => _closed = true;

  void _insert(String key, List<String> value) {
    final previous = _entries.remove(key);
    if (previous != null) {
      _units -= key.length + previous.first.length + previous.last.length;
    }
    final size = key.length + value.first.length + value.last.length;
    if (size > maxCodeUnits) return;
    _units += size;
    _entries[key] = value;
    while (_units > maxCodeUnits || _entries.length > 100000) {
      final oldest = _entries.keys.first;
      final removed = _entries.remove(oldest)!;
      _units -= oldest.length + removed.first.length + removed.last.length;
    }
  }

  Future<void> flush() async {
    if (!_dirty) return _writes.flush();
    _dirty = false;
    await _writes.enqueue(() async {
      await load();
      final file = _file;
      if (file == null) return;
      final temp = File(
        '${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
      );
      try {
        final content = await _codec.encode(
          Map.of(_entries),
          entries: _entries.length,
          textCodeUnits: _units,
        );
        await temp.writeAsString(content);
        await temp.rename(file.path);
      } on FileSystemException {
        // Search and application data saves do not depend on this disposable cache.
      } finally {
        try {
          if (await temp.exists()) await temp.delete();
        } on FileSystemException {
          // The cache directory can disappear during shutdown.
        }
      }
    });
  }
}
