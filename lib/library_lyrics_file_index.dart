import 'dart:io';

import 'package:path/path.dart' as p;

import 'id3_lyrics_embedder.dart';
import 'library_search.dart';
import 'library_search_cache.dart';
import 'models.dart';

class LibraryLyricsFileIndex {
  LibraryLyricsFileIndex(
    this.cache, {
    this.readEmbedded = Id3LyricsEmbedder.extractLyrics,
  });

  final LibrarySearchCache cache;
  final Future<String?> Function(File) readEmbedded;

  Future<String> read(DownloadedTrack track) async {
    final edited = track.metadataLyrics;
    if (edited != null) return LibrarySearch.normalize(edited);
    await cache.load();
    final audio = File(track.path);
    final base = p.withoutExtension(track.path);
    final files = [
      audio,
      File('$base.lrc'),
      if (!Platform.isWindows) File('$base.LRC'),
    ];
    Future<List<FileStat>> stats() => Future.wait(files.map((f) => f.stat()));
    final before = await stats();
    if (before.first.type != FileSystemEntityType.file) return '';
    String signature(List<FileStat> values) => [
      track.format.toLowerCase(),
      for (final value in values)
        value.type == FileSystemEntityType.file
            ? '${value.size}/${value.modified.microsecondsSinceEpoch}'
            : '-',
    ].join('|');
    final stamp = signature(before);
    final key = p.normalize(audio.absolute.path);
    final cached = cache.entries[key];
    if (cached != null && cached.first == stamp) return cached.last;

    String? lyrics;
    var readFailed = false;
    if (track.format.toLowerCase() == 'mp3') {
      try {
        lyrics = await readEmbedded(audio);
      } catch (_) {
        readFailed = true;
      }
    }
    for (var i = 1; i < files.length && (lyrics?.trim().isEmpty ?? true); i++) {
      if (before[i].type != FileSystemEntityType.file) continue;
      try {
        lyrics = await files[i].readAsString();
      } catch (_) {
        readFailed = true;
      }
    }
    final normalized = LibrarySearch.normalize(lyrics ?? '');
    if (!readFailed && stamp == signature(await stats())) {
      cache.put(key, [stamp, normalized]);
    }
    return normalized;
  }
}
