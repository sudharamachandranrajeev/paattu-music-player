import 'dart:io';

import 'package:flutter/services.dart';

import 'receiver.dart';

class CastRoute {
  const CastRoute(this.id, this.name);
  final String id;
  final String name;
  static const channel = MethodChannel('dev.paattu.paattu/chromecast');
  static int _serial = 0;

  static Future<List<CastRoute>> discover() async {
    final items = await channel.invokeListMethod<dynamic>('discover').timeout(const Duration(seconds: 12));
    return [for (final row in items ?? []) CastRoute(row['id'] as String, row['name'] as String)];
  }

  Future<Chromecast> connect() async {
    final token = ++_serial;
    try {
      final info = await channel
          .invokeMapMethod<String, String>('connect', {'id': id, 'token': token})
          .timeout(const Duration(seconds: 23));
      final peer = InternetAddress(info!['peer']!);
      final local = InternetAddress(info['local']!);
      if (!Renderer.privateAddress(peer) || !Renderer.privateAddress(local) || local.address == peer.address) {
        throw const FormatException();
      }
      return Chromecast(
        name,
        local,
        Uri(scheme: 'http', host: peer.address),
        token: token,
      );
    } catch (_) {
      await channel.invokeMethod<void>('disconnect', {'token': token});
      rethrow;
    }
  }
}

class Chromecast extends Renderer {
  Chromecast(String name, InternetAddress local, Uri receiver, {this.token = 0})
    : super(name, local, receiver, 'Google Cast');
  final int token;

  Future<Map<String, dynamic>> _status() async => (await CastRoute.channel.invokeMapMethod<String, dynamic>('status'))!;

  @override
  Future<void> load(Uri link, String title, bool Function() current) async {
    final mime = switch (link.path.split('.').last) {
      'mp3' => 'audio/mpeg',
      'flac' => 'audio/flac',
      'wav' => 'audio/wav',
      'webm' => 'audio/webm',
      'mp4' => 'video/mp4',
      _ => 'audio/mp4',
    };
    await CastRoute.channel.invokeMethod<void>('load', {'url': link.toString(), 'title': title, 'mime': mime});
  }

  @override
  Future<String> command(String verb, [Uri? media]) async {
    await CastRoute.channel.invokeMethod<void>(verb);
    return '';
  }

  @override
  Future<bool> owns(Uri link) async => (await _status())['url'] == link.toString();

  @override
  Future<String> state() async => (await _status())['state'] as String;

  @override
  Future<({Duration position, Duration duration})?> progress() async {
    final info = await _status();
    return (
      position: Duration(milliseconds: info['position'] as int),
      duration: Duration(milliseconds: info['duration'] as int),
    );
  }

  @override
  Future<void> seek(Duration at) => CastRoute.channel.invokeMethod<void>('seek', {'ms': at.inMilliseconds});

  @override
  Future<void> disconnect() => CastRoute.channel.invokeMethod<void>('disconnect', {'token': token});
}
