// Brahma sync's encrypted database on this device: the plays it carries
// between devices (paattu_plays) and the tables Brahma's sync needs. The
// library, settings and history stay in their JSON files; this holds only
// what sync sends and receives (sync.dart moves plays between the two).

import 'package:brahma_core/brahma_core.dart';
import 'package:drift/drift.dart';

part 'database.g.dart';

/// A song played, or taken out of the radio's Up next, on one of your
/// devices. Plays never change once made, so a row is written once.
///
/// Table names are unique across the Brahma suite: every app on an account
/// reads the same change log and applies only its own tables.
@DataClassName('PaattuPlay')
class PaattuPlays extends Table with SyncedRow {
  /// The song's id (a YouTube video, a JioSaavn song...), as in history.json.
  TextColumn get songId => text()();

  /// When, in seconds since 1970.
  IntColumn get at => integer()();

  /// Seconds heard (0 for a song taken out of the radio).
  IntColumn get heard => integer().withDefault(const Constant(0))();

  /// The song's length in seconds, when known.
  IntColumn get length => integer().nullable()();

  /// Taken out of the radio's Up next before it played (history's "removed").
  BoolColumn get removed => boolean().withDefault(const Constant(false))();

  /// The song itself as JSON (track.dart's storedTrack), so another device
  /// can show and play it.
  TextColumn get song => text()();
}

@DataClassName('Pref')
class Prefs extends Table with SyncedRow, PrefColumns {}

@DataClassName('OutboxItem')
class Outbox extends Table with OutboxColumns {}

@DataClassName('SyncCursor')
class SyncCursors extends Table with SyncCursorColumns {}

@DataClassName('LocalSetting')
class LocalSettings extends Table with LocalSettingColumns {}

@DriftDatabase(tables: [PaattuPlays, Prefs, Outbox, SyncCursors, LocalSettings])
class PaattuDatabase extends _$PaattuDatabase with SyncedDatabase {
  PaattuDatabase(super.e);

  /// Opens Paattu's encrypted database (see [openEncryptedDatabase]).
  PaattuDatabase.open(String key) : this(openEncryptedDatabase('paattu', key));

  @override
  final syncedTables = const ['paattu_plays'];

  @override
  int get schemaVersion => 1;
}
