part of 'now_playing.dart';

/// Settings and both players share the same geometry and hit targets.
class TransportBar extends StatelessWidget {
  const TransportBar({
    super.key,
    required this.panel,
    required this.pulse,
    required this.dots,
    required this.playing,
    required this.loading,
    required this.shuffle,
    required this.repeat,
    required this.toggle,
    required this.previous,
    required this.next,
    required this.mix,
    required this.loop,
    this.compact = false,
  });

  factory TransportBar.live(AppState app, bool compact, bool shuffle, AudioServiceRepeatMode repeat) {
    final p = app.player;
    return TransportBar(
      panel: app.settings.controlPanel,
      pulse: app.settings.playPulse,
      dots: app.settings.modeDots,
      playing: p.playing,
      loading: p.loading.value,
      compact: compact,
      shuffle: shuffle,
      repeat: repeat,
      toggle: p.togglePlay,
      previous: p.skipToPrevious,
      next: p.skipToNext,
      mix: p.toggleShuffle,
      loop: p.cycleRepeat,
    );
  }

  final ControlPanel panel;
  final PlayPulse pulse;
  final bool dots, playing, loading, compact, shuffle;
  final AudioServiceRepeatMode repeat;
  final Future<void> Function() toggle;
  final VoidCallback previous, next, mix, loop;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final studio = panel == ControlPanel.studio;
    final split = panel == ControlPanel.split;
    Widget mode(String name, IconData icon, bool active, VoidCallback tap) {
      final color = active ? s.secondary : s.onSurfaceVariant;
      return SizedBox.square(
        dimension: 48,
        child: IconButton(
          tooltip: name,
          onPressed: tap,
          color: color,
          style: studio && active
              ? IconButton.styleFrom(
                  backgroundColor: color.withValues(alpha: .14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                )
              : null,
          icon: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              Icon(icon),
              if (active && dots)
                Positioned(
                  bottom: -6,
                  child: DecoratedBox(
                    decoration: BoxDecoration(shape: BoxShape.circle, color: color),
                    child: const SizedBox.square(dimension: 5),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    final left = mode(shuffle ? 'Shuffle on' : 'Shuffle off', Icons.shuffle_rounded, shuffle, mix);
    final right = mode(
      switch (repeat) {
        AudioServiceRepeatMode.none => 'Repeat off',
        AudioServiceRepeatMode.one => 'Repeat this song',
        _ => 'Repeat the queue',
      },
      repeat == AudioServiceRepeatMode.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
      repeat != AudioServiceRepeatMode.none,
      loop,
    );

    Widget skip(bool back) => IconButton(
      tooltip: back ? 'Previous' : 'Next',
      padding: EdgeInsets.zero,
      onPressed: back ? previous : next,
      style: panel == ControlPanel.discs
          ? IconButton.styleFrom(
              backgroundColor: s.onSurface.withValues(alpha: .10),
              side: BorderSide(color: s.onSurface.withValues(alpha: .16)),
            )
          : null,
      iconSize: 46,
      color: studio ? Colors.white : s.onSurface,
      icon: panel == ControlPanel.open
          ? Transform.flip(
              flipX: back,
              child: CustomPaint(size: const Size.square(32), painter: _SkipOutline(s.onSurface)),
            )
          : Icon(back ? Icons.skip_previous_rounded : Icons.skip_next_rounded),
    );

    return LayoutBuilder(
      builder: (context, box) {
        final stacked = split || box.maxWidth < 264;
        final width = min(220.0, box.maxWidth - (stacked ? 0 : 96));
        final side = width >= 208 ? 56.0 : 48.0;
        final core = min(compact ? 80.0 : 104.0, width - side * 2);
        final controls = SizedBox(
          width: width,
          height: compact ? 80 : 104,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (panel == ControlPanel.close || studio)
                Container(
                  height: 60,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(studio ? 18 : 40),
                    color: studio ? const Color(0xff20222b) : s.onSurface.withValues(alpha: .07),
                    border: Border.all(color: s.onSurface.withValues(alpha: .14)),
                  ),
                  child: studio
                      ? Center(
                          child: Container(
                            width: width - 2 * side,
                            height: 42,
                            decoration: const BoxDecoration(
                              border: Border.symmetric(vertical: BorderSide(color: Colors.white24)),
                            ),
                          ),
                        )
                      : null,
                ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  SizedBox.square(dimension: side, child: skip(true)),
                  SizedBox.square(dimension: side, child: skip(false)),
                ],
              ),
              SizedBox.square(
                dimension: core,
                child: FittedBox(
                  child: _BigPlay(pulse: pulse, playing: playing, loading: loading, onPressed: toggle),
                ),
              ),
            ],
          ),
        );
        if (stacked) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              controls,
              DecoratedBox(
                decoration: BoxDecoration(
                  color: s.onSurface.withValues(alpha: .08),
                  borderRadius: BorderRadius.circular(28),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [left, const SizedBox(width: 14), right]),
              ),
            ],
          );
        }
        return Row(mainAxisAlignment: MainAxisAlignment.center, children: [left, controls, right]);
      },
    );
  }
}

class _SkipOutline extends CustomPainter {
  const _SkipOutline(this.color);
  final Color color;
  @override
  void paint(Canvas c, Size size) {
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    c.drawPath(
      Path()
        ..moveTo(4, 4)
        ..lineTo(22, 16)
        ..lineTo(4, 28)
        ..close(),
      pen,
    );
    c.drawLine(const Offset(28, 4), const Offset(28, 28), pen);
  }

  @override
  bool shouldRepaint(_SkipOutline old) => old.color != color;
}

class _PulseKey extends StatelessWidget {
  const _PulseKey(this.style, this.playing, this.loading, this.tap);
  final PlayPulse style;
  final bool playing, loading;
  final VoidCallback tap;
  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final beat = playing && !loading && !MediaQuery.disableAnimationsOf(context) ? BeatDriver.of(context) : null;
    final light = style == PlayPulse.echo || style == PlayPulse.orbit;
    final square = style == PlayPulse.signal;
    final fill = light
        ? Colors.white
        : square
        ? s.primary
        : const Color(0xff181922);
    final ink = light
        ? Colors.black
        : square
        ? s.onPrimary
        : Colors.white;
    return SizedBox.square(
      dimension: 104,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: RepaintBoundary(child: CustomPaint(painter: _PulseArt(beat ?? _BigPlay._still, s.primary, style))),
          ),
          Container(
            width: square ? 52 : 58,
            height: square ? 52 : 58,
            decoration: BoxDecoration(color: fill, borderRadius: BorderRadius.circular(square ? 16 : 29)),
          ),
          Positioned.fill(
            child: IconButton(
              onPressed: tap,
              tooltip: playing ? 'Pause' : 'Play',
              color: ink,
              iconSize: 34,
              icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
            ),
          ),
          if (loading)
            IgnorePointer(
              child: SizedBox.square(
                dimension: 64,
                child: CircularProgressIndicator(strokeWidth: 2, color: s.onSurface),
              ),
            ),
        ],
      ),
    );
  }
}

class _PulseArt extends CustomPainter {
  _PulseArt(this.beat, this.color, this.style) : super(repaint: beat);
  final Beat beat;
  final Color color;
  final PlayPulse style;
  @override
  void paint(Canvas c, Size size) {
    final p = Paint()
      ..color = color
      ..strokeCap = StrokeCap.round;
    final energy = .6 * beat.level + .4 * beat.punch;
    c.translate(52, 52);
    Offset point(double r, double angle) => Offset.fromDirection(angle, r);
    switch (style) {
      case PlayPulse.original:
        return;
      case PlayPulse.echo:
        c.drawCircle(Offset.zero, 36 + energy * 3, p);
        p
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = color.withValues(alpha: .4);
        c.drawCircle(Offset.zero, 41, p);
        if (beat.ripples.isNotEmpty) {
          final (at, hit) = beat.ripples.last;
          final t = ((beat.now - at).inMilliseconds / Beat.rippleTime.inMilliseconds).clamp(0.0, 1.0);
          c.drawCircle(Offset.zero, 41 + t * 10, p..color = color.withValues(alpha: (1 - t) * hit));
        }
      case PlayPulse.equalizer:
        p.strokeWidth = 3;
        for (var i = 0; i < 48; i++) {
          final a = i * pi / 24;
          final length = (5 + energy * 12) * (.65 + .35 * sin(7 * a + beat.punch * 3));
          c.drawLine(point(34, a), point(34 + length, a), p);
        }
      case PlayPulse.orbit:
        for (final r in [36.0, 45.0]) {
          for (final start in [0.0, pi]) {
            final a = start + (r == 36 ? energy : -energy + 1.2);
            p
              ..style = PaintingStyle.stroke
              ..strokeWidth = r == 36 ? 4 : 2;
            c.drawArc(Rect.fromCircle(center: Offset.zero, radius: r), a, 2.25, false, p);
            c.drawCircle(point(r, a), 3.5, p..style = PaintingStyle.fill);
          }
        }
      case PlayPulse.iris:
        final shape = Path();
        for (var i = 0; i <= 144; i++) {
          final a = i * pi / 72;
          final v = point(39 + energy * 5 + (3 + energy * 2) * cos(12 * a + energy), a);
          if (i == 0) {
            shape.moveTo(v.dx, v.dy);
          } else {
            shape.lineTo(v.dx, v.dy);
          }
        }
        c.drawPath(shape..close(), p);
      case PlayPulse.signal:
        p.strokeWidth = 3;
        for (var i = 0; i < 4; i++) {
          final h = (5 - i) * (2 + energy * (2 + sin(i + beat.punch * 4)));
          for (final sign in [-1.0, 1.0]) {
            final x = sign * (32 + i * 5);
            c.drawLine(Offset(x, -h), Offset(x, h), p);
          }
        }
    }
  }

  @override
  bool shouldRepaint(_PulseArt old) => old.style != style || old.beat != beat || old.color != color;
}
