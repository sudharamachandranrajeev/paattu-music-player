import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paattu/src/cast/receiver.dart';
import 'package:paattu/src/cast/session.dart';
import 'package:paattu/src/sources/http.dart';
import 'package:paattu/src/ui/cast_panel.dart';

void main() {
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
    await tap('Cast song');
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
