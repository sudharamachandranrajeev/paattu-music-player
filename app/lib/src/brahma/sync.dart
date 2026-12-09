// Brahma sync: the songs you play, on every device signed in to your Brahma
// account. Each play (and each song taken out of the radio) is written to
// Paattu's encrypted Brahma database, which Brahma's sync sends, encrypted
// end to end, through your own sync server; the other devices' plays come
// back the same way and join history.json, so the made-for-you playlists,
// the radio's sense of your taste and the Played in ... playlists follow
// every device.
//
// The account, its sign-in, pairing and the server are Brahma's own
// (package:brahma_core), the same as in the other Brahma apps. A row's id is
// the song and the second it was played ("<song id>@<at>"; "removed:" before
// it for the radio's), the same key ListenBrainz's plays are matched by, so a
// play that comes both ways is kept once.

import 'dart:async';
import 'dart:convert';

import 'package:brahma_core/brahma_core.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_state.dart' show fire;
import '../history.dart';
import '../library.dart';
import '../log.dart';
import '../settings.dart';
import '../util.dart';
import 'database.dart';

/// Paattu among the Brahma apps: its keychain entries, database file and
/// link scheme are "paattu".
const paattuIdentity = AppIdentity(id: 'paattu', name: 'Paattu', androidPackage: 'dev.paattu.paattu');

/// Where plays from other devices are marked as coming from, in history.json
/// ("from"), so they're never sent on again (here or to ListenBrainz).
const brahmaFrom = 'brahma';

/// Plays older than this are let go from the Brahma database (history.json
/// keeps its own); they went to the server long ago.
const _keepDays = 400;

class _OpenSession extends Notifier<CoreSession?> {
  @override
  CoreSession? build() => null;
  void open(CoreSession? session) => state = session;
}

final _openSession = NotifierProvider<_OpenSession, CoreSession?>(_OpenSession.new);

/// The row id of a play or a radio removal.
String playRowId(String songId, int at, {bool removed = false}) => '${removed ? 'removed:' : ''}$songId@$at';

/// The history entry and song a synced row stands for.
(Json, Json, bool) entryOfRow({
  required String songId,
  required int at,
  required int heard,
  required int? length,
  required bool removed,
  required String song,
}) {
  Json parsed;
  try {
    parsed = asJson(jsonDecode(song));
  } catch (_) {
    parsed = {};
  }
  if (asString(parsed['id']).isEmpty) parsed['id'] = songId;
  return (
    <String, dynamic>{
      'id': songId,
      'at': at,
      if (!removed) 'heard': heard,
      if (!removed && (length ?? 0) > 0) 'length': length,
      'from': brahmaFrom,
    },
    parsed,
    removed,
  );
}

class BrahmaSync extends ChangeNotifier {
  BrahmaSync(this.history, this.library, this.settings, {SecretStore? secrets})
      : _secrets = secrets ?? const DeviceSecretStore() {
    history.onRecorded = _recorded;
  }

  final History history;
  final Library library;
  final Settings settings;
  final SecretStore _secrets;

  /// What Brahma's settings card and sign-in dialogs read (wrapped round the
  /// app in main.dart). Its session is set once the database is open.
  late final ProviderContainer container = ProviderContainer(
    overrides: [
      coreSessionProvider.overrideWith(
        (ref) => ref.watch(_openSession) ?? (throw StateError('Brahma sync is off')),
      ),
      appIdentityProvider.overrideWithValue(paattuIdentity),
    ],
  );

  CoreSession? _session;
  Future<void>? _opening;
  final _subscriptions = <ProviderSubscription<Object?>>[];
  Future<void> _merging = Future.value();

  /// Why Brahma sync couldn't start, if it couldn't.
  String? problem;

  /// The database is open (sync is on for this device; the account may
  /// still be signed out).
  bool get ready => _session != null;
  bool get opening => _opening != null;

  PaattuDatabase? get _db => _session?.db as PaattuDatabase?;

  /// Opens the database when sync was turned on before.
  Future<void> start() async {
    if (settings.brahmaSync) await turnOn();
  }

  /// Turns Brahma sync on for this device: opens (or makes) its encrypted
  /// database with its key from the system keychain, and sends what was
  /// played here before once the account is signed in.
  Future<void> turnOn() => _opening ??= _open().whenComplete(() {
        _opening = null;
        notifyListeners();
      });

  Future<void> _open() async {
    if (_session != null) {
      settings.brahmaSync = true;
      return;
    }
    problem = null;
    notifyListeners();
    try {
      final keys = KeyVault(_secrets, paattuIdentity);
      final session = await CoreSession.open(
        paattuIdentity,
        keys,
        openDatabase: PaattuDatabase.open,
        build: (store, deviceName) => CoreSession(keys, store, deviceName: deviceName),
      );
      _session = session;
      container.read(_openSession.notifier).open(session);
      settings.brahmaSync = true;
      await _letGoOld();
      await _backfill();
      await merge();
      // Plays other devices sent come in with a sync; each sync that brings
      // something bumps the revision.
      _subscriptions
        ..add(container.listen<int>(revisionProvider, (_, _) => fire(merge().then((_) {}))))
        ..add(container.listen<SyncState>(syncProvider, (_, _) => notifyListeners(), fireImmediately: true));
    } catch (error, stack) {
      problem = describeError(error);
      problemLog.error('brahma sync', error, stack);
    }
  }

  /// Stops syncing on this device: signs out of the account here (other
  /// devices and the server keep everything). The database stays for when
  /// it's turned on again.
  Future<void> turnOff() async {
    settings.brahmaSync = false;
    if (_session != null) await container.read(syncProvider.notifier).signOut();
    notifyListeners();
  }

  void _recorded(Json entry, Json song, {required bool removed}) {
    final db = _db;
    if (db == null || !settings.brahmaSync) return;
    fire(() async {
      await _write(db, entry, song, removed: removed);
      container.read(syncProvider.notifier).soon();
    }());
  }

  /// Writes a play once: plays never change, so one already there is left.
  Future<bool> _write(PaattuDatabase db, Json entry, Json song, {required bool removed}) async {
    final songId = asString(entry['id']);
    final at = toInt(entry['at']);
    if (songId.isEmpty || at == null) return false;
    final id = playRowId(songId, at, removed: removed);
    final there = await (db.select(db.paattuPlays)..where((p) => p.id.equals(id))).getSingleOrNull();
    if (there != null) return false;
    final length = toInt(entry['length']);
    await _session!.store.save(
      db.paattuPlays,
      PaattuPlaysCompanion.insert(
        id: id,
        songId: songId,
        at: at,
        heard: Value(removed ? 0 : (toInt(entry['heard']) ?? 0)),
        length: Value(length != null && length > 0 ? length : null),
        removed: Value(removed),
        song: jsonEncode(song),
      ),
      id,
    );
    return true;
  }

  /// Once per database: what was played here before sync was on, so other
  /// devices get it too. Plays that came from elsewhere aren't sent again.
  Future<void> _backfill() async {
    final db = _db!;
    if (await db.localSetting('paattu.backfilled') == '1') return;
    final data = history.data;
    final tracks = asJson(data['tracks']);
    await db.transaction(() async {
      for (final (key, removed) in const [('plays', false), ('removed', true)]) {
        for (final entry in asList(data[key]).whereType<Map>().map(asJson)) {
          if (entry['from'] != null) continue;
          final song = removed && entry['song'] is Map ? asJson(entry['song']) : tracks[entry['id']];
          if (song is! Map) continue;
          await _write(db, entry, asJson(song), removed: removed);
        }
      }
      await db.setLocalSetting('paattu.backfilled', '1');
    });
  }

  /// Lets go of plays older than a year or so that have already gone out.
  Future<void> _letGoOld() async {
    final cutoff = epochSeconds(DateTime.now()) - _keepDays * 86400;
    await _db!.customStatement(
      'DELETE FROM paattu_plays WHERE "at" < ? AND id NOT IN '
      "(SELECT row_id FROM outbox WHERE entity = 'paattu_plays')",
      [cutoff],
    );
  }

  /// Brings the plays other devices sent, not yet in history.json, into it.
  /// Returns how many. One merge at a time.
  Future<int> merge() {
    final next = _merging.then((_) => _merge());
    _merging = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  Future<int> _merge() async {
    final db = _db;
    if (db == null) return 0;
    final mine = '-${_session!.store.deviceId}';
    var after = int.tryParse(await db.localSetting('paattu.merged') ?? '') ?? 0;
    var count = 0;
    while (true) {
      final rows = await db.customSelect(
        'SELECT rowid AS n, song_id, "at", heard, length, removed, song, hlc FROM paattu_plays '
        'WHERE rowid > ? AND deleted = 0 ORDER BY rowid LIMIT 500',
        variables: [Variable.withInt(after)],
      ).get();
      if (rows.isEmpty) break;
      final plays = <(Json, Json)>[], removals = <(Json, Json)>[];
      for (final row in rows) {
        if (row.read<String>('hlc').endsWith(mine)) continue;
        final (entry, song, removed) = entryOfRow(
          songId: row.read<String>('song_id'),
          at: row.read<int>('at'),
          heard: row.read<int>('heard'),
          length: row.readNullable<int>('length'),
          removed: row.read<bool>('removed'),
          song: row.read<String>('song'),
        );
        (removed ? removals : plays).add((entry, song));
      }
      final added = mergePlays(history.data, plays);
      mergeRemoved(history.data, removals);
      count += added.length + removals.length;
      // The songs other devices played to the end join the played playlists
      // like the ones played here.
      var joined = false;
      for (final (play, song) in added) {
        if (fullyPlayed(play) && library.notePlayed(song).isNotEmpty) joined = true;
      }
      if (joined) library.changed();
      after = rows.last.read<int>('n');
      await db.setLocalSetting('paattu.merged', '$after');
    }
    if (count > 0) {
      history.edited();
      problemLog.info('brahma sync: $count plays from other devices');
    }
    return count;
  }

  @override
  void dispose() {
    for (final s in _subscriptions) {
      s.close();
    }
    if (history.onRecorded == _recorded) history.onRecorded = null;
    container.dispose();
    super.dispose();
  }
}
