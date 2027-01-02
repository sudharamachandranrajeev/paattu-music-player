import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paattu/src/history.dart';
import 'package:paattu/src/library.dart';
import 'package:paattu/src/save.dart';
import 'package:paattu/src/settings.dart';
import 'package:paattu/src/update.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('1.6.0 files survive upgrade, edits, Android installer handoff and restart', () async {
    final dir = await Directory.systemTemp.createTemp('paattu-upgrade-');
    addTearDown(() => dir.delete(recursive: true));
    final library = File('${dir.path}/library.json');
    final settings = File('${dir.path}/settings.json');
    final history = File('${dir.path}/history.json');
    // Fixed old-format documents, independent of the current serializers.
    await library.writeAsString('''{
      "version":1,"mixesVersion":2,"users":{},"removed":{},"mixes":[],
      "playlists":{
        "paattu-drive":{"id":"paattu-drive","title":"Drive","local":true,"saved":true,"tracks":["b","a"]},
        "paattu-favourites":{"id":"paattu-favourites","title":"Favourites","local":true,"saved":true,"tracks":["a"]}
      },
      "tracks":{"a":{"id":"a","title":"Rain"},"b":{"id":"b","title":"Sun"}}
    }''');
    await settings.writeAsString('''{
      "theme":"porcelain","discoverHome":false,"nowPlayingStyle":"scene","lockPlayer":"silver",
      "autoCassette":false,"cassetteVideo":false,"coverColors":false,
      "balanceVolume":false,"learnFromSkips":false,"otherPreference":"keep"
    }''');
    await history.writeAsString('''{
      "version":1,"plays":[{"id":"a","at":1700000000,"heard":8,"length":200},
      {"id":"b","at":1700000300,"heard":200,"length":200}],
      "removed":[],"tracks":{"a":{"id":"a","title":"Rain"},"b":{"id":"b","title":"Sun"}},
      "made":{"daily":{"key":"2023-11-14","tracks":["b"]}}
    }''');
    final oldPlays = jsonDecode(await history.readAsString())['plays'] as List;
    final files = [library, settings, history];
    final before = [for (final file in files) await file.readAsString()];
    final songs = Library(library);
    final prefs = Settings(settings);
    final log = History(history);
    await Future.wait([songs.load(), prefs.load(), log.load()]);
    expect([for (final file in files) await file.readAsString()], before);
    expect(songs.playlistTracks('paattu-drive').map((t) => t['id']), ['b', 'a']);
    expect(log.plays, oldPlays);
    expect(prefs.controlPanel, ControlPanel.close);
    expect(prefs.playPulse, PlayPulse.original);
    expect(prefs.lockButtons, LockButtons.auto);
    expect(prefs.autoCassette, isFalse);
    for (final flush in [songs.flush, prefs.flush, log.flush]) {
      saveBeforeClosing(flush);
    }
    protectOnUpdate(library, songs.save);
    protectOnUpdate(settings, prefs.save);
    protectOnUpdate(history, log.save);
    final extra = <String, dynamic>{'id': 'c', 'title': 'Night'};
    songs.addTracks('paattu-drive', [extra]);
    songs.changed();
    prefs.videoBlur = 33;
    prefs.controlPanel = ControlPanel.studio;
    prefs.playPulse = PlayPulse.orbit;
    prefs.lockButtons = LockButtons.tape;
    prefs.modeDots = false;
    log.played(extra, 40, length: 160, at: DateTime.utc(2026));
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(updateChannel, null));
    var handedOff = false;
    messenger.setMockMethodCallHandler(updateChannel, (call) async {
      expect(call.method, 'installApk');
      expect(jsonDecode(settings.readAsStringSync())['videoBlur'], 33);
      expect(jsonDecode(history.readAsStringSync())['plays'], hasLength(3));
      expect(jsonDecode(library.readAsStringSync())['playlists']['paattu-drive']['tracks'], ['b', 'a', 'c']);
      handedOff = true;
      return true;
    });
    final updater = UpdateManager(currentVersion: '1.6.2', dir: dir, os: 'android');
    final apk = File('${dir.path}/mock.apk');
    // Block the atomic temporary file without relying on permissions or a full disk.
    final obstruction = await Directory('${settings.path}.$pid.tmp').create();
    final windows = UpdateManager(currentVersion: '1.6.2', dir: dir, os: 'windows');
    await expectLater(windows.install(File('${dir.path}/absent.exe')),
        throwsA(predicate((e) => '$e'.contains('Could not save'))));
    expect(await settings.readAsString(), before[1]);
    await expectLater(updater.install(apk), throwsA(predicate((e) => '$e'.contains('Could not save'))));
    expect(handedOff, isFalse);
    expect(await settings.readAsString(), before[1]);
    await obstruction.delete();
    await updater.install(apk);
    expect(handedOff, isTrue);
    final reopened = Library(library);
    final options = Settings(settings);
    final plays = History(history);
    await Future.wait([reopened.load(), options.load(), plays.load()]);
    expect(reopened.playlistTracks('paattu-drive').map((t) => t['title']), ['Sun', 'Rain', 'Night']);
    expect(reopened.isFavourite('a'), isTrue);
    expect(options.theme.id, 'porcelain');
    expect(options.controlPanel, ControlPanel.studio);
    expect(options.playPulse, PlayPulse.orbit);
    expect(options.lockButtons, LockButtons.tape);
    expect(options.modeDots, isFalse);
    expect(options.discoverHome, isFalse);
    expect(options.nowPlayingStyle, NowPlayingStyle.scene);
    expect(options.lockPlayer, 'silver');
    expect(options.autoCassette, isFalse);
    expect(options.cassetteVideo, isFalse);
    expect(options.coverColors, isFalse);
    expect(options.balanceVolume, isFalse);
    expect(options.learnFromSkips, isFalse);
    expect(jsonDecode(await settings.readAsString())['otherPreference'], 'keep');
    expect(plays.plays.take(2), oldPlays);
    expect(plays.plays.last['id'], 'c');
    expect(plays.data['made']['daily']['tracks'], ['b']);
  });
}
