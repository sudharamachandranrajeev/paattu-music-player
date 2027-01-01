import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paattu/src/settings.dart';

void main() {
  late Directory dir;
  late File file;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('paattu-cassette-');
    file = File('${dir.path}/settings.json');
  });
  tearDown(() => dir.delete(recursive: true));

  test('manual cassette choices never opt an existing listener into automatic display', () async {
    await file.writeAsString('{"lockPlayer":"silver"}');
    final prefs = Settings(file);
    await prefs.load();
    expect(prefs.autoCassette, isFalse);
    expect(prefs.lockPlayer, 'silver');
    prefs.autoCassette = true;
    prefs.nowPlayingStyle = NowPlayingStyle.scene;
    await prefs.flush();
    final reopened = Settings(file);
    await reopened.load();
    expect(reopened.autoCassette, isTrue);
    expect(reopened.nowPlayingStyle.label, 'Cinematic');
    expect(reopened.coverColors, isTrue);
    reopened.lockPlayer = 'system';
    reopened.lockPlayer = 'graphite';
    expect(reopened.autoCassette, isFalse);
    await reopened.flush();
  });

  test('invalid cassette preferences never reactivate an old opt-in', () async {
    await file.writeAsString('{"lockPlayer":"other","autoCassette":true,"horizonScene":"../unknown"}');
    final prefs = Settings(file);
    await prefs.load();
    expect(prefs.lockPlayer, 'system');
    expect(prefs.autoCassette, isFalse);
    prefs.lockPlayer = 'silver';
    expect(prefs.autoCassette, isFalse);
    await prefs.flush();
    expect(prefs.nowPlayingStyle, NowPlayingStyle.cover);
    expect(prefs.coverColors, isFalse);
  });

  test('Cinematic ignores old scenery and respects colour and video preferences', () async {
    await file.writeAsString('{"nowPlayingStyle":"scene","horizonScene":"rain","coverColors":false}');
    final prefs = Settings(file);
    await prefs.load();
    expect(prefs.nowPlayingStyle.label, 'Cinematic');
    expect(prefs.coverColors, isFalse);
    expect(prefs.allowCassetteVideo, isFalse);
    prefs.lockPlayer = 'graphite';
    expect(prefs.allowCassetteVideo, isTrue);
    prefs.videoBackground = false;
    expect(prefs.allowCassetteVideo, isFalse);
    prefs.videoBackground = true;
    prefs.videoBlur = 0;
    expect(prefs.allowCassetteVideo, isFalse);
    prefs.videoBlur = 24;
    prefs.saveData = true;
    expect(prefs.allowCassetteVideo, isFalse);
    prefs.saveData = false;
    prefs.cassetteVideo = false;
    expect(prefs.allowCassetteVideo, isFalse);
    await prefs.flush();
  });
}
