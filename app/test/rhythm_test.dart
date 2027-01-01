// The rhythm behind Now Playing's rings and cover: beats found where the
// kick hits, loudness that follows the song, the same as the desktop
// Paattu's (tests/rhythm_cases.json), and the desktop's libmpv decode (where
// libmpv is installed).

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:paattu/src/player/rhythm.dart';
import 'package:paattu/src/util.dart';

const rate = 11025;

/// [seconds] of quiet hiss with a 55 Hz kick every half second (80 ms long).
Int16List kicks(double seconds, {double every = 0.5}) {
  final random = Random(1);
  return Int16List.fromList([
    for (var i = 0; i < seconds * rate; i++)
      (((i / rate) % every < 0.08 ? 0.8 * sin(2 * pi * 55 * i / rate) : 0) + 0.02 * (random.nextDouble() - 0.5)) *
          32767 ~/
          1,
  ]);
}

void main() {
  test('level matching only attenuates, including unknown and invalid levels', () {
    expect(trackGain(6, null), closeTo(0.501, 0.001));
    expect(trackGain(-4, null), 1);
    expect(trackGain(double.nan, null), closeTo(0.501, 0.001));
    expect(trackGain(null, -6), closeTo(0.501, 0.001));
    expect(trackGain(null, -20), 1);
    final loud = analyse(kicks(3), rate);
    final softer = analyse(Int16List.fromList(kicks(3).map((v) => v ~/ 2).toList()), rate);
    expect(loud.loudDb! - softer.loudDb!, closeTo(6.02, 0.02));
    expect(Rhythm.fromBytes(loud.toBytes())!.loudDb, closeTo(loud.loudDb!, 0.001));
  });

  test('beats where the kick hits, nothing between', () {
    final rhythm = analyse(kicks(10), rate);
    expect(rhythm.length, 500);
    for (var beat = 1; beat < 19; beat++) {
      final at = beat * 25; // frames (50 a second) every half second
      expect(rhythm.punchBetween(at - 1, at + 2), greaterThan(0.6), reason: 'beat $beat');
      expect(rhythm.punchBetween(at + 8, at + 20), lessThan(0.15), reason: 'after beat $beat');
    }
  });

  test('loud on the kick, quieter between', () {
    final rhythm = analyse(kicks(10), rate);
    expect(rhythm.levelOf(rhythm.frameAt(const Duration(milliseconds: 2020))), greaterThan(0.8));
    expect(rhythm.levelOf(rhythm.frameAt(const Duration(milliseconds: 2300))), lessThan(0.3));
  });

  test('the same as the desktop Paattu', () {
    final cases = asJson(jsonDecode(File('../tests/rhythm_cases.json').readAsStringSync()));
    final at = toInt(cases['rate'])!;
    final pcm = Int16List.fromList([
      for (var i = 0; i < toInt(cases['seconds'])! * at; i++)
        ((((i / at) % 0.5 < 0.08 ? 0.8 * sin(2 * pi * 55 * i / at) : 0.0) + 0.02 * sin(2 * pi * 3000 * i / at)) * 32767)
            .truncate(),
    ]);
    final rhythm = analyse(pcm, at);
    for (final (got, want) in [(rhythm.level, asList(cases['level'])), (rhythm.punch, asList(cases['punch']))]) {
      expect(got.length, want.length);
      for (var i = 0; i < got.length; i++) {
        expect((got[i] - (want[i] as int)).abs(), lessThanOrEqualTo(1), reason: 'frame $i');
      }
    }
  });

  test('silence has no beats', () {
    final rhythm = analyse(Int16List(rate * 3), rate);
    expect(rhythm.punch.every((p) => p == 0), isTrue);
  });

  test('frames clamp to the song', () {
    final rhythm = analyse(kicks(2), rate);
    expect(rhythm.frameAt(const Duration(minutes: 5)), rhythm.length - 1);
    expect(rhythm.frameAt(Duration.zero), 0);
  });

  test('kept and read back', () {
    final rhythm = analyse(kicks(3), rate);
    final back = Rhythm.fromBytes(rhythm.toBytes())!;
    expect(back.level, rhythm.level);
    expect(back.punch, rhythm.punch);
    expect(Rhythm.fromBytes(Uint8List.fromList([9, 0, 0, 0, 0])), isNull);
    expect(Rhythm.fromBytes(Uint8List.fromList([1, 0, 0, 0, 5, 1])), isNull);
  });

  // PAATTU_RHYTHM_SONG=some.m4a flutter test test/rhythm_test.dart
  final song = Platform.environment['PAATTU_RHYTHM_SONG'];
  test('libmpv decodes a song', () async {
    MediaKit.ensureInitialized();
    final dir = await Directory.systemTemp.createTemp('rhythm');
    addTearDown(() => dir.delete(recursive: true));
    final rhythm = await RhythmFinder(dir).of('test:song', () async => File(song!));
    expect(rhythm, isNotNull);
    expect(rhythm!.length, greaterThan(Rhythm.fps * 5));
    expect(File('${dir.path}/test_song.rhythm').existsSync(), isTrue);
  }, skip: song == null || !Platform.isLinux);
}
