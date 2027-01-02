import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../sources/http.dart';
import 'receiver.dart';
import 'chromecast.dart';
import 'relay.dart';

typedef CastItem = ({ResolvedStream media, Directory? folder, String title, Duration length});

/// Queue advances belong to the playback service, never the foreground widget.
class SongCast extends ChangeNotifier {
  SongCast({this.pollInterval = const Duration(seconds: 2)});
  final Duration pollInterval;
  Future<CastItem?> Function(int direction, bool natural)? nextItem;
  VoidCallback? onFinished;
  Duration _anchor = Duration.zero;
  bool continuous = false;
  bool handedOff = false;
  bool changing = false;
  int _stalledPolls = 0;
  bool get buffering => changing || _stalledPolls > 0;
  bool get audible => playing && !buffering;
  Duration position = Duration.zero;
  Duration length = Duration.zero;
  bool _nearEnd = false;
  final _elapsed = Stopwatch();
  bool get playing => handedOff && !_paused;
  Renderer? _display;
  Renderer? get display => _display;
  SongRelay? _relay;
  SongRelay? _previousRelay;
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
  int _epoch = 0;
  int get epoch => _epoch;

  Future<void> start(
    Renderer target,
    ResolvedStream media,
    Future<void> Function() pauseLocal, {
    Directory? folder,
    bool queue = false,
    String title = 'Paattu',
    Duration duration = Duration.zero,
  }) async {
    if (_busy || active) return;
    _busy = true;
    _paused = false;
    problem = null;
    _display = target;
    continuous = queue;
    await _send(target, (media: media, folder: folder, title: title, length: duration), pauseLocal);
  }

  Future<void> _send(
    Renderer target,
    CastItem item,
    Future<void> Function()? pauseLocal, {
    String? previousState,
  }) async {
    final previous = _link;
    _previousRelay = _relay;
    final relay = SongRelay(item.media, target.control.host, folder: item.folder);
    _relay = relay;
    notifyListeners();
    try {
      final link = await relay.open(target.local);
      if (_relay != relay) return;
      if (previous != null && !await target.owns(previous)) throw const FormatException();
      if (_relay != relay) return;
      if (previousState != null && await target.state() != previousState) {
        if (_relay == relay) await stop(remote: false);
        return;
      }
      if (_relay != relay) return;
      await _previousRelay?.close();
      if (_relay != relay) return;
      _previousRelay = null;
      _link = link;
      _started = true;
      await target.load(link, item.title, () => _relay == relay);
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
      _nearEnd = false;
      _anchor = position = Duration.zero;
      _stalledPolls = 0;
      length = item.length;
      _elapsed
        ..reset()
        ..start();
      _paused = false;
      handedOff = true;
      changing = false;
      notifyListeners();
      await pauseLocal?.call();
      if (_relay != relay) return;
      _expiry = Timer(const Duration(hours: 2), () => unawaited(stop(remote: false)));
      _watch = Timer.periodic(pollInterval, (_) => unawaited(refresh()));
      _busy = false;
      notifyListeners();
    } catch (_) {
      if (_relay != relay) return;
      problem = 'The display could not play this stream. Try another song or mirror your screen.';
      await stop();
    }
  }

  Future<void> advance({int direction = 1, bool natural = false}) async {
    final target = _display, old = _relay, link = _link;
    if (!handedOff || _busy || old == null || target == null || link == null) return;
    if (natural) onFinished?.call();
    if (_relay != old) return;
    if (!continuous || nextItem == null) {
      if (natural) await stop(remote: false);
      return;
    }
    final previousState = natural
        ? (target is Chromecast ? 'FINISHED' : 'STOPPED')
        : (_paused ? 'PAUSED_PLAYBACK' : 'PLAYING');
    _busy = changing = true;
    _paused = false;
    _watch?.cancel();
    _elapsed.stop();
    notifyListeners();
    try {
      if (!await target.owns(link)) {
        if (_relay == old) await stop(remote: false);
        return;
      }
      if (_relay != old) return;
      final item = await nextItem!(direction, natural).timeout(const Duration(seconds: 45));
      if (_relay != old) return;
      if (item == null) {
        await stop(remote: !natural);
        return;
      }
      _expiry?.cancel();
      await _send(target, item, null, previousState: previousState);
    } catch (_) {
      if (_relay != old) return;
      problem = 'Could not load the next song. Sharing ended.';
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
      if (!owned || state == 'NO_MEDIA_PRESENT') {
        await stop(remote: false);
        return;
      }
      if (state == 'FINISHED') {
        await advance(natural: true);
        return;
      }
      if (state == 'STOPPED') {
        // UPnP has no finished reason. Only advance after observed playback
        // near the end; never replace a different item or restart an early stop.
        if (target is! Chromecast && _nearEnd && !_paused) {
          await advance(natural: true);
        } else {
          await stop(remote: false);
        }
      } else if (state == 'PLAYING' || state == 'PAUSED_PLAYBACK') {
        _stalledPolls = 0;
        final timing = await target.progress().catchError((Object _) => null);
        if (_relay != relay || _busy) return;
        _paused = state == 'PAUSED_PLAYBACK';
        if (_paused) {
          _elapsed.stop();
        } else {
          _elapsed.start();
        }
        if (timing != null && timing.position > Duration.zero) {
          if (timing.duration > Duration.zero) length = timing.duration;
          _anchor = position = timing.position;
          _elapsed.reset();
        } else {
          position = _anchor + _elapsed.elapsed;
        }
        _nearEnd =
            timing != null &&
            timing.position > Duration.zero &&
            length > Duration.zero &&
            (length - position).inMilliseconds.abs() <= 4000;
        notifyListeners();
      } else {
        // Keep the service alive while buffering, without recording a listen.
        _elapsed.stop();
        _nearEnd = false;
        if (++_stalledPolls >= 15) {
          problem = 'The display stopped responding to playback. Sharing ended.';
          await stop();
        } else {
          notifyListeners();
        }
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

  Future<void> seek(Duration at) async {
    final target = _display, link = _link;
    if (_busy || !handedOff || target == null || link == null || at.isNegative) return;
    try {
      if (!await target.owns(link) || link != _link || _busy) return;
      await target.seek(at);
      if (link == _link) {
        _anchor = position = at;
        _elapsed.reset();
        _nearEnd = false;
        notifyListeners();
      }
    } catch (_) {
      if (link == _link) {
        problem = 'This display does not support seeking.';
        notifyListeners();
      }
    }
  }

  Future<void> toggle() async {
    // A lock-screen pause during handoff must never leave a pending autoplay.
    if (changing) return stop();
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
      if (_relay == relay) {
        _paused = !_paused;
        if (_paused) {
          _elapsed.stop();
        } else {
          _elapsed.start();
        }
      }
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
    // Also cancel a pending native route selection before a display exists.
    _epoch++;
    final target = _display;
    if (target == null) return;
    _expiry?.cancel();
    _watch?.cancel();
    final link = _link;
    _link = null;
    final relay = _relay;
    final previous = _previousRelay;
    _previousRelay = null;
    final playing = _started;
    _relay = null;
    _display = null;
    handedOff = changing = continuous = false;
    _stalledPolls = 0;
    _elapsed.stop();
    _started = false;
    _busy = true;
    notifyListeners();
    try {
      await Future.wait([if (previous != null) previous.close(), if (relay != null) relay.close()]);
      if (remote && playing && link != null && await target.owns(link)) await target.command('Stop');
    } catch (_) {
      problem ??= 'Sharing ended. If buffered media is still playing, stop it on the display.';
    } finally {
      try {
        await target.disconnect();
      } catch (_) {}
      _busy = false;
      notifyListeners();
    }
  }
}
