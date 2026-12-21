import 'package:flutter_test/flutter_test.dart';
import 'package:qingting/song_file_access.dart';

void main() {
  test('all readers must finish before a write or deletion can start', () {
    final files = SongFileAccess();
    addTearDown(files.dispose);
    expect(files.tryRead('song'), isTrue);
    expect(files.tryRead('song'), isTrue);
    expect(files.tryWrite('song'), isFalse);
    expect(files.tryDelete('song'), isFalse);
    files.endRead('song');
    expect(files.tryWrite('song'), isFalse);
    files.endRead('song');
    expect(files.tryWrite('song'), isTrue);
    expect(files.tryRead('song'), isFalse);
    expect(files.tryDelete('song'), isFalse);
    files.endWrite('song');
    expect(files.tryDelete('song'), isTrue);
    expect(files.tryRead('song'), isFalse);
    files.endDelete('song');
    expect(files.tryRead('song'), isTrue);
    files.endRead('song');
  });

  test('sync drains writes and deletions while allowing reads', () async {
    final files = SongFileAccess();
    addTearDown(files.dispose);
    files.tryRead('reading');
    files.tryWrite('writing');
    files.tryDelete('deleting');
    var started = false;
    final sync = files.beginSync().then((acquired) => started = acquired);
    expect(files.tryRead('new'), isTrue);
    expect(files.tryWrite('new'), isFalse);
    expect(files.tryDelete('new'), isFalse);
    files.endWrite('writing');
    await Future<void>.delayed(Duration.zero);
    expect(started, isFalse);
    files.endDelete('deleting');
    await sync;
    expect(started, isTrue);
    expect(files.trySyncWrite('reading'), isFalse);
    files.endRead('reading');
    expect(files.trySyncWrite('reading'), isTrue);
    files.endWrite('reading');
    files.endRead('new');
    files.endSync();
    expect(files.tryWrite('new'), isTrue);
    files.endWrite('new');
  });

  test('reads only wait for the song being written by sync', () async {
    final files = SongFileAccess();
    addTearDown(files.dispose);
    files.tryWrite('song');
    final reading = files.readWhenAvailable('song');
    files.endWrite('song');
    expect(await reading, isTrue);
    files.endRead('song');
    expect(await files.beginSync(), isTrue);
    expect(files.trySyncWrite('song'), isTrue);
    var finished = false;
    final afterWrite = files.readWhenAvailable('song').then((acquired) {
      finished = true;
      return acquired;
    });
    await Future<void>.delayed(Duration.zero);
    expect(finished, isFalse);
    expect(await files.readWhenAvailable('other'), isTrue);
    files.endWrite('song');
    expect(await afterWrite, isTrue);
    files.endRead('song');
    files.endRead('other');
    files.endSync();
  });

  test('dispose releases waiters and rejects new acquisitions', () async {
    final files = SongFileAccess();
    files.tryWrite('song');
    final reading = files.readWhenAvailable('song');
    final syncing = files.beginSync();
    files.dispose();
    expect(await reading, isFalse);
    expect(await syncing, isFalse);
    expect(files.tryRead('song'), isFalse);
    expect(files.tryWrite('other'), isFalse);
    expect(files.tryDelete('other'), isFalse);
    // Finally blocks may run after disposal.
    files.endWrite('song');
    files.endSync();
  });
}
