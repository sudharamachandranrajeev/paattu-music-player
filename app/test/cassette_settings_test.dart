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

  test('both Porcelain choices survive a restart without changing lock choices', () async {
    for (final id in ['porcelain-dark', 'porcelain']) {
      final prefs = Settings(file);
      await prefs.load();
      prefs.lockPlayer = 'silver';
      prefs.autoCassette = false;
      prefs.themeId = id;
      await prefs.flush();
      final restored = Settings(file);
      await restored.load();
      expect(restored.theme.id, id);
      expect(restored.theme.dark, id.endsWith('-dark'));
      expect(restored.lockPlayer, 'silver');
      expect(restored.autoCassette, isFalse);
    }
  });

  test('each lock face restores without changing automatic display or video', () async {
    for (final enabled in [true, false]) {
      final prefs = Settings(file);
      await prefs.load();
      prefs.autoCassette = enabled;
      prefs.cassetteVideo = !enabled;
      for (final id in ['graphite', 'silver', 'pocket', 'schematic', 'vinyl']) {
        prefs.lockPlayer = id;
        await prefs.flush();
        final restored = Settings(file);
        await restored.load();
        expect(restored.lockPlayer, id);
        expect(restored.autoCassette, enabled);
        expect(restored.cassetteVideo, !enabled);
      }
    }
  });

  test('damaged settings cannot activate the cassette', () async {
    for (final text in ['null', '[]', '7', '{']) {
      await file.writeAsString(text);
      final prefs = Settings(file);
      await prefs.load();
      expect(prefs.lockPlayer, 'system');
      expect(prefs.autoCassette, isFalse);
      expect(prefs.allowCassetteVideo, isFalse);
    }
  });

  test('automatic Graphite and blur default on, explicit opt-outs survive restart', () async {
    final prefs = Settings(file);
    await prefs.load();
    expect(prefs.lockPlayer, 'graphite');
    expect(prefs.autoCassette, isTrue);
    expect(prefs.allowCassetteVideo, isTrue);
    prefs.lockPlayer = 'silver';
    await prefs.flush();
    final next = Settings(file);
    await next.load();
    expect(next.autoCassette, isTrue);
    next.autoCassette = false;
    next.cassetteVideo = false;
    await next.flush();
    await prefs.load();
    expect(prefs.autoCassette, isFalse);
    expect(prefs.allowCassetteVideo, isFalse);
    prefs.lockPlayer = 'system';
    await prefs.flush();
    await next.load();
    expect(next.lockPlayer, 'system');
    expect(next.autoCassette, isFalse);
  });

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
    expect(prefs.allowCassetteVideo, isTrue);
    prefs.lockPlayer = 'system';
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
