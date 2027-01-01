import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:paattu/src/cassette_picture.dart';
import 'package:paattu/src/sources/http.dart';
import 'package:paattu/src/sources/sources.dart' show findVideo;
import 'package:paattu/src/track.dart';

void main() {
  final a = <String, dynamic>{'site': 'youtube', 'id': 'one'};
  final b = <String, dynamic>{'site': 'other', 'id': 'one'};
  ResolvedStream source(String name) =>
      ResolvedStream(Uri.https('rr1.googlevideo.com', '/$name'), codec: 'h264');

  test('visible cassette resolves without Now Playing and cancels stale results', () async {
    final pending = <Completer<ResolvedStream?>>[];
    final offers = <Map<String, Object>?>[];
    final bridge = CassettePicture((value) async => offers.add(value), resolve: (_, _, _) {
      final request = Completer<ResolvedStream?>();
      pending.add(request);
      return request.future;
    });
    await bridge.sync(null, a, null, 30);
    await bridge.sync(trackKey(b), a, null, 30);
    expect(pending, isEmpty);
    final first = bridge.sync(trackKey(a), a, null, 30);
    await bridge.sync(trackKey(a), a, null, 30);
    expect(pending, hasLength(1));
    await bridge.sync(null, a, null, 30);
    final wake = bridge.sync(trackKey(a), a, null, 30);
    await bridge.sync(trackKey(a), a, null, 30);
    pending.last.complete(source('current'));
    await wake;
    pending.first.complete(source('previous'));
    await first;
    expect(offers.whereType<Map>().single['url'], endsWith('/current'));
    final next = bridge.sync(trackKey(b), b, null, 30);
    await bridge.sync(trackKey(b), b, null, 30);
    expect(pending, hasLength(3));
    await bridge.sync(trackKey(b), b, null, 0);
    pending.last.complete(source('disabled'));
    await next;
    expect(offers.last, isNull);
  });

  test('paused, expired and failed requests leave artwork visible', () async {
    final offers = <Map<String, Object>?>[];
    var calls = 0;
    final bridge = CassettePicture((value) async => offers.add(value), resolve: (_, _, _) async {
      if (++calls == 1) throw StateError('offline');
      return ResolvedStream(Uri.https('rr1.googlevideo.com', '/expired'),
          codec: 'h264', lifetime: Duration.zero);
    });
    await bridge.sync(trackKey(a), a, null, 0);
    expect(calls, 0);
    await bridge.sync(trackKey(a), a, null, 30);
    await bridge.sync(trackKey(a), a, null, 0);
    await bridge.sync(trackKey(a), a, null, 30);
    expect(calls, 2);
    expect(offers.whereType<Map>(), isEmpty);
  });

  test('hide during a direct lookup prevents a follow-up search', () async {
    final direct = Completer<ResolvedStream?>();
    var active = true;
    var calls = 0;
    final lookup = findVideo({'id': 'abcdefghijk', 'title': 'Night', 'duration': 200},
        (_, {int limit = 6}) async {
      calls++;
      return [];
    }, (_) => direct.future, active: () => active);
    active = false;
    direct.complete(null);
    expect(await lookup, isNull);
    expect(calls, 0);
  });
}
