// What you play shapes what comes next, as on the desktop
// (tests/taste_cases.json, shared with paattu/history.py and radio.py).

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paattu/src/history.dart';
import 'package:paattu/src/radio.dart';
import 'package:paattu/src/util.dart';

void main() {
  final cases = asJson(jsonDecode(File('../tests/taste_cases.json').readAsStringSync()));
  final tracks = asJson(cases['tracks']);
  final plays = asList(cases['plays']).map(asJson).toList();
  final now = DateTime.fromMillisecondsSinceEpoch((toInt(cases['now'])!) * 1000);
  Json? track(String id) => tracks[id] is Map ? asJson(tracks[id]) : null;
  String keyOf(String id) => songIdentity(track(id) ?? {'id': id});
  List<String> ids(List<Json> songs) => [for (final s in songs) asString(s['id'])];
  Map<String, double> likesOf(Object? raw) => {
        for (final MapEntry(:key, :value) in asJson(raw).entries) key: (value as num).toDouble(),
      };

  test('early skips combine across uploads and a full replay forgives them', () {
    Json play(String id, int heard) => {'id': id, 'at': epochSeconds(now), 'heard': heard, 'length': 300};
    final recent = [play('audio', 45), play('video', 90), play('other', 255)];
    String identity(String id) => id == 'other' ? id : 'same';
    final avoid = skippedOften(recent, now, keyOf: identity);
    expect(avoid, {'same', 'audio', 'video'});
    expect(interleaveSongs([[{'id': 'video', 'title': 'Changed title'}]], avoid: avoid), isEmpty);
    final summary = mostSkipped(recent, now, identity).single;
    expect(summary.skips, 2);
    expect(summary.average, closeTo(0.225, 0.001));
    expect(listeningWeight(recent.first), lessThan(listeningWeight(recent[1])));
    expect(listeningWeight(recent.last), greaterThan(0));
    expect(listenedFraction(play('audio', 400)), 1);
    expect(listenedFraction({'heard': 31}), isNull);
    expect(skippedOften([...recent, play('video', 290)], now, keyOf: identity), isEmpty);
    expect(skippedOften(recent, now, byFraction: false), isEmpty);
  });

  test('related songs favour completed listens over repeated 45-second skips', () {
    Json song(String id, String artist) => {'id': id, 'title': id, 'credits': [artist]};
    final songs = {'a': song('a', 'First'), 'b': song('b', 'Second')};
    final recent = [
      for (var i = 0; i < 3; i++)
        for (final id in songs.keys)
          {'id': id, 'heard': id == 'a' ? 45 : 295, 'length': 300, 'at': epochSeconds(now)},
    ];
    final prefs = SongPreferences(recent, (id) => songs[id], now);
    final choices = [song('one', 'First'), song('two', 'Second')];
    expect(ids(prefs.related({}, choices)), ['two', 'one']);
    expect(prefs.affinity.rank(songs['a']!).$1, isNot(0));
    expect(prefs.affinity.rank(songs['b']!).$1, 0);
    final cold = SongPreferences([], (_) => null, now);
    expect(ids(cold.related({}, choices)), ['one', 'two']);
    expect(ids(cold.related(songs['b']!, choices)), ['two', 'one']);
  });

  test('a song played to the end', () {
    for (final c in asList(cases['fullyPlayed']).map(asJson)) {
      expect(fullyPlayed(asJson(c['play'])), c['full'], reason: '$c');
    }
  });

  test('songs turned down', () {
    final down = turnedDown(plays, keyOf: keyOf);
    final played = {for (final p in plays) asString(p['id'])}.toList()..sort();
    expect(played.where(down.contains), asStrings(cases['turnedDown']));
    expect(down, contains(keyOf('b')));
  });

  test('taste', () {
    final likes = taste(plays, track, now: now);
    final expected = likesOf(cases['taste']);
    expect(likes.keys.toSet(), expected.keys.toSet());
    for (final MapEntry(:key, :value) in expected.entries) {
      expect(likes[key], closeTo(value, 1e-5), reason: key);
    }
  });

  test('taste order', () {
    final order = asJson(cases['order']);
    final songs = asList(order['songs']).map(asJson).toList();
    expect(ids(tasteOrder(songs, likesOf(cases['likes']))), asStrings(order['liked']));
    expect(ids(tasteOrder(songs, likesOf(order['skipping']))), asStrings(order['skipped']));
  });

  test('songs taken out of the radio', () {
    final c = asJson(cases['removals']);
    final h = History(File('unused'))..data = asJson(jsonDecode(jsonEncode(c['history'])));
    final signals = h.signals;
    expect([for (final s in signals) [asString(s['id']), s['removed'] == true]], c['signals']);
    expect(turnedDown(signals).toList()..sort(), asStrings(c['turnedDown']));
    final likes = taste(signals, h.track, now: now);
    final expected = likesOf(c['taste']);
    expect(likes.keys.toSet(), expected.keys.toSet());
    for (final MapEntry(:key, :value) in expected.entries) {
      expect(likes[key], closeTo(value, 1e-5), reason: key);
    }
    expect(shunned(signals, h.track, likes, now: now).toList()..sort(), asStrings(c['shunned']));
    expect(
      [for (final r in tasteRanking(signals, h.track, now: now)) [r.feature, r.score, r.removed, r.shunned]],
      [for (final r in asList(c['ranking']).map(asJson)) [r['feature'], r['score'], r['removed'], r['shunned']]],
    );
    final forgiven = asJson(c['forgiven']);
    expect(h.forgive(asString(forgiven['feature'])), forgiven['count']);
    expect([for (final r in asList(h.data['removed'])) asJson(r)['id']], forgiven['removed']);
    final after = taste(h.signals, h.track, now: now);
    expect(shunned(h.signals, h.track, after, now: now), asStrings(forgiven['shunned']).toSet());
  });

  test('affinity', () {
    final c = asJson(cases['affinity']);
    final songsOf = asJson(c['tracks']);
    for (final MapEntry(:key, :value) in asJson(c['themes']).entries) {
      expect(themes(asJson(songsOf[key])), value, reason: key);
    }
    final a = Affinity(
      asList(c['plays']).map(asJson).toList(),
      (id) => songsOf[id] is Map ? asJson(songsOf[id]) : null,
      now: now,
      favourites: asList(c['favourites']).map(asJson).toList(),
      playlists: asList(c['playlists']).map(asJson).toList(),
    );
    final songs = asList(c['songs']).map(asJson).toList();
    expect({for (final s in songs) asString(s['id']): [a.rank(s).$1, a.rank(s).$2]}, c['ranks']);
    expect(ids(a.order(songs)), asStrings(c['order']));
  });

  test('songs taken out of the radio outlive 0.23', () async {
    // 0.23.1 keeps tracks only for plays and made: the song in the entry
    // brings it back.
    final dir = await Directory.systemTemp.createTemp('paattu-history');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/history.json');
    final h = History(file)..removedFromRadio(track('a')!);
    h.data['tracks'] = <String, dynamic>{};
    await h.save();
    final back = History(file);
    await back.load();
    expect(back.track('a')?['title'], track('a')!['title']);
  });

  test('loved songs join the radio', () {
    final loved = asJson(cases['loved']);
    final top = [for (final id in asStrings(loved['top'])) track(id)!];
    final picked = lovedLike(asJson(loved['station']), top, asStrings(loved['avoid']).toSet());
    expect(ids(picked), asStrings(loved['picked']));
    List<Json> helping(Object? raw) => [for (final id in asStrings(raw)) <String, dynamic>{'id': id, 'title': id}];
    expect(ids(withFavourites(helping(loved['helping']), picked)), asStrings(loved['withLoved']));
    expect(ids(withFavourites(helping(loved['short']), picked)), asStrings(loved['shortWithLoved']));
  });
}
