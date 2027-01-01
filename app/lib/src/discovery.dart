// Discover uses the same listening preferences as radio. A provider's
// song-level release date is the only evidence for a dated shelf.
import 'app_state.dart';
import 'charts.dart' show pickedChartLanguages;
import 'history.dart';
import 'library.dart';
import 'made.dart';
import 'radio.dart';
import 'sources/http.dart';
import 'sources/jiosaavn.dart';
import 'sources/youtube_music.dart';
import 'track.dart';
import 'util.dart';

class Discovery {
  const Discovery({
    this.similar = const [],
    this.explore = const [],
    this.today = const [],
    this.week = const [],
    this.seedTitle,
    this.failed = false,
  });

  final List<Json> similar, explore, today, week;
  final String? seedTitle;
  final bool failed;
}

// Compare calendar dates, not elapsed hours. UTC here represents the device's
// civil year, month and day, so a daylight saving transition costs no day.
DateTime _day(DateTime t) => DateTime.utc(t.year, t.month, t.day);

DateTime? _date(String value) {
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) return null;
  final date = DateTime.tryParse('${value}T00:00:00Z');
  if (date == null || !date.toIso8601String().startsWith(value)) return null;
  return date;
}

String _release(Json item) => asString(asJson(item['more_info'])['release_date'] ?? item['release_date']);

/// JioSaavn singles already have a playable link. Album rows must first be
/// expanded, since a compilation can include tracks released years earlier.
List<Json> releaseTracks(List<dynamic> rows) {
  final out = <Json>[];
  for (final item in rows.map(asJson)) {
    final date = _release(item);
    if (_date(date) == null) continue;
    final url = Uri.tryParse(asString(item['perma_url']));
    if (url == null || url.scheme != 'https' ||
        !const {'www.jiosaavn.com', 'jiosaavn.com'}.contains(url.host) ||
        !url.path.startsWith('/song/')) {
      continue;
    }
    final song = jiosaavnTrack(item);
    if (song != null && asString(song['title']).isNotEmpty) out.add({...song, 'releaseDate': date});
  }
  return out;
}

Future<Json> _catalogue(String call, Map<String, String> args) async {
  final uri = Uri.https('www.jiosaavn.com', '/api.php', {
    '__call': call, '_format': 'json', '_marker': '0', 'api_version': '4', 'ctx': 'web6dot0', ...args,
  });
  return asJson(await getJson(uri).timeout(const Duration(seconds: 5)));
}

Future<List<Json>> _releases(String language, DateTime now, bool saveData, void Function() failed) async {
  final page = await _catalogue('content.getAlbums', {'languages': language.toLowerCase(), 'p': '1', 'n': '30'});
  if (page['data'] is! List) throw const FormatException('Missing release catalogue');
  final rows = asList(page['data']);
  final singles = releaseTracks(rows);
  final day = _day(now);
  final monday = day.subtract(Duration(days: day.weekday - 1));
  final albums = rows.map(asJson).where((row) {
    final date = _date(_release(row));
    return row['type'] == 'album' && date != null && !date.isBefore(monday) && !date.isAfter(day);
  }).toList()..sort((a, b) => _release(b).compareTo(_release(a)));
  final songs = await Future.wait(albums.take(saveData ? 1 : 3).map((album) async {
    final token = Uri.tryParse(asString(album['perma_url']))?.pathSegments.lastOrNull;
    if (token == null || token.isEmpty) return <Json>[];
    try {
      final data = await _catalogue('webapi.get', {'type': 'album', 'token': token, 'p': '1', 'n': '50'});
      return releaseTracks(asList(data['list'] ?? data['songs']));
    } catch (_) {
      failed();
      return <Json>[];
    }
  }));
  return [...singles, ...songs.expand((list) => list)];
}

/// A snapshot of local listening preferences, also usable when offline.
class DiscoveryProfile {
  DiscoveryProfile(this.signals, this.track, this.now, {
    this.favourites = const [],
    this.saved = const [],
    this.byFraction = true,
    String Function(Json)? languageOf,
  }) : prefs = SongPreferences(signals, track, now,
          favourites: favourites, playlists: saved, languageOf: languageOf, byFraction: byFraction) {
    String keyOf(String id) => songIdentity(track(id) ?? {'id': id});
    blocked = {
      ...turnedDown(signals, keyOf: keyOf),
      ...skippedOften(signals, now, keyOf: keyOf, byFraction: byFraction),
    };
    final top = topSongs(signals, track, now: now, byFraction: byFraction);
    seed = [for (final item in top) item.song, ...favourites, ...saved].where(_eligible).firstOrNull;
  }

  final List<Json> signals, favourites, saved;
  final Json? Function(String) track;
  final DateTime now;
  final bool byFraction;
  final SongPreferences prefs;
  late final Set<String> blocked;
  late final Json? seed;

  bool _eligible(Json song) => radioWorthy(song) && !blocked.contains(trackId(song)) &&
      !blocked.contains(songIdentity(song)) && !features(song).any(prefs.excluded.contains);

  Discovery rank({List<Json> radio = const [], List<Json> catalogue = const [],
      List<Json> local = const [], bool failed = false}) {
    final day = _day(now);
    final monday = day.subtract(Duration(days: day.weekday - 1));
    final known = <String>{
      ...blocked,
      for (final play in signals)
        if (play['removed'] != true) ...{
          asString(play['id']), songIdentity(track(asString(play['id'])) ?? play),
        },
      for (final song in [...saved, ...favourites]) ...{trackId(song), songIdentity(song)},
    };
    final station = seed;
    final available = catalogue.where((song) {
      final date = _date(asString(song['releaseDate']));
      return date != null && !date.isAfter(day);
    }).toList()..sort((a, b) => asString(b['releaseDate']).compareTo(asString(a['releaseDate'])));
    final ranked = prefs.related(station ?? const {}, available);
    List<Json> dated(DateTime since) => interleaveSongs([
      [for (final song in ranked) if (!_date(asString(song['releaseDate']))!.isBefore(since)) song],
    ], avoid: {...blocked}, limit: 20);
    final related = <Json>[];
    if (station != null) {
      final matching = features(station).toSet();
      final candidates = [
        ...radio,
        for (final song in [...local, ...available]) if (features(song).any(matching.contains)) song,
      ];
      related.addAll(interleaveSongs([prefs.related(station, candidates)], avoid: {
        ...blocked, trackId(station), songIdentity(station),
      }, limit: 12));
    }
    for (final song in related) {
      known.addAll([trackId(song), songIdentity(song)]);
    }
    final explore = interleaveSongs([
      ranked, prefs.related(const {}, radio), prefs.related(const {}, local),
    ], avoid: known, limit: 20);
    return Discovery(
      similar: related,
      seedTitle: station == null ? null : trackTitle(station),
      explore: explore,
      today: dated(day),
      week: dated(monday),
      failed: failed,
    );
  }
}

Future<Discovery> discover(AppState app) async {
  final library = app.library;
  final now = DateTime.now();
  final profile = DiscoveryProfile(app.history.signals, (id) => app.history.track(id) ?? library.track(id), now,
      favourites: library.playlistTracks(favouritesId),
      saved: [for (final list in library.ownPlaylists())
        if (list['id'] != favouritesId) ...library.playlistTracks(asString(list['id']))],
      byFraction: app.settings.learnFromSkips, languageOf: library.playedLanguage);
  final seed = profile.seed;
  final languages = pickedChartLanguages(app.settings.chartLanguages);
  final preferred = seed == null ? '' : library.playedLanguage(seed);
  final selected = [if (languages.contains(preferred)) preferred, ...languages.where((l) => l != preferred)];
  var failed = false;
  void markFailed() => failed = true;
  Future<List<Json>> results(Future<List<Json>> Function() load) async {
    try {
      return await load().timeout(const Duration(seconds: 11));
    } catch (_) {
      failed = true;
      return [];
    }
  }
  final saveData = app.settings.saveData;
  final pages = await Future.wait([
    results(() async {
      if (seed == null) return searchMusic('${selected.first} new songs');
      final video = await youtubeIdFor(seed);
      return video == null ? <Json>[] : (await musicRadio(video)).songs;
    }),
    for (final language in selected.take(saveData ? 1 : 2))
      results(() => _releases(language, now, saveData, markFailed)),
  ]);
  return profile.rank(
    radio: pages.first,
    catalogue: pages.skip(1).expand((page) => page).toList(),
    local: library.tracks.values.take(300).map(asJson).toList(),
    failed: failed,
  );
}
