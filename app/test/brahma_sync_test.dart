import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paattu/src/brahma/sync.dart';
import 'package:paattu/src/history.dart';
import 'package:paattu/src/listenbrainz.dart';
import 'package:paattu/src/util.dart';

void main() {
  final song = <String, dynamic>{'id': 'abc', 'title': 'Malligai Mottu', 'channel': 'Think Music', 'duration': 240};

  test('a play and a radio removal have different row ids, keyed like ListenBrainz', () {
    expect(playRowId('abc', 100), 'abc@100');
    expect(playRowId('abc', 100, removed: true), 'removed:abc@100');
  });

  test('a synced row becomes a history entry marked as from Brahma', () {
    final (play, parsed, removed) = entryOfRow(
      songId: 'abc',
      at: 100,
      heard: 230,
      length: 240,
      removed: false,
      song: jsonEncode(song),
    );
    expect(play, {'id': 'abc', 'at': 100, 'heard': 230, 'length': 240, 'from': brahmaFrom});
    expect(parsed['title'], 'Malligai Mottu');
    expect(removed, isFalse);

    final (gone, _, wasRemoved) = entryOfRow(songId: 'abc', at: 5, heard: 0, length: null, removed: true, song: '{');
    expect(gone, {'id': 'abc', 'at': 5, 'from': brahmaFrom});
    expect(wasRemoved, isTrue);
  });

  test('plays from other devices join history in time order, each once', () {
    final data = <String, dynamic>{
      'plays': <dynamic>[
        {'id': 'x', 'at': 10, 'heard': 100},
        {'id': 'y', 'at': 30, 'heard': 100},
      ],
      'tracks': <String, dynamic>{},
    };
    final added = mergePlays(data, [
      ({'id': 'abc', 'at': 20, 'heard': 230, 'from': brahmaFrom}, song),
      ({'id': 'y', 'at': 30, 'heard': 100, 'from': brahmaFrom}, song),
    ]);
    expect(added.length, 1);
    expect([for (final p in asList(data['plays'])) (p as Map)['at']], [10, 20, 30]);
    expect(asJson(data['tracks'])['abc'], isA<Map>());
    // The same plays again change nothing.
    expect(mergePlays(data, [({'id': 'abc', 'at': 20, 'heard': 230, 'from': brahmaFrom}, song)]), isEmpty);
    // Brahma's plays are never scrobbled to ListenBrainz from here.
    expect(pendingListens(data).where((p) => p.$1['id'] == 'abc'), isEmpty);
  });

  test('songs another device took out of the radio join "removed" with their song', () {
    final data = <String, dynamic>{};
    mergeRemoved(data, [({'id': 'abc', 'at': 50, 'from': brahmaFrom}, song)]);
    final removed = asList(data['removed']).single as Map;
    expect(removed['id'], 'abc');
    expect((removed['song'] as Map)['title'], 'Malligai Mottu');
  });

  test('history tells Brahma sync of each play and removal made here', () async {
    final dir = await Directory.systemTemp.createTemp('paattu_brahma');
    addTearDown(() => dir.delete(recursive: true));
    final history = History(File('${dir.path}/history.json'));
    final seen = <(String, bool)>[];
    history.onRecorded = (entry, song, {required removed}) => seen.add((asString(entry['id']), removed));
    history.played(song, 200, length: 240);
    history.removedFromRadio({...song, 'id': 'def'});
    expect(seen, [('abc', false), ('def', true)]);
  });
}
