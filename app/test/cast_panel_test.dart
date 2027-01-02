import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:paattu/src/cast/chromecast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paattu/src/cast/receiver.dart';
import 'package:paattu/src/cast/session.dart';
import 'package:paattu/src/sources/http.dart';
import 'package:paattu/src/ui/cast_panel.dart';

void main() {
  testWidgets('Pause or Stop cancels a pending Chromecast selection before autoplay', (tester) async {
    final source = ResolvedStream(Uri.parse('https://example.invalid/sample'));
    final cast = SongCast();
    final connected = Completer<Map<String, String>>();
    final methods = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(CastRoute.channel, (call) async {
      methods.add(call.method);
      if (call.method == 'connect') return connected.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(CastRoute.channel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CastPanel(
            session: cast,
            source: () => source,
            title: () => 'One',
            pauseLocal: () async => fail('unexpected handoff'),
            google: () async => [const CastRoute('id', 'Living room')],
          ),
        ),
      ),
    );
    for (final label in ['Find Chromecast devices', 'Living room', 'Cast queue']) {
      await tester.tap(find.text(label));
      if (label == 'Cast queue') {
        await tester.pump();
      } else {
        await tester.pumpAndSettle();
      }
    }
    expect(methods, ['connect']);
    await cast.stop();
    connected.complete({'peer': '192.168.4.5', 'local': '192.168.4.6'});
    await tester.pumpAndSettle();
    expect(methods, ['connect', 'disconnect']);
    expect(cast.active, isFalse);
  });

  testWidgets('Chromecast picker asks before queue sharing and permits one song', (tester) async {
    final source = ResolvedStream(Uri.parse('https://example.invalid/one'));
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CastPanel(
            session: SongCast(),
            source: () => source,
            title: () => 'One',
            pauseLocal: () async {},
            google: () async {
              calls++;
              return [const CastRoute('id', 'Living room')];
            },
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    expect(calls, 0);
    expect(find.text('Find DLNA displays'), findsOneWidget);
    await tap('Find Chromecast devices');
    expect(calls, 1);
    await tap('Living room');
    expect(find.textContaining('while locked'), findsOneWidget);
    expect(find.text('Cast queue'), findsOneWidget);
    await tap('Cancel');
    await tap('Play next automatically');
    await tap('Living room');
    expect(find.text('Cast song'), findsOneWidget);
    await tap('Cancel');
  });

  testWidgets('Cast SDK channel handles status, control and failed connection cleanup', (tester) async {
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    final uri = Uri.parse('http://example.invalid/track.mp3');
    var invalid = false;
    messenger.setMockMethodCallHandler(CastRoute.channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'discover' => [
          {'name': 'Room', 'id': 'id'},
        ],
        'connect' => {'peer': invalid ? '203.0.113.1' : '192.168.4.5', 'local': '192.168.4.6'},
        'status' => {'state': 'FINISHED', 'url': uri.toString(), 'position': 60000, 'duration': 60000},
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(CastRoute.channel, null));
    final route = (await CastRoute.discover()).single;
    final tv = await route.connect();
    await tv.load(uri, 'title', () => true);
    expect(calls.last.arguments['mime'], 'audio/mpeg');
    expect(await tv.owns(uri), isTrue);
    expect(await tv.state(), 'FINISHED');
    expect((await tv.progress())!.position, const Duration(minutes: 1));
    await tv.command('Pause');
    await tv.seek(const Duration(seconds: 4));
    await tv.disconnect();
    invalid = true;
    await expectLater(route.connect(), throwsFormatException);
    expect(calls.last.method, 'disconnect');
    expect(calls.last.arguments['token'], calls[calls.length - 2].arguments['token']);
  });

  testWidgets('no search, media handoff or mirroring without a tap and confirmation', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final cast = SongCast();
    var searches = 0, mirrors = 0;
    final display = Renderer('Lounge', InternetAddress.loopbackIPv4, Uri.parse('http://example.invalid/'), 'test');
    final source = ResolvedStream(Uri.parse('https://example.invalid/song'));
    ResolvedStream? current = source;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.35)),
            child: CastPanel(
              session: cast,
              source: () => current,
              title: () => 'Sample',
              pauseLocal: () async => fail('Local pause'),
              discover: () async {
                searches++;
                return [display];
              },
              mirror: () async {
                mirrors++;
                return false;
              },
            ),
          ),
        ),
      ),
    );
    expect(searches, 0);
    expect(mirrors, 0);
    Future<void> tap(String name) async {
      await tester.ensureVisible(find.text(name));
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }

    await tap('Find displays');
    expect(searches, 1);
    await tap('Lounge');
    expect(find.textContaining('unencrypted'), findsOneWidget);
    await tap('Cancel');
    expect(cast.active, isFalse);
    await tap('Lounge');
    current = null;
    await tap('Cast queue');
    expect(find.textContaining('song changed'), findsOneWidget);
    expect(cast.active, isFalse);
    await tap('Mirror screen');
    expect(find.textContaining('notifications'), findsOneWidget);
    await tap('Cancel');
    expect(mirrors, 0);
    await tap('Mirror screen');
    await tap('Open display picker');
    expect(mirrors, 1);
    expect(find.textContaining('picker is unavailable'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no devices and network errors can be retried', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CastPanel(
            session: SongCast(),
            source: () => null,
            title: () => '',
            pauseLocal: () async {},
            discover: () async {
              if (calls++ == 0) throw const SocketException('offline');
              return [];
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('Find displays'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not search'), findsOneWidget);
    await tester.tap(find.text('Search again'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No DLNA displays'), findsOneWidget);
  });
}
