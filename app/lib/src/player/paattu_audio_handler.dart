// The player: a queue of songs (library JSON maps), streamed one at a time.
// Stream links are found just before a song plays (they expire); the next two
// songs are fetched (and downloaded, song_cache.dart) while this one plays,
// and a stream that fails is tried again another way, then as the same song
// on another site, before the song is skipped with the reason why.
//
// There are two players ("decks"): the next song gets ready on the other one
// before this one ends, so it starts at once, and the two cross-fade. When
// the queue runs low, the radio (radio.dart) adds songs like the one playing.
//
// On Android this is the audio_service handler behind the media
// notification and lock screen; on the desktop it is used directly.

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:rxdart/rxdart.dart';

import '../cast/session.dart';
import '../history.dart' show fullyPlayed;
import '../log.dart';
import '../offline.dart';
import '../sound.dart';
import '../sources/http.dart' show reachable, streamStatus;
import '../sources/sources.dart';
import '../titles.dart';
import '../track.dart';
import '../util.dart';
import 'android_power.dart';
import 'android_surround.dart';
import 'reasons.dart';
import 'rhythm.dart';
import 'sleep_timer.dart';
import 'song_cache.dart';

/// Why this device can't play (libmpv didn't load on the desktop), or null.
/// The app still opens; picking a song shows this instead.
String? playbackUnavailable;

class PaattuAudioHandler extends BaseAudioHandler with SeekHandler {
  final cast = SongCast();
  final _remotePlaying = BehaviorSubject<bool?>.seeded(null);
  int? _remoteLoad;
  bool _resumeNeedsReload = false;
  Directory? get castFolder => _deck.castFolder;
  ResolvedStream? get castSource {
    if (_loading || _sleepFading || _index < 0 || _decks.isEmpty || !identical(_deck.castTrack, current.value)) return null;
    final source = _deck.castMedia;
    return source != null && (source.uri.scheme == 'file' || source.fresh && source.uri.scheme == 'https')
        ? source : null;
  }
  PaattuAudioHandler() {
    cast.nextItem = _castNext;
    cast.onFinished = () {
      // The same deck can be replayed or cast again without another _showSong.
      _listened(keepLoaded: true);
      sleep.songEnded();
      if (sleep.due) unawaited(_sleepNow());
    };
    cast.addListener(() {
      if (_decks.isEmpty) return;
      if (!cast.active && _remoteLoad == _generation) {
        _resumeNeedsReload = true;
        _generation++;
        _remoteLoad = null;
        _loading = false;
        loading.add(false);
      }
      _remotePlaying.add(cast.handedOff ? cast.playing : null);
      _positions.add(position);
      _broadcast(_player.playbackEvent);
    });
    _decks.forEach(_watch);
    _liveDeck.listen((deck) => _positions.add(deck.player.position));
    Timer.periodic(_tickEvery, (_) => _tick());
  }

  /// Follow [deck]'s player: its state while it is the one playing, its
  /// errors, and the end of its song.
  void _watch(_Deck deck) {
    final p = deck.player;
    deck.watching = [
      // Errors are handled from errorStream; this one only reports state.
      p.playbackEventStream.listen((event) {
        if (deck == _deck) _broadcast(event);
      }, onError: (Object _, StackTrace _) {}),
      p.playingStream.listen((playing) {
        if (deck != _deck) return;
        // The live player stopping by itself (another app took the sound,
        // headphones out) is a pause; between songs it's only changing over.
        if (!playing && !_loading && p.processingState != ProcessingState.idle) _playIntent = false;
        _broadcast(p.playbackEvent);
      }),
      p.processingStateStream.listen((state) {
        if (state == ProcessingState.completed && deck == _deck) unawaited(_completed());
      }),
      p.errorStream.listen((error) => _deckFailed(deck, error)),
      p.durationStream.listen((duration) {
        final item = mediaItem.value;
        if (deck == _deck && item != null && duration != null && item.duration != duration) {
          mediaItem.add(item.copyWith(duration: duration));
        }
      }),
      // The player's one position stream, for as long as it lives (see
      // positionStream).
      p
          .createPositionStream(minPeriod: const Duration(milliseconds: 16), maxPeriod: const Duration(milliseconds: 200))
          .listen((position) {
        if (deck == _deck && !cast.handedOff) _positions.add(position);
      }),
    ];
  }

  /// Starting [deck]'s player failed. just_audio asks the phone's equaliser
  /// for its bands as the player starts, and some phones haven't one ready
  /// then; it keeps such a failure until the player is stopped, so every
  /// later song would fail the same way. Stop it, so the next try starts
  /// afresh; after a second failure in a row the deck goes on without the
  /// phone's equaliser and loudness enhancer. (A stream that won't load is a
  /// PlayerException, not a PlatformException.) Whether to try the same way
  /// again: twice at most.
  Future<bool> _restart(_Deck deck, Object error) async {
    if (error is! PlatformException) return false;
    final again = deck.failedStarts < 2;
    deck.failedStarts++;
    final plain = deck.failedStarts == 2 && deck.equalizer != null;
    if (again) {
      problemLog.error(
          'the player did not start; ${plain ? 'going on without the phone equaliser' : 'starting it again'}', error);
    }
    if (!plain) {
      await deck.player.stop();
      return again;
    }
    for (final subscription in deck.watching) {
      await subscription.cancel();
    }
    final old = deck.player;
    deck.build(effects: false);
    _watch(deck);
    if (deck == _deck) _liveDeck.add(deck);
    await deck.player.setSpeed(_sound.speed);
    try {
      await old.dispose();
    } catch (_) {
      // It never started.
    }
    messages.add("This phone's equaliser didn't start, so songs play without the sound settings.");
    return true;
  }

  final _decks = [_Deck(), _Deck()];
  int _live = 0;

  /// The deck playing (the one the controls and the screen follow), and the
  /// other, where the next song gets ready.
  _Deck get _deck => _decks[_live];
  _Deck get _spare => _decks[1 - _live];
  late final _liveDeck = BehaviorSubject<_Deck>.seeded(_deck);
  AudioPlayer get _player => _deck.player;

  Sound _sound = const Sound();
  final _random = Random();
  double _volume = 1;
  bool _balance = true;

  set balanceVolume(bool enabled) {
    if (_balance == enabled) return;
    _balance = enabled;
    if (Platform.isAndroid && !_loading && !_sleepFading && _fadingOut == null && _deck.loaded) {
      unawaited(_player.setVolume(_level(_deck)));
    }
  }

  double _level(_Deck deck) => _volume * (_balance && Platform.isAndroid ? deck.gain : 1);
  final _volumes = BehaviorSubject<double>.seeded(1);

  /// Seconds the songs overlap, fading one into the next (0 for none).
  int crossfade = 3;

  /// Download the next songs while this one plays (off to save data).
  bool cacheAhead = true;
  SongCache? cache;

  /// The songs' rhythms, for Now Playing (rhythm.dart).
  RhythmFinder? rhythms;

  /// Songs kept on this device (offline.dart): played from here when they are,
  /// and added to as the songs worth keeping are listened to.
  OfflineLibrary? offline;

  /// Keep the songs listened to, so they play with no internet next time.
  bool keepListened = false;

  /// Carry on with songs like the last one when the queue runs out.
  bool autoRadio = true;

  /// Video mode: a song that has a video plays the video's own sound, so the
  /// singing matches the lips on Now Playing (setVideoMode).
  bool _videoMode = false;

  /// The YouTube video whose sound is playing (video mode), or null.
  final playingVideo = BehaviorSubject<String?>.seeded(null);

  /// Whether the internet can be reached (a test gives its own).
  Future<bool> Function() online = reachable;

  /// Stopping by itself, after a while or at the end of the song (sleep_timer.dart).
  final sleep = SleepTimer();

  /// The fade the sleep timer is doing, and whether one is going.
  int _sleepFade = 0;
  bool _sleepFading = false;

  /// Seconds the song is quieted over before the sleep timer stops it.
  static const _sleepFadeOut = Duration(seconds: 8);

  /// Songs like a song, for the radio (radio.dart's SongRadio.next).
  Future<List<Json>> Function(Json station, List<Json> queue)? radioSongs;

  /// A song was played (or skipped): how many seconds of how long it is.
  void Function(Json track, int heard, int? length)? onPlayed;

  /// A song the radio queued was taken out of Up next before it played.
  void Function(Json track)? onRemovedFromRadio;

  /// Songs in play order, and where the queue was before shuffling.
  final List<Json> _queue = [];
  List<Json>? _unshuffled;
  int _index = -1;
  AudioServiceRepeatMode _repeat = AudioServiceRepeatMode.none;
  bool _shuffle = false;

  final _streams = <String, ResolvedStream>{};
  // A decoder or output failure doesn't establish that the saved file is bad.
  // Bypass it for automatic retries until the listener chooses a new queue.
  final _bypassSaved = <String>{};

  /// The ways to play the song at [_index] (its stream asked one way, then
  /// another; then the same song on another site) and the one being tried.
  List<_Way> _ways = const [];
  int _way = 0;
  Json? _waysFor;
  bool _lookedElsewhere = false;
  String? _firstReason;
  int _failures = 0;
  int _generation = 0;
  bool _loading = false;

  /// Whether music is meant to be playing: true from play until pause or
  /// stop, through loading a song and changing decks, when no player is
  /// playing for a moment. Android is told this, not the player's own state:
  /// a moment of "paused" takes the media service out of the foreground, and
  /// with the screen locked some phones then freeze or kill the app, and it
  /// isn't allowed back into the foreground from the background, so the
  /// music stops and the notification, lock screen and widget controls go.
  bool _playIntent = false;

  /// The next song, loading or loaded on the spare deck; the last song tried
  /// there (a song that wouldn't get ready isn't tried again).
  _Ready? _ready;
  Json? _triedReady;

  /// The deck fading out, and the fade's number.
  _Deck? _fadingOut;
  int _fade = 0;

  /// The song being listened to, and for how long.
  Json? _heardTrack;
  Duration _heard = Duration.zero;
  int? _heardLength;

  /// The radio's song (null when the radio is off); whether it was turned
  /// off for this queue; the station whose songs are being fetched.
  final radio = BehaviorSubject<Json?>.seeded(null);
  bool _radioStopped = false;
  Json? _extendingFor;

  /// The song playing (or loading), with the stream's quality.
  final current = BehaviorSubject<Json?>.seeded(null);
  final quality = BehaviorSubject<String>.seeded('');
  final queueTracks = BehaviorSubject<List<Json>>.seeded(const []);
  final loading = BehaviorSubject<bool>.seeded(false);

  /// Things to tell the person ("Couldn't play …").
  final messages = StreamController<String>.broadcast();

  int get index => _index;
  AudioServiceRepeatMode get repeat => _repeat;
  Duration get position => cast.handedOff ? cast.position : _player.position;
  double get speed => _player.speed;
  /// The live song's position, as just_audio's positionStream paces it. One
  /// stream fed by each deck's for good: just_audio's own leaves a timer
  /// running each time its last listener goes and a new one comes, which a
  /// change of song or a rebuilt widget does, and the app slowed the longer
  /// it ran.
  Stream<Duration> get positionStream => _positions.stream;
  final _positions = BehaviorSubject<Duration>.seeded(Duration.zero);
  Stream<Duration> get bufferedStream => _liveDeck.switchMap((d) => d.player.bufferedPositionStream);
  Stream<Duration?> get durationStream => _liveDeck.switchMap((d) => d.player.durationStream);
  Stream<bool> get playingStream => Rx.combineLatest2<bool, bool?, bool>(
      _liveDeck.switchMap((d) => d.player.playingStream), _remotePlaying,
      (local, remote) => remote ?? local).distinct();
  bool get playing => cast.handedOff ? cast.playing : _player.playing;
  double get volume => _volume;
  Stream<double> get volumeStream => _volumes.stream;

  // ---------------------------------------------------------------- the queue

  /// Play [tracks], starting at [start] (or anywhere, shuffled).
  Future<void> playTracks(List<Json> tracks, {int start = 0, bool shuffled = false}) =>
      _replaceQueue(tracks, start: start, shuffled: shuffled);

  Future<void> _replaceQueue(List<Json> tracks, {int start = 0, bool shuffled = false, bool fallback = false}) async {
    final songs = tracks.where((t) => trackId(t).isNotEmpty).toList();
    if (songs.isEmpty) return;
    if (!fallback) _bypassSaved.clear();
    _queue
      ..clear()
      ..addAll(songs);
    _unshuffled = null;
    _shuffle = false;
    var at = start.clamp(0, songs.length - 1);
    if (shuffled) {
      final first = _queue.removeAt(_random.nextInt(_queue.length));
      _queue.shuffle(_random);
      _queue.insert(0, first);
      _unshuffled = List.of(songs);
      _shuffle = true;
      at = 0;
    }
    // A new queue: the radio starts again when it runs low (auto radio).
    radio.add(null);
    _radioStopped = false;
    _publishQueue();
    await _playAt(at, autoplay: !fallback || _playIntent);
  }

  Future<void> playTrack(Json track) => playTracks([track]);

  /// Put songs straight after the one playing.
  void playNext(List<Json> tracks) {
    if (_queue.isEmpty) {
      unawaited(playTracks(tracks));
      return;
    }
    _queue.insertAll(_index + 1, tracks);
    _unshuffled?.addAll(tracks);
    _publishQueue();
    messages.add(tracks.length == 1 ? 'Playing ${trackTitle(tracks.first)} next' : 'Playing ${tracks.length} songs next');
  }

  /// Add songs to the end of the queue.
  void enqueue(List<Json> tracks) {
    if (_queue.isEmpty) {
      unawaited(playTracks(tracks));
      return;
    }
    _queue.addAll(tracks);
    _unshuffled?.addAll(tracks);
    _publishQueue();
    messages.add(tracks.length == 1 ? 'Added ${trackTitle(tracks.first)} to the queue' : 'Added ${tracks.length} songs to the queue');
  }

  void moveInQueue(int from, int to) {
    if (from < 0 || from >= _queue.length || to < 0 || to >= _queue.length || from == to) return;
    final track = _queue.removeAt(from);
    _queue.insert(to, track);
    if (_index == from) {
      _index = to;
    } else if (from < _index && to >= _index) {
      _index--;
    } else if (from > _index && to <= _index) {
      _index++;
    }
    _publishQueue();
  }

  @override
  Future<void> removeQueueItemAt(int index) async {
    if (index < 0 || index >= _queue.length) return;
    final removed = _queue.removeAt(index);
    _unshuffled?.remove(removed);
    if (index < _index) {
      _index--;
      _publishQueue();
    } else if (index == _index) {
      _publishQueue();
      if (_queue.isEmpty) {
        await stop();
      } else {
        await _playAt(min(index, _queue.length - 1), autoplay: _player.playing || _playIntent);
      }
    } else {
      _publishQueue();
      if (removed['_radio'] == true) {
        onRemovedFromRadio?.call(removed);
        await _extendRadio();
      }
    }
  }

  void clearUpcoming() {
    if (_index < 0) return;
    _queue.removeRange(_index + 1, _queue.length);
    _unshuffled = null;
    _shuffle = false;
    _publishQueue();
  }

  void _publishQueue() {
    _checkReady();
    queueTracks.add(List.unmodifiable(_queue));
    queue.add([for (final t in _queue) _mediaItem(t)]);
    _broadcast(_player.playbackEvent);
  }

  MediaItem _mediaItem(Json t, [Duration? duration]) {
    // YouTube's biggest thumbnail isn't there for every video; hqdefault is.
    final art = trackArtFallback(t) ?? trackArt(t);
    return MediaItem(
      id: trackId(t),
      extras: {'paattu.trackKey': trackKey(t)},
      title: trackTitle(t),
      artist: trackSubtitle(t),
      album: asString(t['movie']).isNotEmpty ? asString(t['movie']) : null,
      duration: duration ?? trackDuration(t),
      artUri: art == null ? null : Uri.tryParse(art),
    );
  }

  // ---------------------------------------------------------------- playing

  Future<CastItem?> _castNext(int direction, bool natural) async {
    if (!cast.handedOff || _index < 0 || _index >= _queue.length) return null;
    final int? next = natural && _repeat == AudioServiceRepeatMode.one
        ? _index
        : direction < 0
            ? max(0, _index - 1)
            : _index + 1 < _queue.length
                ? _index + 1
                : _repeat == AudioServiceRepeatMode.all ? 0 : null;
    if (next == null) {
      if (!natural) _listened(keepLoaded: true);
      return null;
    }
    final track = _queue[next];
    _remoteLoad = _generation + 1;
    final expected = _remoteLoad;
    try {
      await _playAt(next, autoplay: false, remote: true);
    } finally {
      if (_remoteLoad == expected) _remoteLoad = null;
    }
    if (expected != _generation) return null;
    if (!cast.changing || _index != next || next >= _queue.length ||
        !identical(_queue[next], track) || !identical(current.value, track)) {
      return null;
    }
    final source = castSource;
    if (source == null) throw const FormatException();
    return (
      media: source,
      folder: castFolder,
      title: trackTitle(track),
      length: _player.duration ?? Duration(seconds: toInt(track['duration']) ?? 0),
    );
  }

  Future<void> _playAt(int index, {bool autoplay = true, Duration? from, bool switching = false, bool remote = false}) async {
    if (index < 0 || index >= _queue.length) return;
    final problem = playbackUnavailable;
    if (problem != null) {
      messages.add(problem);
      return;
    }
    _endFade();
    if (!remote) unawaited(cast.stop());
    final generation = ++_generation;
    _resumeNeedsReload = remote;
    _deck.castTrack = null;
    final track = _queue[index];
    _playIntent = autoplay;
    // A new song (or the same one picked again) starts with its own stream;
    // resuming one that broke part way carries on with the next way. One
    // switching to its video's sound or back starts its ways afresh, but is
    // still the same listen.
    final resuming = !switching && from != null && identical(track, _waysFor);
    if (!resuming) {
      if (!switching) _listened();
      _startWays(track);
      playingVideo.add(null);
    }
    _index = index;
    // Ready on the other deck: it starts at once.
    final ready = _ready;
    if (!resuming && ready != null && ready.loaded && identical(ready.track, track)) {
      _ready = null;
      await _swapTo(ready, play: autoplay, remote:remote);
      return;
    }
    _dropReady();
    current.add(track);
    quality.add('');
    mediaItem.add(_mediaItem(track));
    _loading = true;
    loading.add(true);
    _broadcast(_player.playbackEvent);

    if (!resuming) {
      final video = await _videoOf(track);
      if (generation != _generation) return;
      // Its video's sound first, then the song's own ways.
      if (video != null) _ways.insertAll(0, [_Way(video, 0), _Way(video, 1)]);
    }
    final deck = _deck;
    while (true) {
      if (_way >= _ways.length) {
        if (!_lookedElsewhere) {
          _lookedElsewhere = true;
          final elsewhere = await alternatesFor(track).catchError((Object _) => <Json>[]);
          if (generation != _generation) return;
          problemLog.info('elsewhere for ${_describe(track)}: '
              '${elsewhere.isEmpty ? 'none' : elsewhere.map(_describe).join(', ')}');
          for (final other in elsewhere) {
            final last = streamAttempts(other) - 1;
            _ways.add(_Way(other, 0));
            if (last > 0) _ways.add(_Way(other, last));
          }
          if (elsewhere.isNotEmpty) continue;
        }
        _loading = false;
        loading.add(false);
        if (remote) throw const FormatException();
        await _skipBroken(track, generation);
        return;
      }
      final way = _ways[_way];
      ResolvedStream? stream;
      var loadingSource = false;
      try {
        stream = await _resolve(way.track, way.attempt);
        if (generation != _generation) return;
        if (Platform.isAndroid) {
          // Hold the opening frame until the effects and gain are ready.
          if (deck.player.playing) await deck.player.pause();
          if (generation != _generation) return;
          await deck.player.setVolume(0);
          if (generation != _generation) return;
        }
        final source = _source(deck, way, stream);
        loadingSource = true;
        await deck.player.setAudioSource(source, initialPosition: from).timeout(const Duration(seconds: 15));
        loadingSource = false;
        if (generation != _generation) return;
        await _loaded(deck);
        if (generation != _generation) return;
        _matchVolume(deck);
        await deck.player.setVolume(_level(deck));
        if (generation != _generation) return;
        deck.failedStarts = 0;
        _showSong(track, stream.label);
        _loading = false;
        loading.add(false);
        _failures = 0;
        playingVideo.add(way.track['video'] == true ? trackId(way.track) : null);
        problemLog.info('playing ${_describe(track)}: ${way.describe}, ${stream.label}, '
            '${deck.saved != null ? 'kept on this device' : deck.cached != null ? 'downloaded' : stream.uri.host}');
        if (_playIntent) unawaited(deck.player.play());
        _broadcast(deck.player.playbackEvent);
        _started();
        return;
      } on PlayerInterruptedException {
        return; // another song was picked meanwhile
      } catch (error, stack) {
        if (generation != _generation) return;
        // The player itself didn't start: the same way again, afresh.
        if (await _restart(deck, error)) {
          if (generation != _generation) return;
          continue;
        }
        // A downloaded file that won't play: stream the song instead.
        if (generation != _generation) return;
        if (loadingSource && error is PlayerException && _dropCached(deck)) continue;
        _streams.remove(_streamKey(way.track));
        await _noteFailure(track, way, error, stack, stream);
        if (generation != _generation) return;
        _way++;
        // With no internet the other ways and sites can't work either: go
        // straight on to the songs kept on this device (_skipBroken).
        if (_way == 1 && !await online()) {
          if (generation != _generation) return;
          _way = _ways.length;
          _lookedElsewhere = true;
          _firstReason = "there's no internet";
        }
      }
    }
  }

  /// In video mode, [track] as its video (sources.videoSong), if it has one
  /// found in good time; else null.
  Future<Json?> _videoOf(Json track) async {
    if (!_videoMode) return null;
    try {
      final found = await videoFor(track).timeout(const Duration(seconds: 8));
      return found == null ? null : videoSong(track, found.id);
    } catch (error) {
      problemLog.warn('Video soundtrack lookup unavailable (${error.runtimeType})');
      return null;
    }
  }

  /// Turn video mode on or off. The song playing changes to its video's sound
  /// (or back to its own) where it is, unless that is the same stream.
  Future<void> setVideoMode(bool on) async {
    if (on == _videoMode) return;
    _videoMode = on;
    _dropReady();
    if (_index < 0 || _index >= _queue.length || _loading) return;
    final track = _queue[_index];
    final video = await _videoOf(track);
    if (on != _videoMode || _loading || _index >= _queue.length || !identical(_queue[_index], track)) return;
    final wanted = video ?? track;
    if (_deck.source == _streamKey(wanted)) {
      playingVideo.add(video == null ? null : trackId(video));
      return;
    }
    if (!on && playingVideo.value == null) return;
    await _playAt(_index, autoplay: _playIntent, from: _player.position, switching: true);
  }

  void _startWays(Json track) {
    _waysFor = track;
    _ways = [for (var a = 0; a < streamAttempts(track); a++) _Way(track, a)];
    _way = 0;
    _lookedElsewhere = false;
    _firstReason = null;
  }

  /// What [deck] should play for [way]: the song kept on this device, else
  /// this run's download of it, else its stream.
  AudioSource _source(_Deck deck, _Way way, ResolvedStream stream) {
    deck.castTrack = null;
    deck.castFolder = null;
    deck.castMedia = stream;
    final key = _streamKey(way.track);
    deck.source = key;
    deck.loudnessDb = stream.loudnessDb;
    // A song kept offline arrives as a file: stream (offline.dart).
    if (stream.uri.scheme == 'file') {
      deck.castFolder = offline?.dir;
      deck.cached = null;
      deck.saved = key;
      return AudioSource.file(stream.uri.toFilePath(), tag: trackId(way.track));
    }
    final file = way.attempt == 0 ? cache?.file(key) : null;
    if (file != null) {
      deck.castMedia = ResolvedStream(file.uri, codec: stream.codec);
      deck.castFolder = cache?.dir;
    }
    deck.cached = file == null ? null : key;
    deck.saved = null;
    return file != null
        ? AudioSource.file(file.path, tag: trackId(way.track))
        : AudioSource.uri(stream.uri, headers: stream.headers, tag: trackId(way.track));
  }

  /// Retry a local source by streaming. Only disposable downloads are deleted.
  bool _dropCached(_Deck deck) {
    final saved = deck.saved;
    if (saved != null) {
      deck.saved = null;
      _bypassSaved.add(saved);
      return true;
    }
    final key = deck.cached;
    if (key == null) return false;
    deck.cached = null;
    cache?.drop(key);
    problemLog.warn('the download of $key would not play; streaming it');
    return true;
  }

  // Freeze the gain at playback start. A prefetch may have finished measuring
  // the file after the spare deck loaded, but a live song must not jump.
  void _matchVolume(_Deck deck) {
    final key = deck.source;
    deck.gain = trackGain(deck.loudnessDb, key == null ? null : rhythms?.knownLevel(key));
  }

  /// A deck that has played a song has the phone's equaliser: give it the sound.
  Future<void> _loaded(_Deck deck) async {
    deck.loaded = true;
    if (deck.equalizer != null) {
      try {
        await _phoneSound(deck).timeout(const Duration(seconds: 1));
      } catch (error) {
        problemLog.warn('equaliser: $error');
      }
    }
  }

  void _showSong(Json track, String label) {
    _resumeNeedsReload = false;
    _deck.castTrack = track;
    current.add(track);
    quality.add(label);
    final item = _mediaItem(track, _player.duration);
    mediaItem.add(item.copyWith(extras: {...?item.extras, 'quality': label}));
    // Played from the device: it stays when there isn't room for everything.
    offline?.notePlayed(_streamKey(track));
    if (!identical(_heardTrack, track)) {
      _heardTrack = track;
      _heard = Duration.zero;
      _heardLength = toInt(track['duration']);
    }
  }

  /// A song started: more radio songs if the queue is running low, and the
  /// next songs fetched a few seconds in (once this one has what it needs).
  void _started() {
    unawaited(_extendRadio());
    final generation = _generation;
    unawaited(Future<void>.delayed(const Duration(seconds: 4), () async {
      if (generation == _generation) await _prefetch();
    }));
  }

  /// Play the song made ready on the spare deck, at once or fading in.
  Future<void> _swapTo(_Ready ready, {required bool play, bool fade = false, bool remote = false}) async {
    if (!remote) unawaited(cast.stop());
    final old = _deck, next = ready.deck;
    _matchVolume(next);
    _live = _decks.indexOf(next);
    _liveDeck.add(next);
    _loading = false;
    loading.add(false);
    playingVideo.add(ready.video);
    _showSong(ready.track, ready.label);
    problemLog.info('playing ${_describe(ready.track)} (ready${fade ? ', fading in' : ''}): ${ready.label}');
    if (fade) {
      _fadeIn(old, next);
    } else {
      final generation = _generation;
      unawaited(old.player.stop());
      try {
        await next.player.setVolume(_level(next));
      } catch (error) {
        if (generation != _generation || next != _deck) return;
        problemLog.warn('ready volume failed, reloading: $error');
        return _playAt(_index, autoplay: _playIntent, from: Duration.zero);
      }
      if (generation != _generation || next != _deck) return;
      if (play && _playIntent) unawaited(next.player.play());
    }
    _failures = 0;
    _broadcast(next.player.playbackEvent);
    _started();
  }

  /// The two decks overlap for [crossfade] seconds, one fading out as the
  /// other fades in (equal power, so the sound doesn't dip).
  void _fadeIn(_Deck old, _Deck next) {
    final fade = ++_fade;
    _fadingOut = old;
    final total = max(1, crossfade) * 1000;
    unawaited(() async {
      await next.player.setVolume(0);
      if (fade != _fade) return; // paused or moved on already
      unawaited(next.player.play());
      final clock = Stopwatch()..start();
      while (fade == _fade) {
        final t = (clock.elapsedMilliseconds / total).clamp(0.0, 1.0);
        await Future.wait([
          old.player.setVolume(_level(old) * cos(t * pi / 2)),
          next.player.setVolume(_level(next) * sin(t * pi / 2)),
        ]);
        if (t >= 1) break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (fade == _fade) _endFade();
    }());
  }

  /// Finish a fade now: the old song stops, the new one at full volume.
  void _endFade() {
    final old = _fadingOut;
    if (old == null) return;
    _fade++;
    _fadingOut = null;
    unawaited(old.player.stop());
    unawaited(_player.setVolume(_level(_deck)));
  }

  static const _tickEvery = Duration(milliseconds: 250);

  /// Four times a second: run the sleep timer, count what's heard, get the
  /// next song ready 25 seconds before this one ends, and start the cross-fade.
  void _tick() {
    // The sleep timer counts down whether or not a song is playing.
    sleep.tick();
    if (sleep.due) return unawaited(_sleepNow());
    if (_sleepFading) return;
    if (cast.handedOff) {
      if (cast.audible && identical(_heardTrack, current.value)) {
        _heard += _tickEvery;
        if (cast.length > Duration.zero) _heardLength = cast.length.inSeconds;
      }
      return;
    }
    final deck = _deck, player = deck.player;
    if (_loading || _index < 0 || !player.playing) return;
    if (player.processingState == ProcessingState.ready && identical(_heardTrack, current.value)) {
      _heard += _tickEvery * player.speed;
    }
    final duration = player.duration;
    if (duration == null || duration <= Duration.zero) return;
    _heardLength = duration.inSeconds;
    final left = duration - player.position;
    final next = _nextIndex();
    if (next == null || _fadingOut != null) return;
    if (_ready == null && left <= const Duration(seconds: 25) && !identical(_triedReady, _queue[next])) {
      unawaited(_prepare(next));
    }
    final ready = _ready;
    final fade = Duration(seconds: crossfade);
    if (crossfade > 0 && ready != null && ready.loaded && ready.index == next && left <= fade && duration > fade * 3) {
      // This song is ending into the next: an end-of-song timer stops here,
      // without the cross-fade carrying on past it.
      sleep.songEnded();
      if (sleep.due) return unawaited(_sleepNow());
      _ready = null;
      _listened();
      _generation++;
      _index = next;
      _startWays(ready.track);
      unawaited(_swapTo(ready, play: true, fade: true));
    }
  }

  /// The sleep timer is up: quiet the song over a few seconds, then pause.
  /// The queue stays where it is, so play carries on from that song.
  Future<void> _sleepNow() async {
    final fade = ++_sleepFade;
    _sleepFading = true;
    unawaited(cast.stop());
    sleep.noticed();
    _endFade(); // a cross-fade going: let this one song be the last
    _dropReady(); // and don't start the next one
    final total = _sleepFadeOut.inMilliseconds;
    final clock = Stopwatch()..start();
    while (fade == _sleepFade) {
      final t = (clock.elapsedMilliseconds / total).clamp(0.0, 1.0);
      await _player.setVolume(_level(_deck) * (1 - t));
      if (t >= 1) break;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (fade != _sleepFade) return; // play was pressed meanwhile
    _sleepFading = false;
    await pause();
    await _player.setVolume(_level(_deck));
    messages.add('Sleep timer: Paattu stopped for the night');
  }

  /// Play pressed while the sleep timer was quieting the song: carry on at
  /// full volume.
  void _wake() {
    if (!_sleepFading) return;
    _sleepFade++;
    _sleepFading = false;
    unawaited(_player.setVolume(_level(_deck)));
  }

  /// Load the song at [index] on the spare deck, ready to play.
  Future<void> _prepare(int index) async {
    final track = _queue[index];
    final deck = _spare;
    final ready = _ready = _Ready(index, track, deck);
    _triedReady = track;
    try {
      final video = await _videoOf(track);
      if (_ready != ready) return;
      final way = _Way(video ?? track, 0);
      final stream = await _resolve(way.track, 0);
      if (_ready != ready) return;
      await deck.player.setVolume(0);
      if (_ready != ready) return;
      final source = _source(deck, way, stream);
      ready.hasSource = true;
      await deck.player.setAudioSource(source).timeout(const Duration(seconds: 15));
      if (_ready != ready) return;
      await _loaded(deck);
      if (_ready != ready) return;
      deck.failedStarts = 0;
      ready
        ..label = stream.label
        ..video = video == null ? null : trackId(video)
        ..loaded = true;
    } on PlayerInterruptedException {
      // dropped meanwhile
    } catch (error) {
      if (_ready != ready) return;
      // It gets the usual tries when its turn comes.
      problemLog.warn('getting ${_describe(track)} ready: ${errorText(error)}');
      if (ready.hasSource && error is PlayerException) _dropCached(deck);
      _dropReady();
      _triedReady = track;
      await _restart(deck, error);
    }
  }

  /// Forget the song readied on the spare deck (the queue changed).
  void _dropReady() {
    final ready = _ready;
    _ready = null;
    _triedReady = null;
    if (ready != null && ready.deck != _deck && ready.deck != _fadingOut) unawaited(ready.deck.player.stop());
  }

  /// Whether the song readied is still the next one.
  void _checkReady() {
    final ready = _ready;
    if (ready == null) return;
    final next = _nextIndex();
    if (next != ready.index || !identical(_queue[next!], ready.track)) _dropReady();
  }

  /// Where the queue goes after this song on its own, or null.
  int? _nextIndex() {
    if (_index < 0 || _repeat == AudioServiceRepeatMode.one) return null;
    if (_index + 1 < _queue.length) return _index + 1;
    return _repeat == AudioServiceRepeatMode.all && _queue.length > 1 ? 0 : null;
  }

  /// The next [count] songs to play.
  List<Json> _upcoming(int count) {
    if (_index < 0 || _repeat == AudioServiceRepeatMode.one) return const [];
    final out = <Json>[];
    for (var i = 1; i <= count && i < _queue.length; i++) {
      var at = _index + i;
      if (at >= _queue.length) {
        if (_repeat != AudioServiceRepeatMode.all) break;
        at -= _queue.length;
      }
      out.add(_queue[at]);
    }
    return out;
  }

  /// The song just played (or skipped) goes into the history.
  void _listened({bool keepLoaded = false}) {
    final track = _heardTrack;
    final heard = _heard.inSeconds;
    final length = _heardLength;
    if (!keepLoaded) _heardTrack = null;
    _heard = Duration.zero;
    if (track != null && heard > 0) {
      onPlayed?.call(track, heard, length);
      _keepOffline(track, heard, length);
    }
  }

  /// A song played to the end is kept on this device, so it plays with no
  /// internet next time; one skipped isn't. Quiet about it: one line a song
  /// would be noise, and the Offline page shows what is kept.
  void _keepOffline(Json track, int heard, int? length) {
    final kept = offline;
    if (kept == null || !keepListened) return;
    if (!fullyPlayed({'heard': heard, 'length': length ?? 0})) return;
    final key = _streamKey(track);
    if (kept.has(key)) return;
    // The player's own resolve, so a link already found is used again.
    unawaited(kept.save(track, () => _resolve(track, 0)));
  }

  /// Keep [track] on this device now (the song menu's and the Offline page's
  /// button), whether or not it has been played. Whether it is kept.
  Future<bool> keepOffline(Json track) async {
    final kept = offline;
    if (kept == null) return false;
    return kept.save(track, () => _resolve(track, 0));
  }

  /// Log why [way] failed, and keep the first reason to tell the person.
  Future<void> _noteFailure(Json track, _Way way, Object error, StackTrace stack, ResolvedStream? stream) async {
    int? status;
    // The player says little about why; the stream's server says more.
    if (stream != null && error is! SourceException) {
      status = await streamStatus(stream).then<int?>((s) => s).catchError((Object _) => null);
    }
    final reason = playReason(error, status: status);
    _firstReason ??= reason;
    final where = stream == null ? 'finding the stream' : 'playing ${stream.uri.host} (${status ?? 'no answer'})';
    problemLog.error('${_describe(track)}, ${way.describe}, $where: $reason', error,
        error is SourceException || error is PlayerException || error is TimeoutException ? null : stack);
  }

  String _streamKey(Json track) => trackKey(track);

  Future<ResolvedStream> _resolve(Json track, int attempt) async {
    final key = _streamKey(track);
    // A song kept on this device plays from its file: no link to find, so it
    // works with no internet at all.
    if (attempt == 0 && !_bypassSaved.contains(key)) {
      final kept = await offline?.localStream(key);
      if (kept != null) return kept;
    }
    final known = _streams[key];
    // A downloaded song doesn't need a fresh link.
    if (attempt == 0 && known != null && (known.fresh || cache?.file(key) != null)) return known;
    final stream = await streamFor(track, attempt: attempt).timeout(const Duration(seconds: 12));
    _streams[key] = stream;
    return stream;
  }

  /// The rhythm of [track], the song playing: from its file kept on this
  /// device or downloaded ahead, else downloaded now (unless saving data).
  /// When it plays as the same song from another site, that one's (known
  /// once it has loaded).
  Future<Rhythm?> rhythmOf(Json track) async {
    final finder = rhythms;
    if (finder == null) return null;
    final own = _streamKey(track);
    final key = identical(track, current.value) && !_loading ? _deck.source ?? own : own;
    return finder.of(key, () async {
      final kept = await offline?.localStream(key);
      if (kept != null) return File(kept.uri.toFilePath());
      final songs = cache;
      if (songs == null) return null;
      final cached = songs.file(key);
      if (cached != null || !cacheAhead) return cached;
      final known = _streams[key];
      final stream = known != null && known.fresh ? known : key == own ? await _resolve(track, 0) : null;
      if (stream == null) return null;
      if (identical(track, current.value)) await _leadFirst();
      return songs.fetch(key, stream);
    });
  }

  /// Before the song playing is downloaded beside its own stream (for its
  /// rhythm): the player well ahead of it first, so the two don't share a
  /// slow connection while the song has little in hand, and it stutters.
  /// 15 seconds at most.
  Future<void> _leadFirst() async {
    for (var i = 0; i < 60; i++) {
      final player = _player, end = player.duration;
      final lead = player.bufferedPosition - player.position;
      if (player.processingState == ProcessingState.ready &&
          (lead >= const Duration(seconds: 20) || (end != null && player.bufferedPosition >= end))) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }

  /// Find the next two songs' streams while this one plays, and download
  /// them (one at a time) unless saving data.
  Future<void> _prefetch() async {
    final generation = _generation;
    for (final song in _upcoming(2)) {
      if (generation != _generation) return;
      final next = await _videoOf(song) ?? song;
      if (generation != _generation) return;
      final key = _streamKey(next);
      try {
        final stream = await _resolve(next, 0);
        if (generation != _generation) return;
        final local = stream.uri.scheme == 'file'
            ? File(stream.uri.toFilePath())
            : cacheAhead ? await cache?.fetch(key, stream) : cache?.file(key);
        if (generation == _generation && Platform.isAndroid && _balance && local != null && stream.loudnessDb == null) {
          // Only analyse files already on the device. Never delay a skip for a decode.
          unawaited(rhythms?.of(key, () async => local));
        }
      } catch (error) {
        // it gets another go when it plays
        problemLog.warn('prefetch ${_describe(next)}: ${errorText(error)}');
      }
    }
  }

  Future<void> _skipBroken(Json track, int generation) async {
    // Count offline retries too, in case the output fails for every song.
    _failures++;
    if (_failures < 5) {
      final recovered = await recoverQueue(
        current: () => generation == _generation,
        online: online,
        playKept: () => _playKept(track),
        extend: _extendRadio,
      );
      if (recovered || generation != _generation) return;
    }
    final reason = _firstReason ?? "it wouldn't load";
    final next = _index + 1 < _queue.length ? _index + 1 : (_repeat == AudioServiceRepeatMode.all ? 0 : null);
    final stopping = _failures >= 5 || _queue.length <= 1 || next == null;
    if (_failures >= 5) {
      messages.add("Stopped: $_failures songs in a row wouldn't play (the last because $reason). "
          'Settings > Problem log has the details');
    } else {
      messages.add("Couldn't play ${trackTitle(track)}: $reason.${stopping ? '' : ' Playing the next song.'}");
    }
    problemLog.warn('skipped ${_describe(track)}: $reason');
    if (stopping) {
      _failures = 0;
      _playIntent = false;
      await _player.stop();
      _broadcast(_player.playbackEvent);
      return;
    }
    await _playAt(next, autoplay: _playIntent);
  }

  /// No internet: carry on with the songs kept on this device, the next of
  /// them in the queue if there is one, else all of them shuffled. Whether
  /// there was one to play.
  Future<bool> _playKept(Json failed) async {
    final kept = offline;
    if (kept == null || kept.count == 0) return false;
    problemLog.warn('no internet at ${_describe(failed)}: playing the songs kept on this device');
    for (var i = _index + 1; i < _queue.length; i++) {
      final key = _streamKey(_queue[i]);
      if (!_bypassSaved.contains(key) && kept.has(key)) {
        messages.add('No internet: playing the next song kept on this device');
        await _playAt(i, autoplay: _playIntent);
        return true;
      }
    }
    final songs = [
      for (final entry in kept.songs)
        if (!_bypassSaved.contains(entry.key) && entry.key != _streamKey(failed)) entry.track,
    ];
    if (songs.isEmpty) return false;
    messages.add('No internet: playing the ${plural(songs.length, 'song')} kept on this device');
    await _replaceQueue(songs, shuffled: true, fallback: true);
    return true;
  }

  void _deckFailed(_Deck deck, Object error) {
    if (deck == _deck) return _failed(error);
    final ready = _ready;
    if (ready != null && ready.deck == deck) {
      problemLog.warn('getting ${_describe(ready.track)} ready: ${errorText(error)}');
      if (ready.hasSource && error is PlayerException) _dropCached(deck);
      _dropReady();
      _triedReady = ready.track;
    }
    // (A song fading out that breaks just stops sooner.)
  }

  /// A stream that stopped working part way: try the next way from where it
  /// got to (or, for a download, stream the same way).
  void _failed(Object error) {
    if (cast.handedOff) return;
    if (_loading || _index < 0 || _index >= _queue.length) return;
    final track = _queue[_index];
    final at = _player.position;
    final way = _way < _ways.length ? _ways[_way] : _Way(track, 0);
    problemLog.error('${_describe(track)}, ${way.describe}, stopped at ${at.inSeconds}s', error);
    if (!_dropCached(_deck)) {
      _streams.remove(_streamKey(way.track));
      _firstReason ??= playReason(error);
      _way++;
    }
    unawaited(_playAt(_index, from: at));
  }

  static String _describe(Json track) => '"${trackTitle(track)}" (${trackSite(track)} ${trackId(track)})';

  Future<void> _completed() async {
    if (_loading || cast.handedOff) return;
    // The song ran to its end: an end-of-song sleep timer stops here (even
    // with repeat-one, which would otherwise start it again).
    sleep.songEnded();
    if (sleep.due) return _sleepNow();
    if (_repeat == AudioServiceRepeatMode.one) {
      _listened();
      _showSong(_queue[_index], quality.value);
      await _player.seek(Duration.zero);
      await _player.play();
      return;
    }
    final next = _nextIndex();
    if (next != null) {
      await _playAt(next);
    } else {
      _listened();
      _playIntent = false;
      await _player.pause();
      await _player.seek(Duration.zero);
    }
  }

  // ---------------------------------------------------------------- radio

  /// Play songs like [track] after it, without end: from now if it's the
  /// song playing, else starting with it.
  Future<void> startRadio(Json track) async {
    final playingIt = _index >= 0 && _index < _queue.length && trackId(_queue[_index]) == trackId(track);
    if (!playingIt) {
      await playTracks([track]);
    } else {
      _queue.removeRange(_index + 1, _queue.length);
      _unshuffled = null;
      _shuffle = false;
      _publishQueue();
    }
    if (_index < 0) return; // it couldn't play
    _radioStopped = false;
    radio.add(_queue[_index]);
    messages.add('Radio: songs like ${trackTitle(track)}');
    await _extendRadio();
  }

  /// Turn the radio off: the songs it queued that haven't played go.
  void stopRadio() {
    radio.add(null);
    _radioStopped = true;
    if (_index < 0) return;
    final upcoming = _queue.sublist(_index + 1);
    final kept = upcoming.where((t) => t['_radio'] != true).toList();
    if (kept.length == upcoming.length) return;
    _queue
      ..removeRange(_index + 1, _queue.length)
      ..addAll(kept);
    _unshuffled?.removeWhere((t) => t['_radio'] == true && !_queue.contains(t));
    _publishQueue();
  }

  /// More songs from the radio when two or fewer are left: the radio's own,
  /// or (with auto radio) one of the song playing.
  Future<void> _extendRadio() async {
    final source = radioSongs;
    if (source == null || _index < 0 || _repeat != AudioServiceRepeatMode.none) return;
    if (_queue.length - _index - 1 > 2) return;
    var station = radio.value;
    if (station == null) {
      if (!autoRadio || _radioStopped) return;
      station = _queue[_index];
      radio.add(station);
    }
    if (identical(_extendingFor, station)) return;
    _extendingFor = station;
    try {
      final songs = await source(station, List.of(_queue));
      if (!identical(radio.value, station) || songs.isEmpty) return;
      final added = [for (final song in songs) <String, dynamic>{...song, '_radio': true}];
      _queue.addAll(added);
      _unshuffled?.addAll(added);
      _publishQueue();
      problemLog.info('radio of ${_describe(station)}: ${added.length} songs');
    } catch (error) {
      problemLog.warn('radio of ${_describe(station)}: ${errorText(error)}');
    } finally {
      if (identical(_extendingFor, station)) _extendingFor = null;
    }
  }

  // ---------------------------------------------------------------- controls

  @override
  Future<void> play() async {
    if (cast.handedOff) {
      if (cast.paused) await cast.toggle();
      return;
    }
    unawaited(cast.stop());
    _wake();
    _playIntent = true;
    if (_loading) return;
    if (_index < 0 && _queue.isNotEmpty) return _playAt(0);
    if (_resumeNeedsReload && _index >= 0) return _playAt(_index);
    if (_player.processingState == ProcessingState.idle && _index >= 0) {
      return _playAt(_index, from: _player.position);
    }
    await _player.play();
  }

  @override
  Future<void> pause() async {
    if (!cast.handedOff) unawaited(cast.stop());
    if (cast.handedOff) {
      if (!cast.paused) await cast.toggle();
      return;
    }
    await pauseForCast();
  }

  Future<void> pauseForCast() async {
    _playIntent = false;
    _endFade();
    await _player.pause();
  }

  Future<void> togglePlay() => cast.handedOff ? cast.toggle() : _player.playing || _playIntent ? pause() : play();

  @override
  Future<void> stop() async {
    unawaited(cast.stop());
    if (_decks.isNotEmpty) _deck.castTrack = null;
    _playIntent = false;
    _generation++;
    _endFade();
    _dropReady();
    _listened();
    await _player.stop();
    _loading = false;
    loading.add(false);
    _broadcast(_player.playbackEvent);
  }

  @override
  Future<void> seek(Duration position) async {
    if (cast.handedOff) return cast.seek(position);
    _endFade();
    await _player.seek(position);
  }

  @override
  Future<void> skipToNext() async {
    if (cast.handedOff && cast.continuous) return cast.advance();
    if (_index + 1 < _queue.length) {
      await _playAt(_index + 1);
    } else if (_repeat == AudioServiceRepeatMode.all && _queue.isNotEmpty) {
      await _playAt(0);
    }
  }

  @override
  Future<void> skipToPrevious() async {
    if (cast.handedOff && cast.continuous) return cast.advance(direction:-1);
    if (_player.position > const Duration(seconds: 4) || _index <= 0) {
      await seek(Duration.zero);
      return;
    }
    await _playAt(_index - 1);
  }

  @override
  Future<void> skipToQueueItem(int index) => _playAt(index);

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    _repeat = repeatMode == AudioServiceRepeatMode.group ? AudioServiceRepeatMode.all : repeatMode;
    _checkReady();
    _broadcast(_player.playbackEvent);
    unawaited(_extendRadio());
  }

  /// none → all → one → none.
  Future<void> cycleRepeat() => setRepeatMode(switch (_repeat) {
        AudioServiceRepeatMode.none => AudioServiceRepeatMode.all,
        AudioServiceRepeatMode.all => AudioServiceRepeatMode.one,
        _ => AudioServiceRepeatMode.none,
      });

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    final on = shuffleMode != AudioServiceShuffleMode.none;
    if (on == _shuffle || _queue.isEmpty) {
      _shuffle = on;
      _broadcast(_player.playbackEvent);
      return;
    }
    final playing = _index >= 0 && _index < _queue.length ? _queue[_index] : null;
    if (on) {
      _unshuffled = List.of(_queue);
      final upcoming = _queue.sublist(_index + 1)..shuffle(_random);
      _queue
        ..removeRange(_index + 1, _queue.length)
        ..addAll(upcoming);
    } else if (_unshuffled != null) {
      _queue
        ..clear()
        ..addAll(_unshuffled!);
      _unshuffled = null;
      _index = playing == null ? 0 : max(0, _queue.indexOf(playing));
    }
    _shuffle = on;
    _publishQueue();
  }

  Future<void> toggleShuffle() =>
      setShuffleMode(_shuffle ? AudioServiceShuffleMode.none : AudioServiceShuffleMode.all);

  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0.0, 1.0);
    _volumes.add(_volume);
    // A fade in progress takes the new volume at its next step.
    if (_fadingOut == null && !_sleepFading && !_loading) await _player.setVolume(_level(_deck));
  }

  // ---------------------------------------------------------------- sound

  /// Play with [next]'s equaliser, tone, balance and speed. [live] is for a
  /// control being dragged: on the desktop only the filters that moved
  /// change, without rebuilding the chain; set it again (not live) when the
  /// control is let go, so the next song gets it too.
  Future<void> setSound(Sound next, {bool live = false}) async {
    final before = _sound;
    _sound = next;
    for (final deck in _decks) {
      if (next.speed != deck.player.speed) await deck.player.setSpeed(next.speed);
    }
    if (Platform.isAndroid) {
      // Each deck's equaliser is there once it has played a song (_loaded),
      // unless the phone's wouldn't start (_restart).
      for (final deck in _decks.where((d) => d.loaded && d.equalizer != null)) {
        await _phoneSound(deck);
      }
      return;
    }
    if (live && before.on && next.on) {
      for (final command in next.movesFrom(before)) {
        await JustAudioMediaKit.command(command);
      }
    } else {
      await JustAudioMediaKit.setAudioFilters(next.graph);
    }
  }

  /// The sound on [deck]'s phone equaliser. Always the latest settings.
  Future<void> _phoneSound(_Deck deck) async {
    final equalizer = deck.equalizer!, loudness = deck.loudness!;
    final parameters = await equalizer.parameters;
    final s = _sound;
    final (gains, boost) =
        s.phone([for (final b in parameters.bands) b.centerFrequency], parameters.minDecibels, parameters.maxDecibels);
    for (var i = 0; i < gains.length; i++) {
      if (parameters.bands[i].gain != gains[i]) await parameters.bands[i].setGain(gains[i]);
    }
    if (loudness.targetGain != boost) await loudness.setTargetGain(boost);
    if (equalizer.enabled != s.on) await equalizer.setEnabled(s.on);
    if (loudness.enabled != boost > 0) await loudness.setEnabled(boost > 0);
    final session = deck.player.androidAudioSessionId;
    if (session != null) {
      await androidSurround(session, s.on ? s.surround : 0, _decks.map((d) => d.player.androidAudioSessionId).nonNulls);
    }
  }

  @override
  Future<void> onTaskRemoved() => stop();

  // ---------------------------------------------------------------- state

  void _broadcast(PlaybackEvent event) {
    final playing = cast.handedOff ? cast.playing : _player.playing || _playIntent;
    unawaited(androidKeepAwake(playing));
    final was = playbackState.value;
    final state = was.copyWith(
      controls: [
        MediaControl.skipToPrevious,
        if (playing) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
        MediaControl.stop,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward,
        MediaAction.skipToQueueItem,
        MediaAction.setRepeatMode,
        MediaAction.setShuffleMode,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: cast.handedOff
          ? cast.buffering ? AudioProcessingState.buffering : AudioProcessingState.ready
          : _loading
          ? AudioProcessingState.loading
          : switch (event.processingState) {
              ProcessingState.idle => AudioProcessingState.idle,
              ProcessingState.loading => AudioProcessingState.loading,
              ProcessingState.buffering => AudioProcessingState.buffering,
              ProcessingState.ready => AudioProcessingState.ready,
              ProcessingState.completed => AudioProcessingState.completed,
            },
      playing: playing,
      updatePosition: position,
      bufferedPosition: cast.handedOff ? position : _player.bufferedPosition,
      speed: cast.handedOff ? 1.0 : _player.speed,
      queueIndex: _index < 0 ? null : _index,
      repeatMode: _repeat,
      shuffleMode: _shuffle ? AudioServiceShuffleMode.all : AudioServiceShuffleMode.none,
    );
    // Only news goes on: each state is a call into the system's media
    // controls (on Windows, on the window's own thread), and one that only
    // moves the position as it was going is none.
    if (state.playing == was.playing &&
        state.processingState == was.processingState &&
        state.speed == was.speed &&
        state.queueIndex == was.queueIndex &&
        state.repeatMode == was.repeatMode &&
        state.shuffleMode == was.shuffleMode &&
        (state.updatePosition - was.position).abs() < const Duration(seconds: 1)) {
      return;
    }
    playbackState.add(state);
  }

  /// A queue mix: songs from these playlists' tracks, one upload per song.
  static List<Json> uniqueSongs(Iterable<Json> tracks) {
    final seen = <String>{};
    final out = <Json>[];
    for (final t in tracks) {
      if (asString(t['kind']) == 'trailer') continue;
      final key = songKey(t);
      if (key != '|' && !seen.add(key)) continue;
      if (key == '|' && !seen.add(trackId(t))) continue;
      out.add(t);
    }
    return out;
  }
}

/// One way to play a song: [track] (the song, or the same song on another
/// site) asked for its stream the [attempt]th way.
class _Way {
  const _Way(this.track, this.attempt);
  final Json track;
  final int attempt;

  String get describe => '${track['video'] == true ? 'its video' : trackSite(track)} way ${attempt + 1}';
}

/// One of the two players, with the phone's equaliser, loudness enhancer and
/// virtualizer (android_surround.dart) that carry the sound settings on
/// Android (the desktop's libmpv gets them as audio filters instead).
class _Deck {
  Directory? castFolder;
  Json? castTrack;
  ResolvedStream? castMedia;
  _Deck() {
    build(effects: Platform.isAndroid);
  }

  AndroidEqualizer? equalizer;
  AndroidLoudnessEnhancer? loudness;
  late AudioPlayer player;

  /// The handler following the player (PaattuAudioHandler._watch).
  List<StreamSubscription<Object?>> watching = const [];

  /// Whether it has played a song (the phone's equaliser is there after the first).
  bool loaded = false;
  double gain = 1;
  double? loudnessDb;

  /// Starts of the player that failed in a row (PaattuAudioHandler._restart).
  int failedStarts = 0;

  /// A new player, with the phone's equaliser and loudness enhancer or without.
  void build({required bool effects}) {
    final equalizer = this.equalizer = effects ? AndroidEqualizer() : null;
    final loudness = this.loudness = effects ? AndroidLoudnessEnhancer() : null;
    player = AudioPlayer(
      useProxyForRequestHeaders: false,
      audioPipeline: equalizer == null || loudness == null
          ? null
          : AudioPipeline(androidAudioEffects: [equalizer, loudness]),
    );
    loaded = false;
  }

  /// The download it plays (its cache key), if it plays one.
  String? cached;

  /// The song kept on this device that it plays (its offline key), if it plays one.
  String? saved;

  /// The song it plays (its key: the one picked, or the same song elsewhere).
  String? source;
}

/// The song at [index] in the queue, loading (then [loaded]) on [deck].
class _Ready {
  _Ready(this.index, this.track, this.deck);
  final int index;
  final Json track;
  final _Deck deck;
  bool loaded = false;
  bool hasSource = false;
  String label = '';

  /// The video whose sound it plays (video mode), or null.
  String? video;
}
