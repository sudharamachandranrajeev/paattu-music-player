import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../sources/http.dart';
import 'receiver.dart';
import 'relay.dart';

/// A single user-selected item. Never follows the queue onto a shared screen.
class SongCast extends ChangeNotifier {
  Renderer? _display;
  Renderer? get display => _display;
  SongRelay? _relay;
  Timer? _expiry;
  Timer? _watch;
  Uri? _link;
  bool _checking = false;
  bool _started = false;
  bool _busy = false;
  bool _paused = false;
  String? problem;
  bool get busy => _busy;
  bool get paused => _paused;
  bool get active => _display != null;

  Future<void> start(
    Renderer target,
    ResolvedStream media,
    Future<void> Function() pauseLocal, {
    Directory? folder,
  }) async {
    if (_busy || active) return;
    _busy = true;
    _paused = false;
    problem = null;
    _display = target;
    final relay = SongRelay(media, target.control.host, folder: folder);
    _relay = relay;
    notifyListeners();
    try {
      final link = await relay.open(target.local);
      if (_relay != relay) return;
      _link = link;
      await target.command('SetAVTransportURI', link);
      if (_relay != relay) return;
      if (!await target.owns(link)) throw const FormatException();
      if (_relay != relay) return;
      _started = true;
      await target.command('Play');
      if (_relay != relay) return;
      if (!await relay.requested.timeout(const Duration(seconds: 15))) throw const FormatException();
      if (_relay != relay) return;
      // Some TVs probe a few bytes before rejecting an unsupported codec.
      var state = await target.state();
      for (var attempt = 0; state == 'TRANSITIONING' && attempt < 5; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 400));
        if (_relay != relay) return;
        state = await target.state();
      }
      if (_relay != relay) return;
      if (state != 'PLAYING') throw const FormatException();
      if (!await target.owns(link)) throw const FormatException();
      if (_relay != relay) return;
      await pauseLocal();
      if (_relay != relay) return;
      _expiry = Timer(const Duration(hours: 2), () => unawaited(stop(remote: false)));
      _watch = Timer.periodic(const Duration(seconds: 6), (_) => unawaited(refresh()));
      _busy = false;
      notifyListeners();
    } catch (_) {
      if (_relay != relay) return;
      problem = 'The display could not play this stream. Try another song or mirror your screen.';
      await stop();
    }
  }

  Future<void> refresh() async {
    final relay = _relay, target = _display, link = _link;
    if (_checking || _busy || relay == null || target == null || link == null) return;
    _checking = true;
    try {
      final owned = await target.owns(link);
      if (_relay != relay || _busy) return;
      final state = owned ? await target.state() : 'STOPPED';
      if (_relay != relay || _busy) return;
      if (state == 'STOPPED' || state == 'NO_MEDIA_PRESENT') {
        await stop(remote: false);
      } else if (state == 'PLAYING' || state == 'PAUSED_PLAYBACK') {
        _paused = state == 'PAUSED_PLAYBACK';
        notifyListeners();
      }
    } catch (_) {
      if (_relay == relay && !_busy) {
        problem = 'Lost contact with the display. Sharing ended.';
        await stop(remote: false);
      }
    } finally {
      _checking = false;
    }
  }

  Future<void> toggle() async {
    final target = _display;
    final relay = _relay;
    if (_busy || target == null || relay == null) return;
    _busy = true;
    problem = null;
    notifyListeners();
    try {
      final owned = await target.owns(_link!);
      if (_relay != relay) return;
      if (!owned) return await stop(remote: false);
      await target.command(_paused ? 'Play' : 'Pause');
      if (_relay == relay) _paused = !_paused;
    } catch (_) {
      if (_relay == relay) problem = 'The display did not accept this control. Try its remote.';
    } finally {
      if (_relay == relay) {
        _busy = false;
        notifyListeners();
      }
    }
  }

  Future<void> stop({bool remote = true}) async {
    final target = _display;
    if (target == null) return;
    _expiry?.cancel();
    _watch?.cancel();
    final link = _link;
    _link = null;
    final relay = _relay;
    final playing = _started;
    _relay = null;
    _display = null;
    _started = false;
    _busy = true;
    notifyListeners();
    try {
      await relay?.close();
      if (remote && playing && link != null && await target.owns(link)) await target.command('Stop');
    } catch (_) {
      problem ??= 'Sharing ended. If buffered media is still playing, stop it on the display.';
    } finally {
      _busy = false;
      notifyListeners();
    }
  }
}
