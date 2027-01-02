import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../sources/http.dart';

/// One immutable source for one receiver. Neither local file paths nor
/// playback credentials are included in the URI given to the renderer.
class SongRelay {
  SongRelay(this.source, this.receiver, {this.folder});
  final Directory? folder;
  RandomAccessFile? _file;
  int _length = 0;
  Future<void> _reads = Future.value();
  final ResolvedStream source;
  final String receiver;
  final _http = HttpClient()..autoUncompress = false;
  final _first = Completer<bool>();
  HttpServer? _server;
  bool _closed = false;
  int _requests = 0;

  Future<bool> get requested => _first.future;

  static bool isMedia(List<int> bytes) {
    if (bytes.length < 12) return false;
    final head = latin1.decode(bytes.take(12).toList());
    return head.startsWith('ID3') ||
        head.startsWith('OggS') ||
        head.startsWith('fLaC') ||
        head.startsWith('RIFF') && head.endsWith('WAVE') ||
        head.startsWith('ftyp', 4) ||
        head.startsWith('\x1a\x45\xdf\xa3') ||
        bytes[0] == 255 && (bytes[1] & 224) == 224;
  }

  static bool allowedType(String? mime) =>
      mime != null &&
      !mime.contains('mpegurl') &&
      !mime.contains('playlist') &&
      (mime.startsWith('audio/') || mime.startsWith('video/') || mime == 'application/octet-stream');

  Future<HttpClientResponse> _fetch(String method, String? range) async {
    final upstream = await _http.openUrl(method, source.uri).timeout(const Duration(seconds: 10));
    upstream.followRedirects = false;
    source.headers?.forEach((k, v) => upstream.headers.set(k, v));
    upstream.headers.set('Accept-Encoding', 'identity');
    if (range != null) upstream.headers.set('Range', range);
    final response = await upstream.close().timeout(const Duration(seconds: 12));
    if (![200, 206].contains(response.statusCode) || !allowedType(response.headers.contentType?.mimeType)) {
      await response.listen(null).cancel();
      throw const FormatException();
    }
    return response;
  }

  Future<void> _validate() async {
    if (source.uri.scheme == 'file') {
      final path = File.fromUri(source.uri);
      if (folder == null ||
          source.uri.host.isNotEmpty ||
          !RegExp(r'\.(mp3|webm|m4a|flac|wav|mp4|audio|ogg|aac)$', caseSensitive: false).hasMatch(path.path) ||
          await FileSystemEntity.type(path.path, followLinks: false) != FileSystemEntityType.file) {
        throw const FormatException();
      }
      final root = await folder!.resolveSymbolicLinks();
      final canonical = File(await path.resolveSymbolicLinks());
      if (canonical.parent.path != root) throw const FormatException();
      final handle = await canonical.open();
      if (_closed) {
        await handle.close();
        throw const FormatException();
      }
      _file = handle;
      _length = await handle.length();
      if (!isMedia(await handle.read(16))) throw const FormatException();
    } else {
      if (source.uri.scheme != 'https' ||
          source.uri.userInfo.isNotEmpty ||
          !source.fresh ||
          RegExp(r'\.(m3u8?|mpd)$', caseSensitive: false).hasMatch(source.uri.path)) {
        throw const FormatException();
      }
      // Check byte zero even when the first TV request seeks into the item.
      final response = await _fetch('GET', 'bytes=0-31');
      final prefix = <int>[];
      await for (final block in response.timeout(const Duration(seconds: 10))) {
        prefix.addAll(block.take(32));
        if (prefix.length >= 12) break;
      }
      if (!isMedia(prefix)) throw const FormatException();
    }
  }

  // Serialize seeks on the original handle. A path replacement cannot change
  // what is shared by a subsequent Range request.
  Stream<List<int>> _slice(int from, int to) async* {
    while (!_closed && from <= to) {
      final read = _reads.then((_) async {
        await _file!.setPosition(from);
        return _file!.read(min(to - from + 1, 65536));
      });
      _reads = read.then<void>((_) {}, onError: (Object _) {});
      final chunk = await read;
      if (chunk.isEmpty) throw const FormatException();
      from += chunk.length;
      yield chunk;
    }
  }

  Future<Uri> open(InternetAddress local) async {
    if (_server != null || _closed) throw StateError('Session closed');
    try {
      await _validate().timeout(const Duration(seconds: 18));
    } catch (_) {
      await close();
      rethrow;
    }
    if (_closed) throw StateError('Session cancelled');
    final random = Random.secure();
    final key = base64Url.encode(List.generate(24, (_) => random.nextInt(256)));
    final server = await HttpServer.bind(local, 0);
    if (_closed) {
      await server.close(force: true);
      throw StateError('Session cancelled');
    }
    _server = server;
    server.idleTimeout = const Duration(seconds: 12);
    final (ext, mime) = switch (source.codec.toLowerCase()) {
      'mp3' => ('mp3', 'audio/mpeg'),
      'flac' => ('flac', 'audio/flac'),
      'wav' => ('wav', 'audio/wav'),
      'opus' || 'vorbis' => ('webm', 'audio/webm'),
      'mp4' || 'h264' => ('mp4', 'video/mp4'),
      _ => ('m4a', 'audio/mp4'),
    };
    final link = Uri(scheme: 'http', host: local.address, port: server.port, path: '/$key.$ext');
    server.listen((req) => unawaited(_serve(req, link.path, mime)), onError: (Object _) => unawaited(close()));
    return link;
  }

  static (int, int)? range(String? value, int size) {
    if (size <= 0) return null;
    if (value == null) return (0, size - 1);
    final match = RegExp(r'^bytes=(\d{0,18})-(\d{0,18})$').firstMatch(value);
    if (match == null) return null;
    final start = int.tryParse(match[1]!);
    final end = int.tryParse(match[2]!);
    if (start == null) return end == null || end == 0 ? null : (max(0, size - end), size - 1);
    if (start >= size || end != null && end < start) return null;
    return (start, min(end ?? size - 1, size - 1));
  }

  Future<void> _serve(HttpRequest req, String path, String mime) async {
    final out = req.response;
    _requests++;
    try {
      out.persistentConnection = false;
      if (_closed ||
          req.connectionInfo?.remoteAddress.address != receiver ||
          req.uri.path != path ||
          req.uri.hasQuery ||
          !{'GET', 'HEAD', 'OPTIONS'}.contains(req.method)) {
        out.statusCode = 404;
        return;
      }
      if (_requests > 4) {
        out.statusCode = 503;
        return;
      }
      // Cast's receiver uses browser range requests. IP and token checks above
      // apply even to the preflight. Never allow credentials or arbitrary headers.
      out.headers.set('Access-Control-Allow-Origin', '*');
      out.headers.set('Access-Control-Expose-Headers', 'Content-Length, Content-Range, Accept-Ranges');
      if (req.method == 'OPTIONS') {
        out.headers.set('Access-Control-Allow-Methods', 'GET, HEAD, OPTIONS');
        out.headers.set('Access-Control-Allow-Headers', 'Range, Content-Type');
        out.statusCode = 204;
        return;
      }
      final bytes = req.headers.value(HttpHeaders.rangeHeader);
      if (bytes != null && range(bytes, 0x7fffffffffffffff) == null) {
        out.statusCode = 416;
        return;
      }
      out.headers.set('Cache-Control', 'no-store');
      out.headers.set('Accept-Ranges', 'bytes');
      out.headers.set('transferMode.dlna.org', 'Streaming');
      out.headers.set('Content-Type', mime);
      final Stream<List<int>> data;
      if (source.uri.scheme == 'file') {
        final length = _length;
        final slice = range(bytes, length);
        if (slice == null) {
          out.statusCode = 416;
          out.headers.set('Content-Range', 'bytes */$length');
          return;
        }
        final (from, to) = slice;
        out.contentLength = to - from + 1;
        if (bytes != null) {
          out.statusCode = 206;
          out.headers.set('Content-Range', 'bytes $from-$to/$length');
        }
        data = _slice(from, to);
      } else {
        if (source.uri.scheme != 'https' || source.uri.userInfo.isNotEmpty || !source.fresh) {
          out.statusCode = 502;
          return;
        }
        final response = await _fetch(req.method, bytes);
        out.statusCode = response.statusCode;
        if (response.contentLength >= 0) out.contentLength = response.contentLength;
        final contentRange = response.headers.value('Content-Range');
        if (contentRange != null) out.headers.set('Content-Range', contentRange);
        final type = response.headers.contentType;
        if (type != null && {'audio', 'video'}.contains(type.primaryType)) out.headers.contentType = type;
        data = response;
        if (req.method == 'HEAD') await response.drain<void>();
      }
      if (req.method == 'GET') {
        await for (final block in data.timeout(const Duration(seconds: 25))) {
          if (_closed) break;
          out.add(block);
          await out.flush();
          if (!_first.isCompleted) _first.complete(true);
        }
      }
    } catch (_) {
      try {
        out.statusCode = 502;
      } catch (_) {}
    } finally {
      _requests--;
      try {
        await out.close();
      } catch (_) {}
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (!_first.isCompleted) _first.complete(false);
    _http.close(force: true);
    await _server?.close(force: true);
    await _reads;
    await _file?.close();
  }
}
