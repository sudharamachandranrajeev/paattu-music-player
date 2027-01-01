part of 'now_playing.dart';

/// A painted evening on the lake. The landscape stays still when the
/// transport ticks, and the scrubber follows the recording's actual levels.
class ScenePlayer extends StatelessWidget {
  const ScenePlayer({super.key, required this.app, required this.track});

  final AppState app;
  final Json track;
  static const _ink = Color(0xff222744);
  static const _rose = Color(0xffff9b9e);

  @override
  Widget build(BuildContext context) {
    final player = app.player;
    final theme = Theme.of(context);
    final colors = const ColorScheme.dark(
      surface: _ink,
      onSurface: Colors.white,
      primary: _rose,
      onPrimary: _ink,
      secondary: Color(0xfffcd4bf),
      onSurfaceVariant: Color(0xffc9cce5),
    );
    final header = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Close',
            icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 30),
            onPressed: () => Navigator.pop(context),
          ),
          Expanded(
            child: StreamBuilder<String>(
              stream: player.quality,
              initialData: player.quality.value,
              builder: (context, snap) => Text(
                [siteName(trackSite(track)), if ((snap.data ?? '').isNotEmpty) snap.data!].join('  ·  '),
                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w500),
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          IconButton(
            tooltip: 'More',
            icon: const Icon(Icons.more_horiz_rounded),
            onPressed: () => showTrackMenu(context, track),
          ),
        ],
      ),
    );
    final lyrics = app.settings.lyricsShown
        ? Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: CoverLyrics(app: app, track: track),
          )
        : const SizedBox.shrink();
    return Theme(
      data: theme.copyWith(
        colorScheme: colors,
        textTheme: theme.textTheme.apply(bodyColor: Colors.white, displayColor: Colors.white),
        iconTheme: const IconThemeData(color: Colors.white),
        iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(foregroundColor: Colors.white)),
      ),
      child: Scaffold(
        backgroundColor: _ink,
        body: LayoutBuilder(
          builder: (context, bounds) {
            final side = bounds.maxWidth > bounds.maxHeight && bounds.maxWidth >= 640;
            final controlsWidth = side ? min(478.0, bounds.maxWidth * .51) : min(bounds.maxWidth, 510.0);
            final artworkHeight = side
                ? bounds.maxHeight
                : min(bounds.maxHeight, max(bounds.maxHeight * .56, bounds.maxHeight - 220));
            final controls = SizedBox(
              width: controlsWidth,
              child: _SceneControls(app: app, track: track, compact: side && bounds.maxHeight < 430),
            );
            return Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: null,
                  right: side ? controlsWidth - 30 : 0,
                  height: artworkHeight,
                  child: RepaintBoundary(
                    child: CustomPaint(painter: _LakePainter(side: side)),
                  ),
                ),
                if (app.settings.lyricsShown)
                  const IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(gradient: LinearGradient(
                        begin: Alignment.topCenter, end: Alignment.bottomCenter,
                        colors: [Color(0x50222744), Color(0x98222744), Color(0x00222744)],
                        stops: [0, .16, .45],
                      )),
                    ),
                  ),
                SafeArea(
                  child: side
                      ? Row(
                          children: [
                            Expanded(
                              child: Column(
                                children: [
                                  header,
                                  Expanded(
                                    child: Align(alignment: Alignment.topCenter, child: lyrics),
                                  ),
                                ],
                              ),
                            ),
                            SingleChildScrollView(child: controls),
                          ],
                        )
                      : LayoutBuilder(
                          builder: (context, box) {
                            return SingleChildScrollView(
                              child: ConstrainedBox(
                                constraints: BoxConstraints(minHeight: box.maxHeight),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Column(
                                      children: [
                                        header,
                                        SizedBox(height: min(130.0, box.maxHeight * .15), child: lyrics),
                                      ],
                                    ),
                                    controls,
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _SceneControls extends StatelessWidget {
  const _SceneControls({required this.app, required this.track, required this.compact});

  final AppState app;
  final Json track;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final player = app.player;
    final theme = Theme.of(context);
    final size = compact ? 60.0 : 76.0;
    final loading = player.loading.value;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00222744), ScenePlayer._ink, ScenePlayer._ink],
          stops: [0, .26, 1],
        ),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(18, compact ? 8 : 26, 18, compact ? 4 : 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white30),
                    boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 12, offset: Offset(0, 5))],
                  ),
                  child: TrackCover(track, size: compact ? 44 : 52, radius: 11),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        trackTitle(track),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Colors.white, fontSize: compact ? 19 : 22, fontWeight: FontWeight.w700),
                      ),
                      Text(
                        trackSubtitle(track),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Color(0xffdbdcee), fontSize: 13),
                      ),
                    ],
                  ),
                ),
                FavouriteButton(track),
              ],
            ),
            SizedBox(height: compact ? 4 : 16),
            _SceneSeek(key: ValueKey(trackKey(track)), player: player, track: track, loading: loading),
            SizedBox(height: compact ? 4 : 14),
            StreamBuilder<PlaybackState>(
              stream: player.playbackState,
              initialData: player.playbackState.value,
              builder: (context, snapshot) {
                final shuffle = snapshot.data?.shuffleMode == AudioServiceShuffleMode.all;
                final repeat = snapshot.data?.repeatMode ?? AudioServiceRepeatMode.none;
                return FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      IconButton(
                        tooltip: shuffle ? 'Shuffle on' : 'Shuffle off',
                        icon: Icon(Icons.shuffle_rounded, color: shuffle ? ScenePlayer._rose : Colors.white70),
                        onPressed: player.toggleShuffle,
                      ),
                      IconButton(
                        tooltip: 'Previous',
                        iconSize: 36,
                        icon: const Icon(Icons.skip_previous_rounded),
                        onPressed: player.skipToPrevious,
                      ),
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 16),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: const LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [Color(0xffffb5aa), Color(0xffee647c)],
                            ),
                            border: Border.all(color: Colors.white38),
                            boxShadow: const [
                              BoxShadow(color: Color(0x79101531), blurRadius: 15, offset: Offset(5, 8)),
                              BoxShadow(color: Color(0x305d729b), blurRadius: 12, offset: Offset(-4, -4)),
                            ],
                          ),
                          child: SizedBox.square(
                            dimension: size,
                            child: IconButton(
                              tooltip: player.playing ? 'Pause' : 'Play',
                              iconSize: 38,
                              onPressed: player.togglePlay,
                              icon: loading
                                  ? const SizedBox.square(
                                      dimension: 26,
                                      child: CircularProgressIndicator(strokeWidth: 2.5, color: ScenePlayer._ink),
                                    )
                                  : Icon(
                                      player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                      color: ScenePlayer._ink,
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
                          color: repeat == AudioServiceRepeatMode.none ? Colors.white70 : ScenePlayer._rose,
                        ),
                        onPressed: player.cycleRepeat,
                      ),
                    ],
                  ),
                );
              },
            ),
            SizedBox(height: compact ? 6 : 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  tooltip: 'Video',
                  icon: const Icon(Icons.movie_outlined),
                  onPressed: () => app.settings.videoMode = true,
                ),
                RadioButton(track: track),
                IconButton(
                  tooltip: 'Sound',
                  icon: Icon(Icons.equalizer, color: app.settings.sound.on ? theme.colorScheme.primary : null),
                  onPressed: () => openSound(context),
                ),
                const SleepTimerButton(),
                IconButton(
                  tooltip: 'Queue',
                  icon: const Icon(Icons.queue_music_rounded),
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const QueuePage())),
                ),
              ],
            ),
            if (!Platform.isAndroid && !compact) _VolumeBar(app: app),
          ],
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
              painter: _SceneWaveform(_levels, fraction),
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
            style: const TextStyle(fontFamily: 'Poppins', fontSize: 12, color: Color(0xffd4d8e9)),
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
  const _SceneWaveform(this.levels, this.fraction);
  final List<int>? levels;
  final double fraction;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 3;
    final n = max(1, (size.width / 5.5).floor());
    final samples = levels;
    final mid = size.height / 2;
    for (var i = 0; i < n; i++) {
      final t = (i + .5) / n;
      final x = size.width * t;
      var height = 2.5;
      if (samples != null && samples.isNotEmpty) {
        // Bounded sampling keeps repaint cost independent of the song's length.
        var sum = 0;
        for (var j = 0; j < 8; j++) {
          sum += samples[((i * 8 + j) * samples.length) ~/ (8 * n)];
        }
        height += (mid - 5) * pow(sum / 2040, 1.6);
      }
      paint.color = t <= fraction ? const Color(0xffffaaa7) : const Color(0xff757d9f);
      canvas.drawLine(Offset(x, mid - height), Offset(x, mid + height), paint);
    }
    final x = size.width * fraction;
    canvas.drawLine(Offset(x, 4), Offset(x, size.height - 4), paint..color = Colors.white);
  }

  @override
  bool shouldRepaint(_SceneWaveform old) => old.fraction != fraction || old.levels != levels;
}

/// Original landscape, painted in scene coordinates. Distant ridges and
/// their reflections use the same contours, with quieter tones in the water.
class _LakePainter extends CustomPainter {
  const _LakePainter({required this.side});
  final bool side;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final unit = min(w, h);
    final horizon = h * .637;
    final sun = Offset(w * .58, h * .435);
    final radius = unit * .113;
    final rect = Offset.zero & size;
    canvas.save();
    canvas.clipRect(rect);
    void fill(Rect r, Gradient colors) => canvas.drawRect(r, Paint()..shader = colors.createShader(r));
    fill(
      rect,
      const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xff353861), Color(0xff8175a6), Color(0xffef9eaa), Color(0xffffd8a9), Color(0xfff2a9aa)],
        stops: [0, .20, .40, .57, 1],
      ),
    );
    final rng = Random(437);
    for (var i = 0; i < 67; i++) {
      final p = Offset(rng.nextDouble() * w, (.02 + rng.nextDouble() * .29) * h);
      canvas.drawCircle(
        p,
        .3 + rng.nextDouble() * .9,
        Paint()..color = Colors.white.withValues(alpha: .2 + rng.nextDouble() * .5),
      );
    }
    final halo = Rect.fromCircle(center: sun, radius: radius * 3.2);
    fill(halo, const RadialGradient(colors: [Color(0xffffca96), Color(0x65ffb28a), Color(0x00ffba89)]));
    canvas.drawCircle(sun, radius, Paint()..color = const Color(0xffffefc8));
    // Thin tapered clouds across the sun.
    for (var i = 0; i < 15; i++) {
      final x = (rng.nextDouble() - .12) * w;
      final y = (.25 + rng.nextDouble() * .26) * h;
      final span = (.08 + rng.nextDouble() * .35) * w;
      final d = (.003 + rng.nextDouble() * .012) * h;
      final cloud = Path()
        ..moveTo(x, y)
        ..quadraticBezierTo(x + span * .28, y - d, x + span * .56, y - d * .7)
        ..quadraticBezierTo(x + span * .7, y - 2 * d, x + span, y)
        ..close();
      canvas.drawPath(cloud, Paint()..color = const Color(0x60ffe2ca));
    }
    final water = Rect.fromLTRB(0, horizon, w, h);
    fill(
      water,
      const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xfffdc1a8), Color(0xffbc84a4), Color(0xff666294), ScenePlayer._ink],
        stops: [0, .20, .52, 1],
      ),
    );
    void ridge(List<(double, double)> points, Color color) {
      final path = Path()..moveTo(0, horizon);
      for (final (x, y) in points) {
        path.lineTo(w * x, h * y);
      }
      path
        ..lineTo(w, horizon)
        ..close();
      canvas.drawPath(path, Paint()..color = color);
      canvas.save();
      canvas.translate(0, horizon * 1.38);
      canvas.scale(1, -.38);
      canvas.drawPath(path, Paint()..color = color.withValues(alpha: .24));
      canvas.restore();
    }

    ridge(const [
      (0.0, .37),
      (.09, .412),
      (.15, .401),
      (.29, .485),
      (.39, .425),
      (.42, .44),
      (.46, .423),
      (.54, .492),
      (.59, .515),
      (.65, .494),
      (.69, .50),
      (.78, .42),
      (.81, .43),
      (.86, .37),
      (1.0, .425),
    ], const Color(0xffc88299));
    ridge(const [
      (0.0, .424),
      (.055, .36),
      (.11, .407),
      (.14, .398),
      (.185, .452),
      (.215, .444),
      (.30, .518),
      (.385, .526),
      (.48, .563),
      (.55, .568),
      (.675, .51),
      (.70, .517),
      (.80, .445),
      (.852, .456),
      (.94, .40),
      (1.0, .37),
    ], const Color(0xff93688e));
    ridge(const [
      (0.0, .465),
      (.16, .525),
      (.22, .512),
      (.36, .574),
      (.46, .591),
      (.52, .612),
      (.62, .604),
      (.70, .565),
      (.85, .53),
      (.89, .493),
      (1.0, .47),
    ], const Color(0xff66577f));
    void pine(double x, double bottom, double height, Color color) {
      final half = height * (.10 + rng.nextDouble() * .065);
      final p = Path()..moveTo(x, bottom - height);
      for (final sign in [1, -1]) {
        for (var i = 1; i <= 6; i++) {
          final y = bottom - height + height * .145 * i;
          final dx = sign * half * (.2 + i * .13);
          p
            ..lineTo(x + dx, y)
            ..lineTo(x + dx * .46, y - height * .022);
        }
        p
          ..lineTo(x + sign * half * .08, bottom - height * .14)
          ..lineTo(x + sign * half * .07, bottom)
          ..lineTo(x, bottom)
          ..close()
          ..moveTo(x, bottom - height);
      }
      canvas.drawPath(p, Paint()..color = color);
    }

    void shore(bool right, double y, double length, double slope, double treeScale, Color color) {
      canvas.save();
      if (right) {
        canvas.translate(w, 0);
        canvas.scale(-1, 1);
      }
      final path = Path()..moveTo(0, y * h);
      for (var i = 0; i <= 72; i++) {
        final t = i / 72;
        final x = w * length * t;
        final ground = h * (y - slope * pow(1 - t, 1.42)) + sin(t * 15) * 1.8;
        path.lineTo(x, ground);
        pine(x, ground + 2, unit * treeScale * (.3 + rng.nextDouble()) * (1.1 - t), color);
      }
      path
        ..lineTo(length * w, y * h)
        ..close();
      canvas.drawPath(path, Paint()..color = color);
      canvas.restore();
    }

    shore(false, .652, .455, .095, .085, const Color(0xff514c73));
    shore(true, .673, .34, .138, .108, const Color(0xff41446d));
    for (var i = 0; i < 104; i++) {
      final t = rng.nextDouble();
      final x = i.isEven ? w * rng.nextDouble() : sun.dx + (rng.nextDouble() - .5) * radius * (1 + 2 * t);
      final y = horizon + h * .22 * t;
      final width = unit * (.006 + rng.nextDouble() * .068);
      canvas.drawLine(
        Offset(x, y),
        Offset(x + width, y),
        Paint()
          ..color = Color.lerp(const Color(0x9affeed0), const Color(0x24ffd4cb), t)!
          ..strokeWidth = .6 + rng.nextDouble() * 1.1
          ..strokeCap = StrokeCap.round,
      );
    }
    // A tiny skiff with a lateen sail catches the light.
    final boat = Offset(w * .54, h * .723);
    canvas.save();
    canvas.translate(boat.dx, boat.dy);
    canvas.scale(unit / 390);
    canvas.drawPath(
      Path()
        ..moveTo(-15, 0)
        ..lineTo(16, 0)
        ..lineTo(10, 4)
        ..lineTo(-10, 4)
        ..close(),
      Paint()..color = const Color(0xff403657),
    );
    canvas.drawPath(
      Path()
        ..moveTo(-1, -33)
        ..lineTo(-1, -3)
        ..lineTo(-13, -3)
        ..close(),
      Paint()..color = const Color(0xffffd6b8),
    );
    canvas.drawPath(
      Path()
        ..moveTo(1, -30)
        ..quadraticBezierTo(12, -17, 12, -3)
        ..lineTo(1, -3)
        ..close(),
      Paint()..color = const Color(0xff885777),
    );
    canvas.restore();
    shore(false, .848, .39, .182, .195, const Color(0xff33365e));
    shore(true, .882, .32, .105, .23, const Color(0xff2a3056));
    for (final (dx, dy, scale) in [(.23, .305, 1.0), (.30, .324, .72), (.35, .295, .52)]) {
      canvas.save();
      canvas.translate(w * dx, h * dy);
      canvas.scale(unit * scale / 400);
      canvas.drawPath(
        Path()
          ..moveTo(-9, -3)
          ..quadraticBezierTo(-3, -3, 0, 2)
          ..quadraticBezierTo(3, -4, 10, -5),
        Paint()
          ..color = const Color(0xff523e61)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.7,
      );
      canvas.restore();
    }
    fill(
      rect,
      const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0x00222744), ScenePlayer._ink],
        stops: [.77, 1],
      ),
    );
    if (side) {
      fill(rect, const LinearGradient(colors: [Color(0x00222744), ScenePlayer._ink], stops: [.79, 1]));
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LakePainter old) => old.side != side;
}
