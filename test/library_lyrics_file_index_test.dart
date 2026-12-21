import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qingting/library_lyrics_file_index.dart';
import 'package:qingting/library_search_cache.dart';
import 'package:qingting/models.dart';

void main() {
  test(
    'cached lyrics survive restart and follow audio and sidecar changes',
    () async {
      final dir = await Directory.systemTemp.createTemp('qingting-index-');
      addTearDown(() => dir.delete(recursive: true));
      final audio = await File.fromUri(dir.uri.resolve('song.mp3')).create();
      final sidecar = File.fromUri(dir.uri.resolve('song.lrc'));
      final track = DownloadedTrack(
        id: 'song',
        title: 'Song',
        artist: '',
        path: audio.path,
        format: 'mp3',
        downloadedAt: DateTime(2026),
        sourceUrl: '',
      );
      var reads = 0;
      String? embedded;
      LibraryLyricsFileIndex index() => LibraryLyricsFileIndex(
        LibrarySearchCache(() async => dir, 'lyrics.json'),
        readEmbedded: (_) async {
          reads++;
          return embedded;
        },
      );
      var lyrics = index();
      expect(await lyrics.read(track), '');
      await lyrics.cache.flush();
      lyrics = index();
      expect(await lyrics.read(track), '');
      expect(reads, 1);
      await sidecar.writeAsString('First line');
      expect(await lyrics.read(track), 'firstline');
      await lyrics.cache.flush();
      lyrics = index();
      expect(await lyrics.read(track), 'firstline');
      expect(reads, 2);
      await sidecar.writeAsString('Changed line');
      expect(await lyrics.read(track), 'changedline');
      await sidecar.delete();
      expect(await lyrics.read(track), '');
      embedded = 'New tag';
      await audio.writeAsBytes([1, 2, 3]);
      expect(await lyrics.read(track), 'newtag');
      expect(await lyrics.read(track.copyWith(metadataLyrics: '')), '');
      await lyrics.cache.flush();
    },
  );
}
