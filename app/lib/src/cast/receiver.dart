import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:xml/xml.dart';

/// UPnP AVTransport. A multicast reply is untrusted, even on home Wi-Fi.
class Renderer {
  const Renderer(this.name, this.local, this.control, this.service);
  final String name;
  final InternetAddress local;
  final Uri control;
  final String service;

  static bool privateAddress(InternetAddress ip) {
    if (ip.type != InternetAddressType.IPv4) return false;
    final b = ip.rawAddress;
    return b[0] == 10 || b[0] == 192 && b[1] == 168 || b[0] == 172 && b[1] >= 16 && b[1] <= 31;
  }

  static bool _sameHost(Uri uri, String host) =>
      uri.scheme == 'http' &&
      uri.host == host &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment &&
      uri.port > 0 &&
      uri.port <= 65535;

  static Uri? location(String response, InternetAddress sender) {
    if (!privateAddress(sender) || response.length > 8192 || !response.startsWith('HTTP/1.1 200 ')) return null;
    final match = RegExp(r'^location:[ \t]*([^\s]+)', caseSensitive: false, multiLine: true).firstMatch(response);
    final url = Uri.tryParse(match?.group(1) ?? '');
    return url != null && _sameHost(url, sender.address) ? url : null;
  }

  static Renderer? describe(String xml, Uri description, InternetAddress local) {
    if (xml.length > 131072 || xml.contains('<!DOCTYPE') || xml.contains('<!ENTITY')) return null;
    final doc = XmlDocument.parse(xml);
    String read(XmlNode n, String key) =>
        n.childElements.where((e) => e.name.local == key).firstOrNull?.innerText.trim() ?? '';
    for (final device in doc.descendants.whereType<XmlElement>().where((e) => e.name.local == 'device')) {
      if (!read(device, 'deviceType').startsWith('urn:schemas-upnp-org:device:MediaRenderer:')) continue;
      for (final node in device.descendants.whereType<XmlElement>().where((e) => e.name.local == 'service')) {
        final service = read(node, 'serviceType');
        final path = read(node, 'controlURL');
        if (!RegExp(r'^urn:schemas-upnp-org:service:AVTransport:[1-9]\d?$').hasMatch(service) || path.isEmpty) continue;
        final base = description.resolve(read(doc.rootElement, 'URLBase'));
        final url = base.resolve(path);
        if (!_sameHost(url, description.host)) continue;
        final name = read(
          device,
          'friendlyName',
        ).replaceAll(RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]'), '').trim();
        return Renderer(name.isEmpty || name.length > 100 ? 'Media display' : name, local, url, service);
      }
    }
    return null;
  }

  static Future<String> _request(Uri url, {String? action, String? body}) async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    Future<String> send() async {
      final req = await client.openUrl(action == null ? 'GET' : 'POST', url);
      req.followRedirects = false;
      if (action != null) {
        req.headers.set('SOAPACTION', '"$action"');
        req.headers.contentType = ContentType('text', 'xml', charset: 'utf-8');
        final payload = utf8.encode(body!);
        req.contentLength = payload.length;
        req.add(payload);
      }
      final response = await req.close();
      if (response.statusCode != 200) throw const HttpException('Display rejected the request');
      final bytes = <int>[];
      await for (final data in response) {
        if (bytes.length + data.length > 131072) throw const FormatException();
        bytes.addAll(data);
      }
      return utf8.decode(bytes);
    }

    try {
      return await send().timeout(Duration(seconds: action == null ? 3 : 6));
    } finally {
      client.close(force: true);
    }
  }

  Future<String> command(String verb, [Uri? media]) => _command(verb, media: media);

  Future<void> seek(Duration at) async {
    await _command('Seek', at: at);
  }

  Future<String> _command(String verb, {Uri? media, Duration? at}) async {
    String pair(int i) => i.toString().padLeft(2, '0');
    final args = switch (verb) {
      'Seek' =>
        '<Unit>REL_TIME</Unit><Target>${pair(at!.inHours)}:${pair(at.inMinutes % 60)}:${pair(at.inSeconds % 60)}</Target>',
      'SetAVTransportURI' =>
        '<CurrentURI>${const HtmlEscape().convert(media.toString())}</CurrentURI><CurrentURIMetaData></CurrentURIMetaData>',
      'Play' => '<Speed>1</Speed>',
      'Pause' || 'Stop' || 'GetMediaInfo' || 'GetTransportInfo' || 'GetPositionInfo' => '',
      _ => throw ArgumentError('Unknown playback command'),
    };
    final body =
        '<?xml version="1.0" encoding="utf-8"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>'
        '<u:$verb xmlns:u="$service"><InstanceID>0</InstanceID>$args</u:$verb>'
        '</s:Body></s:Envelope>';
    final reply = await _request(control, action: '$service#$verb', body: body);
    if (!reply.contains('${verb}Response') || reply.contains('<!DOCTYPE') || reply.contains('<!ENTITY')) {
      throw const FormatException();
    }
    return reply;
  }

  Future<String> _field(String action, String name) async {
    final doc = XmlDocument.parse(await command(action));
    return doc.descendants.whereType<XmlElement>().firstWhere((e) => e.name.local == name).innerText.trim();
  }

  Future<bool> owns(Uri link) async => await _field('GetMediaInfo', 'CurrentURI') == link.toString();
  Future<String> state() => _field('GetTransportInfo', 'CurrentTransportState');

  Future<void> load(Uri link, String title, bool Function() current) async {
    await command('SetAVTransportURI', link);
    if (!current()) return;
    if (!await owns(link)) throw const FormatException();
    if (!current()) return;
    await command('Play');
  }

  Future<void> disconnect() async {}

  Future<({Duration position, Duration duration})?> progress() async {
    final doc = XmlDocument.parse(await command('GetPositionInfo'));
    Duration read(String key) {
      final parts = doc.descendants
          .whereType<XmlElement>()
          .firstWhere((e) => e.name.local == key)
          .innerText
          .split('.')
          .first
          .split(':')
          .map(int.parse)
          .toList();
      if (parts.length != 3 || parts.any((i) => i < 0)) throw const FormatException();
      return Duration(hours: parts[0], minutes: parts[1], seconds: parts[2]);
    }

    return (position: read('RelTime'), duration: read('TrackDuration'));
  }

  static Future<List<Renderer>> discover() async {
    final sockets = <RawDatagramSocket>[];
    final found = <String, Future<Renderer?>>{};
    final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
    final own = interfaces.expand((i) => i.addresses).map((a) => a.address).toSet();
    final request = ascii.encode(
      'M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\n'
      'MAN: "ssdp:discover"\r\nMX: 2\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n',
    );
    Future<Renderer?> fetch(Uri uri, InternetAddress local) async {
      try {
        return describe(await _request(uri), uri, local);
      } catch (_) {
        return null;
      }
    }

    var sent = false;
    try {
      for (final network in interfaces) {
        for (final local in network.addresses.where(privateAddress)) {
          try {
            final socket = await RawDatagramSocket.bind(local, 0);
            sockets.add(socket);
            // IP_MULTICAST_IF takes the bound IPv4 address on Windows and Linux/Android.
            socket.setRawOption(
              RawSocketOption(RawSocketOption.levelIPv4, Platform.isWindows ? 9 : 32, local.rawAddress),
            );
            socket.multicastHops = 1;
            socket.writeEventsEnabled = false;
            socket.listen((event) {
              if (event != RawSocketEvent.read) return;
              final packet = socket.receive();
              if (packet == null || own.contains(packet.address.address) || found.length >= 24) return;
              try {
                final uri = location(latin1.decode(packet.data), packet.address);
                if (uri != null) found.putIfAbsent(uri.toString(), () => fetch(uri, local));
              } catch (_) {
                // Ignore malformed discovery replies.
              }
            }, onError: (Object _) {});
            if (socket.send(request, InternetAddress('239.255.255.250'), 1900) > 0) sent = true;
          } on SocketException {
            continue;
          }
        }
      }
      if (!sent) throw const SocketException('No private IPv4 network');
      await Future<void>.delayed(const Duration(milliseconds: 2600));
    } finally {
      for (final socket in sockets) {
        socket.close();
      }
    }
    final devices = (await Future.wait(found.values)).whereType<Renderer>();
    return {for (final d in devices) d.control: d}.values.toList();
  }
}
