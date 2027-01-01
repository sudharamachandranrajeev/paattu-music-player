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
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 12, 12),
            child: Row(children: [
              Expanded(child: Text('Discover', style: theme.textTheme.headlineLarge?.copyWith(
                fontWeight: FontWeight.w700, letterSpacing: -1.1))),
              IconButton(tooltip: 'Refresh picks', onPressed: loading ? null : _reload, icon: const Icon(Icons.refresh)),
            ]),
          ),
          if (loading) const LinearProgressIndicator(semanticsLabel: 'Finding songs'),
          if (feature != null) _Feature(songs: feature, app: widget.app),
          if (result.failed)
            ListTile(
              leading: const Icon(Icons.cloud_off_outlined),
              title: const Text('Some picks couldn’t load'),
              trailing: TextButton(onPressed: loading ? null : _reload, child: const Text('Retry')),
            ),
          if (data != null) ...[
            _Shelf(title: 'Similar to your favourites', songs: result.similar, app: widget.app,
                detail: result.seedTitle == null ? null : 'Because you played or saved ${result.seedTitle}',
                empty: result.seedTitle == null ? 'Play or save a song to shape your picks.' : 'No matches yet. Try another favourite.'),
            _Shelf(title: 'New to you', songs: result.explore, app: widget.app,
                empty: 'No unheard picks yet. Explore more songs with Search.'),
            _Shelf(title: 'Released today', songs: result.today, app: widget.app, dated: true,
                empty: 'No confirmed releases for today yet.'),
            _Shelf(title: 'Released this week', songs: result.week, app: widget.app, dated: true,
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

class _Feature extends StatelessWidget {
  const _Feature({required this.songs, required this.app});
  final List<Json> songs;
  final AppState app;

  @override
  Widget build(BuildContext context) {
    final track = songs.first;
    final width = MediaQuery.sizeOf(context).width;
    final blue = Theme.of(context).colorScheme.porcelain;
    final label = trackSubtitle(track);
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 8),
      child: Material(
        borderRadius: BorderRadius.circular(28),
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: BoxDecoration(gradient: LinearGradient(
            begin: Alignment.bottomLeft, end: Alignment.topRight,
            colors: blue ? const [Color(0xff142348), Color(0xff5277c3)] : const [Color(0xff281835), Color(0xffa64155)])),
          child: InkWell(
            onTap: () => fire(app.player.playTracks(songs)),
            onLongPress: () => showTrackMenu(context, track),
            child: Stack(alignment: Alignment.centerRight, children: [
              Positioned(right: -44, child: Container(
                width: 196, height: 196, alignment: Alignment.center,
                decoration: const BoxDecoration(shape: BoxShape.circle, gradient: SweepGradient(colors: [
                  Color(0xff151523), Color(0xff525365), Color(0xff171622), Color(0xff10101e),
                  Color(0xff414153), Color(0xff151523),
                ])),
                child: const CircleAvatar(radius: 26, backgroundColor: Color(0xffefb566)),
              )),
              Positioned(right: 28, child: Transform.rotate(
                angle: -0.10,
                child: Material(elevation: 12, borderRadius: BorderRadius.circular(15),
                  child: TrackCover(track, size: width < 370 ? 90 : 116, radius: 15, large: true)))),
              Padding(
                padding: EdgeInsets.fromLTRB(20, 20, width < 370 ? 126 : 160, 20),
                child: SizedBox(width: double.infinity, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('YOUR PICK', style: TextStyle(color: Color(0xffffdfa9), letterSpacing: 2, fontSize: 11, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 10),
                  Text(trackTitle(track), maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 23, fontWeight: FontWeight.w700, height: 1.15)),
                  if (label.isNotEmpty) Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Color(0xffeeeeff), fontSize: 13)),
                  const SizedBox(height: 18),
                  const CircleAvatar(radius: 22, backgroundColor: Colors.white, child: Icon(Icons.play_arrow_rounded, color: Color(0xff23243c), size: 30)),
                ])),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _Shelf extends StatelessWidget {
  const _Shelf({required this.title, required this.songs, required this.app, required this.empty, this.detail, this.dated = false});
  final String title, empty;
  final String? detail;
  final bool dated;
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = math.min(160.0, MediaQuery.sizeOf(context).width * 0.35);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 12, 2),
        child: Row(children: [
          Expanded(child: Text(title, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700, fontSize: 19))),
          if (songs.isNotEmpty) TextButton(onPressed: () => _open(context), child: const Text('See all')),
        ]),
      ),
      if (detail != null || songs.isEmpty)
        Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Text(
          songs.isEmpty ? empty : detail!, maxLines: 2, overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant))),
      if (songs.isNotEmpty)
        SizedBox(
          height: size + 27 + (dated ? 74 : 54) * math.max(1, scale),
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 8),
            scrollDirection: Axis.horizontal,
            itemCount: songs.length,
            separatorBuilder: (_, _) => const SizedBox(width: 16),
            itemBuilder: (context, i) {
              final song = songs[i];
              return SizedBox(width: size, child: InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: () => fire(app.player.playTracks(songs, start: i)),
                onLongPress: () => showTrackMenu(context, song),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  IgnorePointer(child: Glass(radius: 18, padding: const EdgeInsets.all(5),
                    child: TrackCover(song, size: size - 10, radius: 14))),
                  const SizedBox(height: 9),
                  Text(trackTitle(song), maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14, height: 1.2, fontWeight: FontWeight.w600)),
                  Text(trackSubtitle(song), maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: theme.colorScheme.onSurfaceVariant, fontSize: 12)),
                  if (dated) Text(asString(song['releaseDate']), maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: theme.colorScheme.primary, fontSize: 12)),
                ]),
              ));
            },
          ),
        ),
    ]);
  }
}
