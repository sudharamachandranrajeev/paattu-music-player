import 'package:flutter_test/flutter_test.dart';
import 'package:paattu/src/discovery.dart';
import 'package:paattu/src/history.dart';
import 'package:paattu/src/track.dart';
import 'package:paattu/src/util.dart';

void main() {
  final now = DateTime(2027, 1, 1, 0, 3); // Friday, week starts in December.
  Json song(String id, {String? date, String? artist}) => {
    'id': id,
    'title': 'Song $id',
    'releaseDate': ?date,
    if (artist != null) 'credits': [artist],
  };
  Json play(String id, int heard) => {'id': id, 'at': epochSeconds(now), 'length': 300, 'heard': heard};

  test('only dated JioSaavn singles enter the catalogue', () {
    Json row(String date, {String site = 'www.jiosaavn.com'}) => {
      'type': 'song', 'title': 'Sunrise', 'perma_url': 'https://$site/song/sunrise/abcdef',
      'more_info': {'release_date': date, 'duration': '210'},
    };
    final songs = releaseTracks([
      row('2026-12-31'), row('2026-02-31'), row('2027'), row(''),
      row('2027-01-01', site: 'example.com'), {...row('2027-01-01'), 'type': 'album'},
    ]);
    expect(songs.single['releaseDate'], '2026-12-31');
    expect(songs.single['site'], 'jiosaavn');
  });

  test('today and this calendar week reject future, missing and invalid dates', () {
    final profile = DiscoveryProfile([], (_) => null, now);
    final feed = profile.rank(catalogue: [
      song('old', date: '2026-12-27'), song('monday', date: '2026-12-28'),
      song('today', date: '2027-01-01'), song('future', date: '2027-01-02'),
      song('invalid', date: '2026-12-32'), song('unknown'),
    ]);
    expect(feed.today.map(trackId), ['today']);
    expect(feed.week.map(trackId), ['today', 'monday']);
    expect(feed.explore.map(trackId), ['today', 'monday', 'old']);
    expect(feed.seedTitle, isNull);
  });

  test('recommendations prefer related releases and filter early skips and known tracks', () {
    final tracks = {
      'seed': song('seed', artist: 'Ana'), 'skip': song('skip', artist: 'Bea'),
    };
    final profile = DiscoveryProfile([play('seed', 299), play('skip', 50), play('skip', 75)],
        (id) => tracks[id], now, saved: [song('saved')]);
    final feed = profile.rank(
      radio: [tracks['seed']!, tracks['skip']!, song('near', artist: 'Ana')],
      catalogue: [
        song('other', date: '2027-01-01'), song('related', date: '2027-01-01', artist: 'Ana'),
        song('skip', date: '2027-01-01', artist: 'Bea'),
      ],
      local: [song('saved'), song('new'), song('new'), tracks['seed']!],
      failed: true,
    );
    expect(feed.seedTitle, 'Song seed');
    expect(feed.similar.map(trackId), ['near', 'related']);
    expect(feed.today.map(trackId), ['related', 'other']);
    expect(feed.explore.map(trackId), ['other', 'new']);
    expect(feed.failed, isTrue);
  });

  test('offline results still surface unheard local songs', () {
    final feed = DiscoveryProfile([], (_) => null, now).rank(local: [song('local')], failed: true);
    expect(feed.explore.map(trackId), ['local']);
    expect(feed.today, isEmpty);
    expect(feed.week, isEmpty);
  });
}
