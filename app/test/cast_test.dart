import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:paattu/src/cast/receiver.dart';
import 'package:paattu/src/cast/relay.dart';
import 'package:paattu/src/cast/session.dart';
import 'package:paattu/src/sources/http.dart';
import 'package:xml/xml.dart';

void main() {
  final local = InternetAddress.loopbackIPv4;
  final peer = InternetAddress.fromRawAddress(Uint8List.fromList([192, 168, 3, 8]));
  const service = 'urn:schemas-upnp-org:service:AVTransport:1';
  const description =
      '<root><device><deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>'
      '<friendlyName>Living &amp; Dining</friendlyName><serviceList><service><serviceType>$service</serviceType>'
      '<controlURL>/control</controlURL></service></serviceList></device></root>';

  test('discovery ignores other hosts, loopback, public addresses and external control URLs', () {
    String reply(String host) => 'HTTP/1.1 200 OK\r\nLOCATION: http://$host:7000/setup.xml\r\n\r\n';
    final url = Renderer.location(reply(peer.address), peer)!;
    expect(Renderer.location(reply('other.invalid'), peer), isNull);
    expect(Renderer.location(reply(local.address), local), isNull);
    expect(Renderer.location(reply('203.0.113.8'), InternetAddress('203.0.113.8')), isNull);
    expect(Renderer.location(reply('user@${peer.address}'), peer), isNull);
    final tv = Renderer.describe(description, url, local)!;
    expect(tv.name, 'Living & Dining');
    expect(tv.control, url.resolve('/control'));
    expect(Renderer.describe(description.replaceAll('/control<', '//other.invalid/c<'), url, local), isNull);
    expect(Renderer.describe('<!DOCTYPE root>$description', url, local), isNull);
    expect(Renderer.describe(description.replaceAll('MediaRenderer', 'MediaServer'), url, local), isNull);
  });

  test('bounded byte ranges include seeks, suffixes and invalid requests', () {
    expect(SongRelay.range(null, 10), (0, 9));
    expect(SongRelay.range('bytes=-4', 10), (6, 9));
    expect(SongRelay.range('bytes=2-', 10), (2, 9));
    expect(SongRelay.range('bytes=2-50', 10), (2, 9));
    for (final bad in ['bytes=-0', 'bytes=2-1', 'bytes=10-', 'items=0-1', 'bytes=0-2,4-6', 'bytes=-']) {
      expect(SongRelay.range(bad, 10), isNull);
    }
  });

  final sample = [...ascii.encode('ID3fixture000'), 1, 2, 3, 4, 5, 6];
  late Directory dir;
  late ResolvedStream source;
  late HttpClient client;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('paattu-cast-');
    final file = File('${dir.path}/private-track.mp3');
    await file.writeAsBytes(sample);
    source = ResolvedStream(file.uri, codec: 'mp3');
    client = HttpClient()..findProxy = (_) => 'DIRECT';
  });
  tearDown(() async {
    client.close(force: true);
    await dir.delete(recursive: true);
  });

  Future<(int, List<int>)> request(Uri uri, {String method = 'GET', String? range}) async {
    final req = await client.openUrl(method, uri);
    if (range != null) req.headers.set('Range', range);
    final response = await req.close();
    final bytes = await response.fold<List<int>>([], (b, c) => b..addAll(c));
    return (response.statusCode, bytes);
  }

  test('relay authorizes only the selected receiver and exact single-song URL', () async {
    final wrong = SongRelay(source, peer.address, folder: dir);
    addTearDown(wrong.close);
    expect((await request(await wrong.open(local))).$1, 404);
    final relay = SongRelay(source, local.address, folder: dir);
    addTearDown(relay.close);
    final link = await relay.open(local);
    expect(link.toString(), isNot(contains('private-track')));
    expect((await request(link.resolve('/other'))).$1, 404);
    expect((await request(link.replace(query: 'x'))).$1, 404);
    expect((await request(link, method: 'POST')).$1, 404);
    expect((await request(link, method: 'HEAD')).$2, isEmpty);
    expect((await request(link, range: 'bytes=100-')).$1, 416);
    final part = await request(link, range: 'bytes=2-4');
    expect(part.$1, 206);
    expect(part.$2, sample.sublist(2, 5));
    expect(await relay.requested, isTrue);
    await relay.close();
    await expectLater(request(link), throwsA(isA<SocketException>()));
  });

  test('simulated renderer receives the selected item and pause, resume and stop', () async {
    final server = await HttpServer.bind(local, 0);
    addTearDown(() => server.close(force: true));
    final cast = SongCast();
    addTearDown(cast.stop);
    final actions = <String>[];
    Uri? media;
    var state = 'PLAYING';
    final target = Renderer(
      'Test display',
      local,
      Uri.parse('http://${local.address}:${server.port}/control'),
      service,
    );
    server.listen((req) async {
      final action = req.headers.value('soapaction')!.split('#').last.replaceAll('"', '');
      if (!action.startsWith('Get')) actions.add(action);
      final body = XmlDocument.parse(await utf8.decoder.bind(req).join());
      if (action == 'SetAVTransportURI') media = Uri.parse(body.findAllElements('CurrentURI').single.innerText);
      if (action == 'Play') expect((await request(media!)).$2, sample);
      req.response.write(
        '<${action}Response><CurrentURI>$media</CurrentURI>'
        '<CurrentTransportState>$state</CurrentTransportState></${action}Response>',
      );
      await req.response.close();
    });
    var paused = false;
    // A stop (including sleep timer expiry) can arrive before the relay opens.
    final pending = cast.start(target, source, () async {
      paused = true;
    }, folder: dir);
    await cast.stop();
    await pending;
    expect(cast.active, isFalse);
    expect(paused, isFalse);
    expect(actions, isEmpty);
    await cast.start(target, source, () async {
      paused = true;
    }, folder: dir);
    expect(cast.problem, isNull);
    expect(cast.active, isTrue);
    expect(paused, isTrue);
    await cast.toggle();
    expect(cast.paused, isTrue);
    await cast.toggle();
    expect(cast.paused, isFalse);
    await cast.stop();
    expect(cast.active, isFalse);
    expect(actions, ['SetAVTransportURI', 'Play', 'Pause', 'Play', 'Stop']);
    await expectLater(request(media!), throwsA(isA<SocketException>()));
    await cast.start(target, source, () async {}, folder: dir);
    expect(cast.active, isTrue);
    media = Uri.parse('https://example.invalid/another-song');
    await cast.refresh();
    expect(cast.active, isFalse);
    expect(actions.last, 'Play');
    state = 'STOPPED';
    paused = false;
    await cast.start(target, source, () async {
      paused = true;
    }, folder: dir);
    expect(paused, isFalse);
    expect(cast.active, isFalse);
    expect(cast.problem, isNotNull);
  });

  test('reject non-media, manifests, out-of-folder files and expired URLs', () async {
    expect(SongRelay.allowedType('audio/x-mpegurl'), isFalse);
    expect(SongRelay.allowedType('text/html'), isFalse);
    expect(SongRelay.isMedia(ascii.encode('#EXTM3U\nhttps://example.invalid/secret')), isFalse);
    final other = await Directory('${dir.path}/other').create();
    await expectLater(SongRelay(source, local.address, folder: other).open(local), throwsFormatException);
    await File.fromUri(source.uri).writeAsString('<html>not audio</html>');
    await expectLater(SongRelay(source, local.address, folder: dir).open(local), throwsFormatException);
    final expired = ResolvedStream(Uri.parse('https://example.invalid/sound'), lifetime: Duration.zero);
    await expectLater(SongRelay(expired, local.address).open(local), throwsFormatException);
  });

  test('a rejected handoff leaves local playback alone', () async {
    final server = await HttpServer.bind(local, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      req.response.statusCode = 500;
      await req.response.close();
    });
    final cast = SongCast();
    var paused = false;
    await cast.start(
      Renderer('No', local, Uri.parse('http://${local.address}:${server.port}/'), service),
      source,
      () async {
        paused = true;
      },
      folder: dir,
    );
    expect(paused, isFalse);
    expect(cast.active, isFalse);
    expect(cast.problem, isNotNull);
  });
}
