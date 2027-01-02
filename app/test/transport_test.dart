import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paattu/src/settings.dart';
import 'package:paattu/src/ui/beat.dart';
import 'package:paattu/src/ui/now_playing.dart';

void main() {
  test('control preferences survive restart independently of saved theme and privacy choices', () async {
    final dir = await Directory.systemTemp.createTemp('paattu-transport-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/settings.json');
    final s = Settings(file);
    await s.load();
    expect(s.theme.id, themes.first.id);
    expect(s.controlPanel, ControlPanel.close);
    expect(s.playPulse, PlayPulse.original);
    expect(s.lockButtons, LockButtons.auto);
    s.themeId = 'porcelain-dark';
    s.lockPlayer = 'silver';
    s.autoCassette = false;
    s.modeDots = false;
    for (final v in LockButtons.values) {
      s.lockButtons = v;
      s.playPulse = PlayPulse.values[v.index % PlayPulse.values.length];
      s.controlPanel = ControlPanel.values[v.index % ControlPanel.values.length];
      await s.flush();
      final saved = Settings(file);
      await saved.load();
      expect(saved.theme.id, 'porcelain-dark');
      expect(saved.lockPlayer, 'silver');
      expect(saved.autoCassette, isFalse);
      expect(saved.lockButtons, v);
      expect(saved.modeDots, isFalse);
      expect(saved.playPulse, s.playPulse);
      expect(saved.controlPanel, s.controlPanel);
    }
    await file.writeAsString('{"controlPanel":0,"lockButtons":"unknown","playPulse":[],"lockPlayer":"system"}');
    await s.load();
    expect(s.lockButtons, LockButtons.auto);
    expect(s.controlPanel, ControlPanel.close);
    expect(s.playPulse, PlayPulse.original);
    expect(s.autoCassette, isFalse);
  });

  test('pulse restarts after a long session', () {
    final beat = Beat();
    beat.follow(1, 1, .1, const Duration(minutes: 1));
    beat.settle();
    beat.follow(1, 1, .1, const Duration(milliseconds: 300));
    expect(beat.ripples, hasLength(1));
    beat.dispose();
  });

  testWidgets('all custom panels and pulses keep five independent targets', (t) async {
    final taps = <String>[];
    for (final panel in ControlPanel.values.where((p) => p != ControlPanel.original)) {
      for (final pulse in PlayPulse.values) {
        final compact = pulse.index.isEven;
        final busy = pulse == PlayPulse.signal;
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: compact ? 246 : 288,
                  child: TransportBar(
                    panel: panel,
                    pulse: pulse,
                    dots: true,
                    playing: true,
                    loading: busy,
                    compact: compact,
                    shuffle: true,
                    repeat: AudioServiceRepeatMode.one,
                    previous: () => taps.add('back'),
                    toggle: () async => taps.add('play'),
                    next: () => taps.add('next'),
                    mix: () => taps.add('mix'),
                    loop: () => taps.add('loop'),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(t.takeException(), isNull);
        expect(find.byType(CircularProgressIndicator), busy ? findsOneWidget : findsNothing);
        for (final label in ['Shuffle on', 'Previous', 'Pause', 'Next', 'Repeat this song']) {
          final target = label == 'Pause' && pulse == PlayPulse.original
              ? find.byIcon(Icons.pause_rounded)
              : find.byTooltip(label);
          if (label == 'Pause') {
            await t.tapAt(t.getCenter(target) + const Offset(20, 0));
          } else {
            await t.tap(target);
          }
        }
        expect(taps, ['mix', 'back', 'play', 'next', 'loop']);
        taps.clear();
      }
    }
  });
}
