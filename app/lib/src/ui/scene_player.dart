part of 'now_playing.dart';

/// The foreground and its soft, full-bleed reflection always come from the
/// playing song. The enclosing SongVideoHost owns the sole silent decoder.
class ScenePlayer extends StatefulWidget {
  const ScenePlayer({super.key, required this.app, required this.track});
  final AppState app;
  final Json track;

  @override
  State<ScenePlayer> createState() => _ScenePlayerState();
}

class _ScenePlayerState extends State<ScenePlayer> with SingleTickerProviderStateMixin {
  late final _breath = AnimationController(vsync: this, duration: const Duration(seconds: 18));
  bool _immersive = false;

  @override
  void dispose() {
    _breath.dispose();
    super.dispose();
  }

  void _toggle() => setState(() => _immersive = !_immersive);

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final track = widget.track;
    final settings = app.settings;
    final theme = Theme.of(context);
    final palette = theme.colorScheme;
    final video = settings.videoMode;
    final motion = !MediaQuery.disableAnimationsOf(context);
    final playing = app.player.playing;
    if (playing && motion && !_breath.isAnimating) {
      _breath.repeat(reverse: true);
    } else if ((!motion || !playing) && _breath.isAnimating) {
      _breath.stop();
    }
    // Use the cover palette, lifting dark accents for white-on-dark playback
    // controls and keeping a sufficiently deep ink for the play symbol.
    final base = HSLColor.fromColor(palette.primary);
    final accent = base.withLightness(base.lightness.clamp(.74, .86)).toColor();
    final ink = Color.lerp(const Color(0xff090b11), palette.primary, .14)!;
    final colors = ColorScheme.dark(
      primary: accent,
      onPrimary: ink,
      secondary: palette.secondary,
      surface: ink,
      onSurface: Colors.white,
      onSurfaceVariant: Colors.white70,
    );
    final header = Row(
      children: [
        IconButton(
          tooltip: 'Close',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 31),
        ),
        Expanded(
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: _ModeSwitch(video: video, onChanged: (enabled) => settings.videoMode = enabled),
            ),
          ),
        ),
        CastButton(app.player),
        IconButton(
          tooltip: 'More',
          icon: const Icon(Icons.more_horiz_rounded),
          onPressed: () => showTrackMenu(context, track),
        ),
      ],
    );
    return Theme(
      data: theme.copyWith(
        colorScheme: colors,
        bottomSheetTheme: theme.bottomSheetTheme.copyWith(
          backgroundColor: ink,
          modalBackgroundColor: ink,
          dragHandleColor: Colors.white54,
        ),
        popupMenuTheme: theme.popupMenuTheme.copyWith(color: ink),
        textTheme: theme.textTheme.apply(bodyColor: Colors.white, displayColor: Colors.white),
        iconTheme: const IconThemeData(color: Colors.white),
        iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(foregroundColor: Colors.white)),
        sliderTheme: theme.sliderTheme.copyWith(
          trackShape: const RoundedRectSliderTrackShape(),
          activeTrackColor: accent,
          thumbColor: Colors.white,
          inactiveTrackColor: Colors.white24,
          trackHeight: 2,
        ),
      ),
      child: PopScope(
        canPop: !_immersive,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && _immersive) _toggle();
        },
        child: Scaffold(
          backgroundColor: ink,
          body: LayoutBuilder(
            builder: (context, bounds) {
              final side = bounds.maxWidth > bounds.maxHeight && bounds.maxWidth >= 620;
              final compact = side ? bounds.maxHeight < 460 : bounds.maxHeight < 730 || bounds.maxWidth < 360;
              final panel = _SceneControls(app: app, track: track, compact: compact, hide: _toggle);
              final duration = motion ? const Duration(milliseconds: 580) : Duration.zero;
              final coverKey = ValueKey((trackKey(track), trackArt(track, large: true)));
              final art = trackArt(track, large: true);
              final fallback = trackArtFallback(track);
              Widget image(String? uri, Widget Function() otherwise) => uri == null || uri.isEmpty
                  ? otherwise()
                  : Image.network(
                      uri,
                      fit: BoxFit.cover,
                      excludeFromSemantics: true,
                      errorBuilder: (_, _, _) => otherwise(),
                    );
              final softArt = RepaintBoundary(
                key: coverKey,
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 25, sigmaY: 25, tileMode: TileMode.clamp),
                  child: image(art, () => image(fallback, () => const SizedBox.expand())),
                ),
              );
              final backdrop = AnimatedSwitcher(
                duration: duration,
                layoutBuilder: (current, past) => Stack(fit: StackFit.expand, children: [...past, ?current]),
                child: softArt,
              );
              final sleeve = AnimatedSwitcher(
                duration: duration,
                layoutBuilder: (current, past) => Stack(fit: StackFit.expand, children: [...past, ?current]),
                child: RepaintBoundary(
                  key: coverKey,
                  child: art == null
                      ? _SongLettering(track: track, accent: accent, ink: ink)
                      : !video && settings.coverDepth && motion
                          ? DepthCover(track: track, playing: playing, radius: 22)
                          : TrackCover(track, size: null, large: true, radius: video ? 0 : 22),
                ),
              );
              final stage = LayoutBuilder(
                builder: (context, box) {
                  final words = settings.lyricsShown;
                  final lyricHeight = words
                      ? min(box.maxHeight * .49, min(199.0, max(125.0, box.maxHeight * .34)))
                      : 0.0;
                  final fullVideo = video && _immersive && side;
                  final available = fullVideo
                      ? box.maxHeight
                      : max(0.0, box.maxHeight - lyricHeight + (words ? 9 : 0));
                  final ratio = video ? 16 / 9 : 1.0;
                  final width = min(
                    box.maxWidth *
                        (_immersive
                            ? 1
                            : video
                            ? .97
                            : .85),
                    available * ratio,
                  );
                  final screen = ClipRRect(
                    borderRadius: BorderRadius.circular(video ? 16 : 22),
                    child: DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(video ? 16 : 22),
                        border: Border.all(color: Colors.white24, width: .9),
                      ),
                      child: video
                          ? SongVideoCard(cover: sleeve)
                          : motion && !settings.coverDepth && art != null
                          ? AnimatedBuilder(
                              animation: _breath,
                              child: sleeve,
                              builder: (_, child) => Transform.scale(
                                scale: 1 + .035 * Curves.easeInOut.transform(_breath.value),
                                child: child,
                              ),
                            )
                          : sleeve,
                    ),
                  );
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      Semantics(
                        button: true,
                        label: _immersive ? 'Show controls' : 'Hide controls',
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _toggle,
                          child: Align(
                            alignment: Alignment.topCenter,
                            child: SizedBox(
                              height: available,
                              child: Center(
                                child: SizedBox(
                                  width: width,
                                  height: width / ratio,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(22),
                                      boxShadow: [
                                        BoxShadow(color: accent.withValues(alpha: .17), blurRadius: 45),
                                        const BoxShadow(
                                          color: Colors.black45,
                                          offset: Offset(0, 14),
                                          blurRadius: 24,
                                        ),
                                      ],
                                    ),
                                    child: screen,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (fullVideo && words)
                        const IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [Colors.transparent, Color(0xd9000000)],
                                stops: [.39, .91],
                              ),
                            ),
                          ),
                        ),
                      if (words)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: lyricHeight,
                          child: CoverLyrics(app: app, track: track),
                        ),
                    ],
                  );
                },
              );
              final left = Column(
                children: [
                  if (!_immersive)
                    Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4), child: header),
                  Expanded(child: stage),
                ],
              );
              return Stack(
                fit: StackFit.expand,
                children: [
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          Color.lerp(ink, palette.primary, .62)!,
                          ink,
                          Color.lerp(ink, palette.secondary, .4)!,
                        ],
                      ),
                    ),
                  ),
                  AnimatedBuilder(
                    animation: _breath,
                    child: backdrop,
                    builder: (_, child) => Transform.scale(
                      scale: motion ? 1.07 + .085 * Curves.easeInOut.transform(_breath.value) : 1,
                      child: child,
                    ),
                  ),
                  if (!video && settings.videoBackground) SongVideo(blur: settings.videoBlur * (side ? 1.2 : .4)),
                  // Keep words readable even over a bright, rapidly changing film.
                  // A bright cover needs proportionally more shade at the baseline.
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withValues(alpha: .55),
                          ink.withValues(alpha: .24),
                          ink.withValues(
                            alpha: settings.lyricsShown ? .77 + .14 * palette.primary.computeLuminance() : .49,
                          ),
                          ink.withValues(alpha: .84),
                        ],
                        stops: side || _immersive ? const [0, .35, .72, 1] : const [0, .24, .48, 1],
                      ),
                    ),
                  ),
                  SafeArea(
                    child: side
                        ? Row(
                            children: [
                              Expanded(child: left),
                              if (!_immersive)
                                SingleChildScrollView(
                                  child: SizedBox(
                                    width: (bounds.maxWidth * .45).clamp(292.0, 460.0),
                                    child: Padding(padding: const EdgeInsets.all(9), child: panel),
                                  ),
                                ),
                            ],
                          )
                        : Column(
                            children: [
                              Expanded(child: left),
                              if (!_immersive)
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxHeight: bounds.maxHeight * (compact ? .52 : .44),
                                    maxWidth: 540,
                                  ),
                                  child: SingleChildScrollView(
                                    child: Padding(
                                      padding: EdgeInsets.fromLTRB(compact ? 8 : 14, 4, compact ? 8 : 14, 12),
                                      child: panel,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                  ),
                  if (_immersive)
                    SafeArea(
                      child: Align(
                        alignment: Alignment.topRight,
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: IconButton(
                            tooltip: 'Show controls',
                            onPressed: _toggle,
                            icon: const Icon(Icons.fullscreen_exit_rounded),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// For local files with no artwork, let the song's own title fill the sleeve.
class _SongLettering extends StatelessWidget {
  const _SongLettering({required this.track, required this.accent, required this.ink});
  final Json track;
  final Color accent;
  final Color ink;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: DecoratedBox(
      decoration: BoxDecoration(gradient: LinearGradient(
        begin: Alignment.topLeft, end: Alignment.bottomRight,
        colors: [Color.lerp(ink, accent, .32)!, ink],
      )),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: FittedBox(
          fit: BoxFit.contain,
          child: SizedBox(width: 240, child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.graphic_eq_rounded, size: 34, color: accent),
              const SizedBox(height: 12),
              Text(trackTitle(track), maxLines: 4, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 38, height: 1.1, color: Colors.white)),
              const SizedBox(height: 10),
              Text(trackSubtitle(track), maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 16, color: accent)),
            ],
          )),
        ),
      ),
    ),
  );
}

class _SceneControls extends StatelessWidget {
  const _SceneControls({required this.app, required this.track, required this.compact, required this.hide});
  final AppState app;
  final Json track;
  final bool compact;
  final VoidCallback hide;

  @override
  Widget build(BuildContext context) {
    final player = app.player;
    final theme = Theme.of(context);
    final size = compact ? 56.0 : 70.0;
    final loading = player.loading.value;
    final accent = theme.colorScheme.primary;
    final ink = theme.colorScheme.surface;
    final radius = BorderRadius.circular(compact ? 26 : 32);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: const [BoxShadow(color: Color(0x42000000), blurRadius: 25, offset: Offset(0, 12))],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: radius,
              border: Border.all(color: Colors.white.withValues(alpha: .18), width: .9),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [ink.withValues(alpha: .67), Color.lerp(ink, Colors.black, .26)!.withValues(alpha: .84)],
              ),
            ),
            padding: EdgeInsets.fromLTRB(
              compact ? 14 : 21,
              compact ? 12 : 20,
              compact ? 14 : 21,
              compact ? 4 : 10,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          StreamBuilder<String>(
                            stream: player.quality,
                            initialData: player.quality.value,
                            builder: (context, snap) => Text(
                              [
                                siteName(trackSite(track)),
                                if ((snap.data ?? '').isNotEmpty) snap.data!,
                              ].join('  ·  '),
                              style: TextStyle(
                                fontSize: compact ? 10 : 11,
                                letterSpacing: .3,
                                color: accent,
                                fontWeight: FontWeight.w500,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            trackTitle(track),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: compact ? 18 : 21,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -.45,
                            ),
                          ),
                          Text(
                            trackSubtitle(track),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: .78),
                              fontSize: compact ? 12 : 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                    FavouriteButton(track, size: compact ? 22 : 25),
                  ],
                ),
                SizedBox(height: compact ? 0 : 8),
                RepaintBoundary(
                  child: _SceneSeek(
                    key: ValueKey(trackKey(track)),
                    player: player,
                    track: track,
                    loading: loading,
                  ),
                ),
                if (!compact) const SizedBox(height: 4),
                StreamBuilder<PlaybackState>(
                  stream: player.playbackState,
                  initialData: player.playbackState.value,
                  builder: (context, snapshot) {
                    final shuffle = snapshot.data?.shuffleMode == AudioServiceShuffleMode.all;
                    final repeat = snapshot.data?.repeatMode ?? AudioServiceRepeatMode.none;
                    if (app.settings.controlPanel != ControlPanel.original) {
                      return TransportBar.live(app, compact, shuffle, repeat);
                    }
                    return FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          IconButton(
                            tooltip: shuffle ? 'Shuffle on' : 'Shuffle off',
                            icon: Icon(Icons.shuffle_rounded, color: shuffle ? accent : Colors.white70),
                            onPressed: player.toggleShuffle,
                          ),
                          IconButton(
                            tooltip: 'Previous',
                            iconSize: 36,
                            icon: const Icon(Icons.skip_previous_rounded),
                            onPressed: player.skipToPrevious,
                          ),
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: compact ? 6 : 12),
                            child: app.settings.playPulse != PlayPulse.original
                                ? SizedBox.square(dimension: size, child: FittedBox(child: _PulseKey(
                                    app.settings.playPulse, player.playing, loading, player.togglePlay)))
                                : DecoratedBox(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [Color.lerp(accent, Colors.white, .48)!, accent],
                                ),
                                border: Border.all(color: Colors.white38),
                                boxShadow: [
                                  BoxShadow(color: accent.withValues(alpha: .19), blurRadius: 22, spreadRadius: 2),
                                  const BoxShadow(color: Colors.black26, blurRadius: 8, offset: Offset(0, 4)),
                                ],
                              ),
                              child: SizedBox.square(
                                dimension: size,
                                child: IconButton(
                                  tooltip: player.playing ? 'Pause' : 'Play',
                                  iconSize: 38,
                                  onPressed: player.togglePlay,
                                  icon: loading
                                      ? SizedBox.square(
                                          dimension: 26,
                                          child: CircularProgressIndicator(strokeWidth: 2.5, color: ink),
                                        )
                                      : Icon(
                                          player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                          color: ink,
                                        ),
                                ),
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Next',
                            iconSize: 36,
                            icon: const Icon(Icons.skip_next_rounded),
                            onPressed: player.skipToNext,
                          ),
                          IconButton(
                            tooltip: switch (repeat) {
                              AudioServiceRepeatMode.none => 'Repeat off',
                              AudioServiceRepeatMode.one => 'Repeat this song',
                              _ => 'Repeat the queue',
                            },
                            icon: Icon(
                              repeat == AudioServiceRepeatMode.one ? Icons.repeat_one : Icons.repeat,
                              color: repeat == AudioServiceRepeatMode.none ? Colors.white70 : accent,
                            ),
                            onPressed: player.cycleRepeat,
                          ),
                        ],
                      ),
                    );
                  },
                ),

                SizedBox(height: compact ? 8 : 16),
                const Divider(color: Colors.white12, height: 1),
                if (!compact) const SizedBox(height: 4),
                IconButtonTheme(
                  data: IconButtonThemeData(
                    style: IconButton.styleFrom(
                      foregroundColor: Colors.white.withValues(alpha: .84),
                      iconSize: 21,
                    ),
                  ),
                  child: LayoutBuilder(
                    builder: (context, limits) => FittedBox(
                      fit: BoxFit.scaleDown,
                      child: SizedBox(
                        width: max(240.0, limits.maxWidth),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            IconButton(
                              tooltip: 'Hide controls',
                              icon: const Icon(Icons.fullscreen_rounded),
                              onPressed: hide,
                            ),
                            RadioButton(track: track),
                            IconButton(
                              tooltip: 'Sound',
                              icon: Icon(
                                Icons.equalizer,
                                color: app.settings.sound.on ? theme.colorScheme.primary : null,
                              ),
                              onPressed: () => openSound(context),
                            ),
                            const SleepTimerButton(),
                            IconButton(
                              tooltip: 'Queue',
                              icon: const Icon(Icons.queue_music_rounded),
                              onPressed: () =>
                                  Navigator.of(context)
                                      .push(MaterialPageRoute<void>(builder: (_) => const QueuePage())),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (Theme.of(context).platform != TargetPlatform.android &&
                    (MediaQuery.sizeOf(context).width < 640 ||
                        MediaQuery.orientationOf(context) == Orientation.portrait ||
                        MediaQuery.sizeOf(context).height >= 430))
                  _VolumeBar(app: app),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SceneSeek extends StatefulWidget {
  const _SceneSeek({super.key, required this.player, required this.track, required this.loading});
  final PaattuAudioHandler player;
  final Json track;
  final bool loading;

  @override
  State<_SceneSeek> createState() => _SceneSeekState();
}

class _SceneSeekState extends State<_SceneSeek> {
  late final _progress = Rx.combineLatest2(
    widget.player.positionStream,
    widget.player.durationStream,
    (p, d) => (p, d),
  );
  List<int>? _levels;
  double? _drag;

  @override
  void initState() {
    super.initState();
    if (!widget.loading) _load();
  }

  @override
  void didUpdateWidget(_SceneSeek oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.loading && !widget.loading) _load();
    if (widget.loading) _drag = null;
  }

  Future<void> _load() async {
    // Shares BeatDriver's in-flight decode, including its data-saver policy.
    final rhythm = await widget.player.rhythmOf(widget.track);
    if (mounted && rhythm != null) setState(() => _levels = rhythm.level);
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<(Duration, Duration?)>(
    stream: _progress,
    builder: (context, snapshot) {
      final (position, duration) = snapshot.data ?? (Duration.zero, null);
      final total = (duration ?? trackDuration(widget.track))?.inMilliseconds ?? 0;
      final fraction = _drag ?? (total > 0 ? (position.inMilliseconds / total).clamp(0.0, 1.0) : 0.0);
      final seconds = total * fraction / 1000;
      return Column(
        children: [
          SizedBox(
            height: 48,
            width: double.infinity,
            child: CustomPaint(
              painter: _SceneWaveform(_levels, fraction, Theme.of(context).colorScheme.primary),
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  padding: EdgeInsets.zero,
                  trackHeight: 0,
                  thumbShape: SliderComponentShape.noThumb,
                  overlayShape: SliderComponentShape.noOverlay,
                  activeTrackColor: Colors.transparent,
                  inactiveTrackColor: Colors.transparent,
                ),
                child: Slider(
                  value: fraction,
                  semanticFormatterCallback: (v) => formatTime(v * total / 1000),
                  onChanged: total <= 0 || widget.loading ? null : (v) => setState(() => _drag = v),
                  onChangeEnd: (v) {
                    widget.player.seek(Duration(milliseconds: (v * total).round()));
                    setState(() => _drag = null);
                  },
                ),
              ),
            ),
          ),
          DefaultTextStyle(
            style: const TextStyle(fontFamily: 'Poppins', fontSize: 12, color: Color(0xffe1e3eb)),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(formatTime(seconds)),
                Text(total > 0 ? '−${formatTime(total / 1000 - seconds)}' : '--:--'),
              ],
            ),
          ),
        ],
      );
    },
  );
}

class _SceneWaveform extends CustomPainter {
  const _SceneWaveform(this.levels, this.fraction, this.accent);
  final Color accent;
  final List<int>? levels;
  final double fraction;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.6;
    final n = max(1, (size.width / 5.5).floor());
    final samples = levels;
    final mid = size.height / 2;
    for (var i = 0; i < n; i++) {
      final t = (i + .5) / n;
      final x = size.width * t;
      var height = 1.5;
      if (samples != null && samples.isNotEmpty) {
        // Bounded sampling keeps repaint cost independent of the song's length.
        var sum = 0;
        for (var j = 0; j < 8; j++) {
          sum += samples[((i * 8 + j) * samples.length) ~/ (8 * n)];
        }
        height += (mid - 5) * pow(sum / 2040, 1.6);
      }
      paint.color = t <= fraction ? accent : Colors.white38;
      canvas.drawLine(Offset(x, mid - height), Offset(x, mid + height), paint);
    }
    final x = size.width * fraction;
    if (samples == null || samples.isEmpty) {
      canvas.drawCircle(Offset(x, mid), 8, paint..color = accent.withValues(alpha: .24));
      canvas.drawCircle(Offset(x, mid), 4, paint..color = Colors.white);
    } else {
      canvas.drawLine(Offset(x, 4), Offset(x, size.height - 4), paint..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(_SceneWaveform old) =>
      old.fraction != fraction || old.levels != levels || old.accent != accent;
}
