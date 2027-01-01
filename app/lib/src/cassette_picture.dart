import 'dart:async';

import 'sources/http.dart';
import 'sources/sources.dart' as sources;
import 'sources/youtube.dart' show videoYouTube;
import 'track.dart';
import 'util.dart';

/// Resolve only the visible cassette. Never construct a second Flutter player.
class CassettePicture {
  CassettePicture(this.offer, {this.resolve = _lookup});

  final Future<void> Function(Map<String, Object>?) offer;
  final Future<ResolvedStream?> Function(Json, String?, bool Function()) resolve;
  static Future<ResolvedStream?> _lookup(Json track, String? playingVideo, bool Function() active) async {
    if (playingVideo != null) return videoYouTube(playingVideo, active: active);
    return (await sources.videoFor(track, active: active))?.picture;
  }

  (String, String?, int)? _active;
  int _generation = 0;
  Timer? _expiry;

  Future<void> sync(String? requested, Json? track, String? playingVideo, int blur) async {
    final wanted = requested != null && track != null && trackKey(track) == requested && blur > 0
        ? (requested, playingVideo, blur) : null;
    if (wanted == _active) return;
    _active = wanted;
    final generation = ++_generation;
    _expiry?.cancel();
    await offer(null);
    if (generation != _generation || wanted == null || track == null) return;
    var expired = false;
    try {
      final source = await resolve(track, playingVideo, () => !expired && generation == _generation)
          .timeout(const Duration(seconds: 18));
      if (generation != _generation || source == null || !source.fresh ||
          source.codec != 'h264' || !source.uri.isScheme('https')) {
        return;
      }
      _expiry = Timer(source.expires.difference(DateTime.now()), () {
        if (generation == _generation) unawaited(offer(null));
      });
      await offer({
        'id': wanted.$1,
        'url': source.uri.toString(),
        'headers': source.headers ?? const <String, String>{},
        'blur': blur * .4,
      });
    } catch (_) {
      // Artwork stays visible. Never log signed media URLs or headers.
    } finally {
      expired = true;
    }
  }
}
