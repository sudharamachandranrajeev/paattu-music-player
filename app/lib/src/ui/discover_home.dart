import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../app_state.dart';
import '../discovery.dart';
import '../track.dart';
import '../util.dart';
import 'glass.dart';
import 'made_page.dart';
import 'widgets.dart';

/// The loading state lives above the scroll view so a settings rebuild never
/// starts a second catalogue request. Refresh on a new local calendar day.
class DiscoverHome extends StatefulWidget {
  const DiscoverHome({super.key, required this.app, required this.onSearch, this.load = discover, this.more = const []});
  final List<Widget> more;
  final AppState app;
  final VoidCallback onSearch;
  final Future<Discovery> Function(AppState) load;

  @override
  State<DiscoverHome> createState() => _DiscoverHomeState();
}

class _DiscoverHomeState extends State<DiscoverHome> with WidgetsBindingObserver {
  Discovery? data;
  bool loading = false;
  DateTime day = DateTime.now();
  Timer? rollover;
  int request = 0;
  late int resetCount;

  void _historyChanged() {
    if (resetCount == widget.app.history.resetCount) return;
    resetCount = widget.app.history.resetCount;
    data = null;
    loading = false;
    _reload();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    resetCount = widget.app.history.resetCount;
    widget.app.history.addListener(_historyChanged);
    _reload();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !DateUtils.isSameDay(day, DateTime.now())) _reload();
  }

  @override
  void dispose() {
    widget.app.history.removeListener(_historyChanged);
    WidgetsBinding.instance.removeObserver(this);
    rollover?.cancel();
    super.dispose();
  }

  Future<void> _reload() async {
    if (loading) return;
    final current = ++request;
    final now = DateTime.now();
    if (!DateUtils.isSameDay(day, now)) data = null;
    day = now;
    rollover?.cancel();
    rollover = Timer(DateTime(now.year, now.month, now.day + 1).difference(now), () {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) _reload();
    });
    setState(() => loading = true);
    Discovery next;
    try {
      next = await widget.load(widget.app);
    } catch (_) {
      next = const Discovery(failed: true);
    }
    if (!mounted || current != request) return;
    setState(() {
      data = next;
      loading = false;
    });
    if (!DateUtils.isSameDay(day, DateTime.now())) _reload();
  }

  @override
  Widget build(BuildContext context) {
    final result = data ?? const Discovery();
    final theme = Theme.of(context);
    final feature = [result.explore, result.similar, result.today, result.week]
        .where((list) => list.isNotEmpty).firstOrNull;
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 28),
        children: [
          if (feature == null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 16, 10),
              child: Row(children: [
                Expanded(child: Text('Discover', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700))),
                GlassIconButton(icon: Icons.refresh_rounded, tooltip: 'Refresh picks', onPressed: loading ? null : _reload),
              ]),
            ),
          if (loading) const LinearProgressIndicator(semanticsLabel: 'Finding songs'),
          if (feature != null) _Feature(songs: feature, app: widget.app, refresh: loading ? null : _reload),
          if (result.failed)
            ListTile(
              leading: const Icon(Icons.cloud_off_outlined),
              title: const Text('Some picks couldn’t load'),
              trailing: TextButton(onPressed: loading ? null : _reload, child: const Text('Retry')),
            ),
          if (data != null) ...[
            _Shelf(title: 'Similar to your favourites', songs: result.similar, app: widget.app,
                detail: result.seedTitle == null ? null : 'Inspired by ${result.seedTitle}',
                empty: result.seedTitle == null ? 'Play or save a song to shape your picks.' : 'No matches yet. Try another favourite.'),
            _Shelf(title: 'New to you', songs: result.explore, layout: _Layout.queue, app: widget.app,
                empty: 'No unheard picks yet. Explore more songs with Search.'),
            _Shelf(title: 'Released today', songs: result.today, app: widget.app, layout: _Layout.releases,
                empty: 'No confirmed releases for today yet.'),
            _Shelf(title: 'Released this week', songs: result.week, app: widget.app, layout: _Layout.releases,
                empty: 'No confirmed releases since Monday.'),
          ],
          if (!loading && feature == null)
            Center(child: FilledButton.icon(onPressed: widget.onSearch, icon: const Icon(Icons.search), label: const Text('Find songs'))),
          const SectionHeader('Made for you'),
          const MadeForYouShelf(),
          ...widget.more,
        ],
      ),
    );
  }
}

// Keep illustration loading local and bounded. The same backgrounds also
// stand in for missing art when the phone is offline.
const _scenes = ['gold', 'mist', 'city', 'winter', 'rain'];

class _Art extends StatelessWidget {
  const _Art(this.track, this.index, {this.large = false});

  final Json track;
  final int index;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final width = large ? 1200 : 480;
    Widget illustration() => Image.asset('assets/horizon/${_scenes[index % _scenes.length]}.jpg',
        fit: BoxFit.cover, cacheWidth: width, excludeFromSemantics: true,
        errorBuilder: (_, _, _) => ColoredBox(color: Theme.of(context).colorScheme.primaryContainer,
            child: const Center(child: Icon(Icons.music_note_rounded))));
    Widget image(String? url, Widget Function() fallback) {
      if (url == null || url.isEmpty) return fallback();
      return Image.network(url, fit: BoxFit.cover, cacheWidth: width, excludeFromSemantics: true,
          errorBuilder: (_, _, _) => fallback());
    }
    return image(trackArt(track, large: large), () => image(trackArtFallback(track), illustration));
  }
}

class _Feature extends StatelessWidget {
  const _Feature({required this.songs, required this.app, required this.refresh});
  final List<Json> songs;
  final AppState app;
  final VoidCallback? refresh;

  @override
  Widget build(BuildContext context) {
    final track = songs.first;
    final label = trackSubtitle(track);
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
      child: Glass(
        padding: const EdgeInsets.all(5),
        radius: 30,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(25),
          child: LayoutBuilder(builder: (context, constraints) {
            final wide = constraints.maxWidth > 580;
            return Stack(children: [
              Positioned.fill(child: _Art(track, 0, large: true)),
              const Positioned.fill(child: DecoratedBox(decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter, end: Alignment.bottomCenter,
                  colors: [Color(0x5510182d), Color(0x0010182d), Color(0x5510182d), Color(0xF0071025)],
                  stops: [0, .3, .57, 1],
                ),
              ))),
              Material(
                color: Colors.transparent,
                child: Semantics(
                  button: true,
                  label: 'Play ${trackTitle(track)}, $label',
                  excludeSemantics: true,
                  onTap: () => fire(app.player.playTracks(songs)),
                  onLongPress: () => showTrackMenu(context, track),
                  child: InkWell(
                    onTap: () => fire(app.player.playTracks(songs)),
                    onLongPress: () => showTrackMenu(context, track),
                    child: Padding(
                      padding: EdgeInsets.all(wide ? 26 : 18),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 44),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: const Color(0x940D1830),
                              borderRadius: BorderRadius.circular(28),
                              border: Border.all(color: Colors.white24),
                            ),
                            child: const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                              child: Row(mainAxisSize: MainAxisSize.min, children: [
                                Icon(Icons.graphic_eq_rounded, color: Colors.white, size: 16),
                                SizedBox(width: 6),
                                Flexible(child: Text('DISCOVER', maxLines: 1, overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600,
                                        fontSize: 10, letterSpacing: 1.6))),
                              ]),
                            ),
                          ),
                        ),
                        SizedBox(height: scheme.porcelain
                            ? (constraints.maxWidth * .20).clamp(52.0, 120.0).toDouble()
                            : (constraints.maxWidth * .28).clamp(76.0, 148.0).toDouble()),
                        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            const Text('Your pick', style: TextStyle(color: Colors.white, fontSize: 12,
                                shadows: [Shadow(color: Colors.black87, blurRadius: 5)], fontWeight: FontWeight.w500)),
                            const SizedBox(height: 4),
                            Text(trackTitle(track), maxLines: 2, overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: Colors.white, fontSize: wide ? 32 : 24, height: 1.14,
                                    shadows: const [Shadow(color: Colors.black54, blurRadius: 7)],
                                    letterSpacing: -.5, fontWeight: FontWeight.w700)),
                            if (label.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(label, maxLines: 2, overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Color(0xffF0F3FC), height: 1.3, fontSize: 12)),
                            ],
                          ])),
                          const SizedBox(width: 12),
                          DecoratedBox(
                            decoration: BoxDecoration(shape: BoxShape.circle,
                                border: Border.all(color: Colors.white38, width: 1.5),
                                gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
                                  colors: scheme.porcelain && scheme.isDark
                                      ? const [Color(0xFFDBEEFF), Color(0xFF83AEFC)]
                                      : const [Colors.white, Color(0xffDDE6F5)]),
                                boxShadow: const [BoxShadow(color: Colors.black38, blurRadius: 12, offset: Offset(2, 5))]),
                            child: const SizedBox.square(dimension: 52, child: Icon(Icons.play_arrow_rounded,
                                color: Color(0xff15233F), size: 35)),
                          ),
                        ]),
                      ]),
                    ),
                  ),
                ),
              ),
              Positioned(top: 9, right: 9, child: Material(color: Colors.transparent,
                child: IconButton(
                  tooltip: 'Refresh picks',
                  onPressed: refresh,
                  style: IconButton.styleFrom(backgroundColor: const Color(0x940D1830),
                      foregroundColor: Colors.white, minimumSize: const Size.square(40)),
                  icon: const Icon(Icons.refresh_rounded, size: 21),
                ))),
            ]);
          }),
        ),
      ),
    );
  }
}

enum _Layout { albums, queue, releases }

class _Shelf extends StatelessWidget {
  const _Shelf({required this.title, required this.songs, required this.app, required this.empty, this.detail, this.layout = _Layout.albums});
  final String title, empty;
  final String? detail;
  final _Layout layout;
  final AppState app;
  final List<Json> songs;

  void _open(BuildContext context) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => Scaffold(
      appBar: AppBar(title: Text(title)),
      body: NowPlayingBuilder(builder: (_, id) => ListView.builder(
        itemCount: songs.length,
        itemBuilder: (_, i) => TrackTile(track: songs[i], playingId: id,
          onTap: () => fire(app.player.playTracks(songs, start: i))),
      )),
    )));
  }

  Widget _heading(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(20, songs.isEmpty ? 22 : 10, 12, 4),
      child: Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Semantics(header: true, child: Text(title, style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700, letterSpacing: -.3, fontSize: 17, height: 1.3))),
          if (detail != null || songs.isEmpty)
            Padding(padding: const EdgeInsets.only(top: 4), child: Text(
              songs.isEmpty ? empty : detail!, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.35))),
        ])),
        if (songs.isNotEmpty)
          TextButton(onPressed: () => _open(context), child: const Text('See all', style: TextStyle(fontSize: 12))),
      ]),
    );
  }

  Widget _queue(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final showDuration = MediaQuery.sizeOf(context).width > 350 && MediaQuery.textScalerOf(context).scale(14) < 18;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 5, 18, 10),
      child: Glass(radius: 23, padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(children: [
          for (var i = 0; i < math.min(songs.length, 3); i++) ...[
            if (i > 0) Divider(indent: 76, endIndent: 18, height: 1, color: scheme.glassEdge),
            InkWell(
              onTap: () => fire(app.player.playTracks(songs, start: i)),
              onLongPress: () => showTrackMenu(context, songs[i]),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 9, 2, 9),
                child: Row(children: [
                  SizedBox.square(dimension: 52, child: ClipRRect(
                    borderRadius: BorderRadius.circular(13), child: _Art(songs[i], i + 3))),
                  const SizedBox(width: 12),
                  Expanded(child: _Title(songs[i])),
                  if (showDuration && trackDuration(songs[i]) != null)
                    Padding(padding: const EdgeInsets.only(left: 6),
                      child: Text(formatDuration(trackDuration(songs[i])), style: TextStyle(
                          fontSize: 11, fontWeight: FontWeight.w500, color: scheme.onSurfaceVariant))),
                  IconButton(
                    tooltip: 'More about ${trackTitle(songs[i])}',
                    onPressed: () => showTrackMenu(context, songs[i]),
                    icon: Icon(Icons.more_horiz_rounded, color: scheme.onSurfaceVariant, size: 20)),
                ]),
              ),
            ),
          ],
        ]),
      ),
    );
  }

  Widget _rail(BuildContext context) {
    final dated = layout == _Layout.releases;
    final width = MediaQuery.sizeOf(context).width;
    final size = (width * (dated ? .58 : .39)).clamp(138.0, dated ? 288.0 : 199.0).toDouble();
    final height = size * (dated ? .62 : .79);
    final scale = MediaQuery.textScalerOf(context);
    return SizedBox(
      height: height + 26 + 2.6 * scale.scale(14) + 1.35 * scale.scale(12),
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
        scrollDirection: Axis.horizontal,
        itemCount: songs.length,
        separatorBuilder: (_, _) => const SizedBox(width: 14),
        itemBuilder: (context, i) {
          final song = songs[i];
          return SizedBox(width: size, child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => fire(app.player.playTracks(songs, start: i)),
            onLongPress: () => showTrackMenu(context, song),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(height: height, width: size, child: dated
                  ? _ReleaseArt(song, i)
                  : Stack(alignment: Alignment.centerRight, children: [
                      SizedBox.square(dimension: height * .93, child: const CustomPaint(painter: _Record())),
                      Align(alignment: Alignment.centerLeft, child: SizedBox.square(dimension: height,
                        child: DecoratedBox(
                          decoration: BoxDecoration(borderRadius: BorderRadius.circular(13),
                            boxShadow: const [
                              BoxShadow(color: Color(0x3806132D), blurRadius: 9, offset: Offset(3, 5)),
                            ]),
                          child: ClipRRect(borderRadius: BorderRadius.circular(13),
                            child: _Art(song, i + 1)),
                        ))),
                    ])),
              const SizedBox(height: 11),
              _Title(song),
            ]),
          ));
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _heading(context),
      if (songs.isNotEmpty) layout == _Layout.queue ? _queue(context) : _rail(context),
    ],
  );
}

class _Title extends StatelessWidget {
  const _Title(this.song);
  final Json song;

  @override
  Widget build(BuildContext context) {
    final credit = asStrings(song['credits']).firstOrNull ?? trackSubtitle(song);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(trackTitle(song), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(
          fontSize: 14, fontWeight: FontWeight.w600, height: 1.25, letterSpacing: -.1)),
      if (credit.isNotEmpty) ...[
        const SizedBox(height: 3),
        Text(credit, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, height: 1.3, color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ],
    ]);
  }
}

class _ReleaseArt extends StatelessWidget {
  const _ReleaseArt(this.song, this.index);
  final Json song;
  final int index;

  @override
  Widget build(BuildContext context) {
    final raw = asString(song['releaseDate']);
    final date = DateTime.tryParse(raw);
    final label = date == null ? raw : MaterialLocalizations.of(context).formatShortMonthDay(date);
    return ClipRRect(
      borderRadius: BorderRadius.circular(17),
      child: Stack(fit: StackFit.expand, children: [
        _Art(song, index + 2),
        Positioned(left: 10, right: 10, bottom: 10, child: Align(
          alignment: Alignment.centerLeft,
          child: DecoratedBox(
            decoration: BoxDecoration(color: const Color(0xCE10182C), borderRadius: BorderRadius.circular(24)),
            child: Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(
                  fontSize: 11, color: Colors.white, fontWeight: FontWeight.w600))),
          ),
        )),
      ]),
    );
  }
}

/// Only the outer grooves show from under the sleeve.
class _Record extends CustomPainter {
  const _Record();

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    const sheen = SweepGradient(colors: [
      Color(0xff12141D), Color(0xff4E5261), Color(0xff1B1D25), Color(0xff10111B),
      Color(0xff141520), Color(0xff666876), Color(0xff1B1C26), Color(0xff12141D),
    ]);
    canvas.drawCircle(center, radius, Paint()..shader = sheen.createShader(Offset.zero & size));
    final groove = Paint()..style = PaintingStyle.stroke..color = Colors.white12..strokeWidth = .6;
    for (var ring = .52; ring < 1; ring += .044) {
      canvas.drawCircle(center, ring * radius, groove);
    }
  }

  @override
  bool shouldRepaint(_Record oldDelegate) => false;
}
