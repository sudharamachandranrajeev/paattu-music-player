import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../cast/receiver.dart';
import '../cast/chromecast.dart';
import '../cast/session.dart';
import '../player/paattu_audio_handler.dart';
import '../sources/http.dart';
import '../track.dart';

Future<bool> openDisplayPicker() async {
  try {
    if (Platform.isAndroid) {
      return await const MethodChannel('dev.paattu.paattu/device').invokeMethod<bool>('castDisplay') ?? false;
    }
    if (Platform.isWindows) {
      return await launchUrl(
        Uri.parse('ms-settings-connectabledevices:devicediscovery'),
        mode: LaunchMode.externalApplication,
      );
    }
    if (Platform.isLinux) {
      const native = '/usr/bin/gnome-network-displays';
      const flatpak = '/usr/bin/flatpak';
      const id = 'org.gnome.NetworkDisplays';
      if (await File(native).exists()) {
        await Process.start(native, const [], mode: ProcessStartMode.detached);
        return true;
      }
      if (await File(flatpak).exists() && (await Process.run(flatpak, ['info', id])).exitCode == 0) {
        await Process.start(flatpak, ['run', id], mode: ProcessStartMode.detached);
        return true;
      }
    }
  } catch (_) {
    return false;
  }
  return false;
}

Future<void> showCast(BuildContext context, PaattuAudioHandler player) => showModalBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  showDragHandle: true,
  useSafeArea: true,
  builder: (_) => CastPanel(
    session: player.cast,
    source: () => player.castSource,
    folder: () => player.castFolder,
    title: () => trackTitle(player.current.value ?? const {}),
    pauseLocal: player.pauseForCast,
    duration: () => player.mediaItem.value?.duration ?? Duration.zero,
    google: Platform.isAndroid ? CastRoute.discover : null,
  ),
);

class CastButton extends StatelessWidget {
  const CastButton(this.player, {super.key, this.tile = false});
  final PaattuAudioHandler player;
  final bool tile;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: player.cast,
    builder: (context, _) {
      final display = player.cast.display;
      final icon = Icon(
        display == null ? Icons.cast_rounded : Icons.cast_connected_rounded,
        color: display == null ? null : Theme.of(context).colorScheme.primary,
      );
      void open() => showCast(context, player);
      return tile
          ? ListTile(
              leading: icon,
              title: const Text('Cast to a display'),
              subtitle: Text(
                display == null ? 'Send a song or mirror your screen' : 'Manage sharing with ${display.name}',
              ),
              onTap: open,
            )
          : IconButton(icon: icon, tooltip: display == null ? 'Cast to a display' : 'Manage casting', onPressed: open);
    },
  );
}

class CastPanel extends StatefulWidget {
  const CastPanel({
    super.key,
    required this.session,
    required this.source,
    this.folder,
    required this.title,
    required this.pauseLocal,
    this.duration,
    this.google,
    this.discover = Renderer.discover,
    this.mirror = openDisplayPicker,
  });
  final SongCast session;
  final ResolvedStream? Function() source;
  final Directory? Function()? folder;
  final String Function() title;
  final Future<void> Function() pauseLocal;
  final Duration Function()? duration;
  final Future<List<CastRoute>> Function()? google;
  final Future<List<Renderer>> Function() discover;
  final Future<bool> Function() mirror;
  @override
  State<CastPanel> createState() => _CastPanelState();
}

class _CastPanelState extends State<CastPanel> {
  List<Renderer> devices = [];
  List<CastRoute> routes = [];
  bool queue = true;
  bool connecting = false;
  Future<void> searchGoogle() async {
    if (searching || widget.google == null) return;
    setState(() {
      searching = true;
      devices = [];
      routes = [];
      info = null;
    });
    try {
      final found = await widget.google!();
      if (mounted) {
        setState(() {
          routes = found;
          if (found.isEmpty) info = 'No Chromecast devices found. Check that both devices use the same Wi-Fi.';
        });
      }
    } catch (_) {
      if (mounted) setState(() => info = 'Chromecast unavailable. Check Google Play services and Wi-Fi.');
    } finally {
      if (mounted) setState(() => searching = false);
    }
  }

  bool searching = false;
  String? info;

  Future<void> search() async {
    if (searching) return;
    setState(() {
      searching = true;
      info = null;
      devices = [];
      routes = [];
      widget.session.problem = null;
    });
    try {
      final result = await widget.discover();
      if (!mounted) return;
      setState(() {
        devices = result;
        if (devices.isEmpty) {
          info = 'No DLNA displays found. Connect both devices to the same Wi-Fi and enable media rendering on the TV.';
        }
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => info = 'Could not search this network. Check Wi-Fi, local network access and firewall settings.',
        );
      }
    } finally {
      if (mounted) setState(() => searching = false);
    }
  }

  Future<bool> confirm(String title, String text, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(action)),
          ],
        ),
      ) ??
      false;

  Future<void> connect({Renderer? display, CastRoute? route}) async {
    if (connecting || widget.session.active || widget.session.busy) return;
    final source = widget.source();
    if (source == null) {
      setState(() => info = 'Start a supported song and wait for it to load, then try again.');
      return;
    }
    if (!await confirm(
          'Cast to ${display?.name ?? route!.name}?',
          '${widget.title()} will start from the beginning and replace playback on the display. '
              '${queue ? "Upcoming songs, including radio, will play automatically even while locked." : "Only this song will play."} '
              'Use trusted Wi-Fi because the media travels unencrypted. Choose Stop casting here to end sharing.',
          queue ? 'Cast queue' : 'Cast song',
        ) ||
        !mounted) {
      return;
    }
    if (!identical(widget.source(), source)) {
      setState(() => info = 'The song changed. Choose the display again.');
      return;
    }
    setState(() {
      info = null;
      connecting = true;
    });
    final epoch = widget.session.epoch;
    try {
      final target = display ?? await route!.connect();
      if (!mounted ||
          widget.session.epoch != epoch ||
          !identical(widget.source(), source) ||
          widget.session.active ||
          widget.session.busy) {
        await target.disconnect();
        return;
      }
      await widget.session.start(
        target,
        source,
        widget.pauseLocal,
        folder: widget.folder?.call(),
        duration: widget.duration?.call() ?? Duration.zero,
        title: widget.title(),
        queue: queue,
      );
    } catch (_) {
      if (mounted) setState(() => info = 'Could not connect to the display. Try again.');
    } finally {
      if (mounted) setState(() => connecting = false);
    }
  }

  Future<void> mirror() async {
    final hint = Platform.isWindows
        ? 'Press Windows + K to choose a wireless display. Use Windows + P and select Duplicate if needed.'
        : Platform.isLinux
        ? 'Use GNOME Network Displays to choose a compatible receiver.'
        : 'Choose a wireless display in Android Cast settings. Availability depends on your device.';
    if (!await confirm(
          'Mirror your screen?',
          'Other apps, messages and notifications may be visible. Only connect to a display you trust. '
              '$hint Disconnect in the system controls.',
          'Open display picker',
        ) ||
        !mounted) {
      return;
    }
    final opened = await widget.mirror();
    if (mounted) {
      setState(
        () => info = opened
            ? 'Use the system controls to connect or disconnect. $hint'
            : 'The system picker is unavailable. $hint',
      );
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.session,
    builder: (context, _) {
      final cast = widget.session;
      final display = cast.display;
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Cast to a display', style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 12),
              if (display != null) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.cast_connected_rounded),
                  title: Text(display.name),
                  subtitle: Text(cast.busy ? 'Contacting display…' : 'Sharing • ${widget.title()}'),
                ),
                if (cast.busy) const LinearProgressIndicator(),
                if (cast.continuous)
                  TextButton.icon(
                    onPressed: cast.busy ? null : () => cast.advance(),
                    icon: const Icon(Icons.skip_next_rounded),
                    label: const Text('Next song'),
                  ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: cast.busy ? null : cast.toggle,
                  icon: Icon(cast.paused ? Icons.play_arrow : Icons.pause),
                  label: Text(cast.paused ? 'Resume on display' : 'Pause on display'),
                ),
                TextButton.icon(
                  onPressed: cast.stop,
                  icon: const Icon(Icons.stop_rounded),
                  label: const Text('Stop casting'),
                ),
              ] else if (cast.busy || connecting) ...[
                const LinearProgressIndicator(),
                Text(connecting ? 'Connecting…' : 'Ending sharing…'),
              ] else ...[
                const Text('Choose a display on your Wi-Fi. For video, choose Mirror screen.'),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Play next automatically'),
                  subtitle: Text(queue ? 'Continue the queue in the background' : 'Only the current song'),
                  value: queue,
                  onChanged: (value) => setState(() => queue = value),
                ),
                if (widget.google != null)
                  FilledButton.icon(
                    onPressed: searching ? null : searchGoogle,
                    icon: const Icon(Icons.cast_rounded),
                    label: const Text('Find Chromecast devices'),
                  ),
                const SizedBox(height: 14),
                FilledButton.icon(
                  onPressed: searching ? null : search,
                  icon: const Icon(Icons.speaker_group_outlined),
                  label: Text(
                    searching
                        ? 'Looking for displays…'
                        : widget.google != null
                        ? 'Find DLNA displays'
                        : devices.isEmpty && info == null
                        ? 'Find displays'
                        : 'Search again',
                  ),
                ),
                if (searching) const LinearProgressIndicator(),
                for (final route in routes)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.cast_rounded),
                    title: Text(route.name),
                    subtitle: const Text('Google Cast'),
                    onTap: () => connect(route: route),
                  ),
                for (final device in devices)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.tv_rounded),
                    title: Text(device.name),
                    subtitle: Text(device.control.host),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => connect(display: device),
                  ),
                const Divider(height: 28),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.screen_share_outlined),
                  title: const Text('Mirror screen'),
                  subtitle: const Text('Share the full screen using system controls'),
                  onTap: searching ? null : mirror,
                ),
              ],
              if (cast.problem != null || info != null)
                Semantics(
                  liveRegion: true,
                  child: Padding(padding: const EdgeInsets.only(top: 12), child: Text(cast.problem ?? info!)),
                ),
            ],
          ),
        ),
      );
    },
  );
}
