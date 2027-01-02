import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paattu/src/cast/chromecast.dart';
import 'package:paattu/src/cast/receiver.dart';
import 'package:paattu/src/cast/session.dart';
import 'package:paattu/src/sources/http.dart';

Future<void> _readTrack(Uri link) async {
  final socket = await Socket.connect(InternetAddress.loopbackIPv4, link.port);
  try {
    socket.write('GET ${link.path} HTTP/1.1\r\nHost: ${link.authority}\r\nConnection: close\r\n\r\n');
    await socket.flush();
    final reply = await latin1.decoder.bind(socket).join();
    expect(reply, contains('200 OK'));
    expect(reply, contains('ID3test'));
  } finally {
    socket.destroy();
  }
}

class _Dlna extends Renderer {
  _Dlna() : super('Display', InternetAddress.loopbackIPv4, Uri.parse('http://127.0.0.1/'), 'test');
  final tracks = <Uri>[];
  String mode = 'PLAYING';

  @override
  Future<String> command(String verb, [Uri? media]) async {
    if (verb == 'SetAVTransportURI') tracks.add(media!);
    if (verb == 'Play') {
      mode = 'PLAYING';
      await _readTrack(tracks.last);
    }
    return '';
  }

  @override
  Future<bool> owns(Uri link) async => tracks.last == link;
  @override
  Future<String> state() async => mode;
  @override
  Future<({Duration position, Duration duration})> progress() async =>
      (position: const Duration(seconds: 99), duration: const Duration(seconds: 100));
}

void main() {
  for (final google in [true, false]) {
    testWidgets('${google ? "Chromecast" : "DLNA"} advances when the Flutter UI is paused', (tester) async {
      final binding = tester.binding;
      final messenger = binding.defaultBinaryMessenger;
      final dlna = _Dlna();
      final cast = SongCast(pollInterval: const Duration(hours: 1));
      final receiver = google ? Chromecast('Speaker', dlna.local, dlna.control) : dlna;
      messenger.setMockMethodCallHandler(CastRoute.channel, (call) async {
        if (call.method == 'load') {
          dlna.tracks.add(Uri.parse(call.arguments['url'] as String));
          await dlna.command('Play');
        }
        if (call.method == 'status') {
          return {'state': dlna.mode, 'url': dlna.tracks.last.toString(), 'position': 99000, 'duration': 100000};
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(CastRoute.channel, null));
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('cast-background-');
        try {
          Future<ResolvedStream> track(int n) async {
            final file = await File('${dir.path}/$n.mp3').writeAsString('ID3test-fixture-track-$n');
            return ResolvedStream(file.uri, codec: 'mp3');
          }

          var advances = 0;
          cast.nextItem = (direction, natural) async {
            expect(binding.lifecycleState, AppLifecycleState.paused);
            expect(natural, isTrue);
            return (
              media: await track(++advances),
              folder: dir,
              title: 'Song $advances',
              length: const Duration(seconds: 100),
            );
          };
          await cast.start(receiver, await track(0), () async {}, folder: dir, queue: true);
          expect(cast.playing, isTrue);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
          // Drive the same poll the playback service runs, with no UI frames.
          for (var i = 1; i <= 2; i++) {
            await cast.refresh();
            dlna.mode = google ? 'FINISHED' : 'STOPPED';
            await cast.refresh();
            expect(advances, i);
            expect(cast.playing, isTrue);
            expect(dlna.tracks.toSet(), hasLength(i + 1));
          }
        } finally {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await cast.stop();
          await dir.delete(recursive: true);
        }
      });
      expect(tester.takeException(), isNull);
    });
  }
}
