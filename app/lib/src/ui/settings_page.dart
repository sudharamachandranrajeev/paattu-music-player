// Settings: theme, sound, where the music comes from, data saver, library
// import / export, the problem log, about.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:brahma_core/brahma_core.dart' show SyncCard;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_state.dart';
import '../brahma/sync.dart';
import '../charts.dart' show chartLanguages;
import '../device.dart';
import '../links.dart';
import '../listenbrainz.dart';
import '../log.dart';
import '../offline.dart';
import '../player/android_power.dart';
import '../settings.dart';
import '../sources/jiosaavn.dart';
import '../update.dart';
import '../util.dart';
import 'glass.dart';
import 'cast_panel.dart';
import 'offline_page.dart';
import 'now_playing.dart';
import 'package:audio_service/audio_service.dart' show AudioServiceRepeatMode;
import 'sound_page.dart';
import 'taste_page.dart';
import 'widgets.dart';

/// The top of the "space allowed" slider, in MB (32 GB).
const _limitSliderMax = 32 * 1024.0;

/// The desktop Paattu's library on this machine (Linux only).
File? desktopLibrary() {
  if (!Platform.isLinux) return null;
  final home = Platform.environment['HOME'];
  final data = Platform.environment['XDG_DATA_HOME'];
  final base = data != null && data.isNotEmpty ? data : (home == null ? null : '$home/.local/share');
  if (base == null) return null;
  final file = File('$base/paattu/library.json');
  return file.existsSync() ? file : null;
}

class _ControlChoice<T> extends StatelessWidget {
  const _ControlChoice(this.title, this.icon, this.values, this.value, this.label, this.change);
  final String title;
  final IconData icon;
  final List<T> values;
  final T value;
  final String Function(T) label;
  final ValueChanged<T> change;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(icon), title: Text(title), subtitle: Text(label(value)),
    trailing: const Icon(Icons.chevron_right),
    onTap: () async {
      final selected = await showDialog<T>(context: context, builder: (context) => SimpleDialog(
        title: Text(title),
        children: [
          for (final v in values) ListTile(
            selected: v == value,
            leading: Icon(v == value ? Icons.radio_button_checked : Icons.radio_button_unchecked),
            title: Text(label(v)), onTap: () => Navigator.pop(context, v)),
        ]));
      if (selected != null && context.mounted) change(selected);
    },
  );
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  Future<void> _export(BuildContext context, AppState app) async {
    await attempt(app, () async {
      final bytes = Uint8List.fromList(utf8.encode(app.library.export()));
      final saved = await FilePicker.saveFile(
        dialogTitle: 'Export the library',
        fileName: 'paattu-library.json',
        bytes: bytes,
        mimeType: 'application/json',
      );
      if (saved != null) app.toast('Exported the library');
    }, failure: "Couldn't export");
  }

  Future<void> _saveLog(AppState app) async {
    await attempt(app, () async {
      final stamp = nowStamp().replaceAll(':', '').replaceAll('-', '');
      final saved = await FilePicker.saveFile(
        dialogTitle: 'Save the problem log',
        fileName: 'paattu-log-$stamp.txt',
        bytes: Uint8List.fromList(utf8.encode(await problemLog.text())),
        mimeType: 'text/plain',
      );
      if (saved != null) app.toast('Saved the problem log');
    }, failure: "Couldn't save it");
  }

  /// Where the kept songs go (not Android: it keeps an app's folder to itself).
  Future<void> _pickFolder(AppState app) async {
    await attempt(app, () async {
      // Android lets an app write only to its own folders without "All files
      // access"; the system's page for it opens, and the pick comes after.
      if (!await androidFilesAllowed()) {
        await androidAskFiles();
        app.toast('Allow "All files access" for Paattu, then pick the folder again');
        return;
      }
      final picked = await FilePicker.getDirectoryPath(dialogTitle: 'Where to keep songs');
      if (picked == null || picked.isEmpty) return;
      // A folder that can't be written to would leave nothing kept.
      try {
        final probe = File('$picked${Platform.pathSeparator}.paattu-probe');
        await Directory(picked).create(recursive: true);
        await probe.writeAsString('');
        await probe.delete();
      } on FileSystemException {
        app.toast("Paattu can't write to $picked; pick another folder");
        return;
      }
      app.settings.offlineDir = picked;
      app.toast('Keeping songs in $picked');
    }, failure: "Couldn't use that folder");
  }

  Future<void> _importBytes(BuildContext context, AppState app, Uint8List bytes, String from) async {
    final decoded = jsonDecode(utf8.decode(bytes));
    final incoming = asJson(decoded);
    final playlists = asJson(incoming['playlists']).length;
    final users = asJson(incoming['users']).length;
    if (!context.mounted) return;
    final ok = await confirm(
      context,
      title: 'Replace the library?',
      body:
          '$from has ${plural(playlists, 'playlist')} and ${plural(users, 'profile')}. '
          "It replaces what's in the app now (export first to keep a copy).",
      action: 'Replace',
    );
    if (!ok) return;
    app.library.replaceWith(decoded);
    app.toast('Imported the library');
  }

  Future<void> _import(BuildContext context, AppState app) async {
    await attempt(app, () async {
      final file = await FilePicker.pickFile(dialogTitle: 'Import a Paattu library', type: FileType.any);
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (!context.mounted) return;
      await _importBytes(context, app, bytes, file.name);
    }, failure: "Couldn't import");
  }

  @override
  Widget build(BuildContext context) => LibraryBuilder(
    builder: (context, app) {
      final settings = app.settings;
      final theme = Theme.of(context);
      final desktop = desktopLibrary();
      final sound = settings.sound;
      return Scaffold(
        appBar: AppBar(title: const Text('Settings')),
        body: ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            const SectionHeader('Theme'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: LayoutBuilder(builder: (context, box) {
                final minimum = 30 + MediaQuery.textScalerOf(context).scale(13) * 8.5;
                final columns = ((box.maxWidth + 10) / (minimum + 10)).floor().clamp(1, themes.length);
                final width = (box.maxWidth - (columns - 1) * 10) / columns;
                return Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final t in themes)
                      SizedBox(width: width, child: _ThemeSwatch(
                        theme: t, selected: settings.theme.id == t.id, onTap: () => settings.themeId = t.id,
                      )),
                  ],
                );
              }),
            ),
            const SectionHeader('Sound'),
            GlassGroup(
              children: [
                ListTile(
                  leading: Icon(Icons.equalizer, color: sound.on ? theme.colorScheme.primary : null),
                  title: const Text('Equaliser, tone and speed'),
                  subtitle: Text(sound.summary),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => openSound(context),
                ),
              ],
            ),
            const SectionHeader('Playback'),
            GlassGroup(
              children: [
                CastButton(app.player, tile: true),
                if (theme.platform == TargetPlatform.android)
                  SwitchListTile(
                    secondary: const Icon(Icons.volume_down_outlined),
                    title: const Text('Balance song volume'),
                    subtitle: const Text('Turn down louder songs as tracks change'),
                    value: settings.balanceVolume,
                    onChanged: (on) => settings.balanceVolume = on,
                  ),
                ListTile(
                  leading: const Icon(Icons.compare_arrows),
                  title: const Text('Crossfade'),
                  subtitle: Text(
                    settings.crossfade == 0
                        ? 'Off: each song starts as the last one ends'
                        : 'Each song fades into the next over ${plural(settings.crossfade, 'second')}',
                  ),
                ),
                Slider(
                  value: settings.crossfade.toDouble(),
                  max: 12,
                  divisions: 12,
                  label: settings.crossfade == 0 ? 'Off' : '${settings.crossfade} s',
                  onChanged: (v) => settings.crossfade = v.round(),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.radio),
                  title: const Text('Auto radio'),
                  subtitle: const Text('When the songs you picked run out, carry on with songs like them'),
                  value: settings.autoRadio,
                  onChanged: (on) => settings.autoRadio = on,
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.tune),
                  title: const Text('Learn from listening time'),
                  subtitle: const Text('Use how much of each song you hear to refine radio and mixes'),
                  value: settings.learnFromSkips,
                  onChanged: (on) => settings.learnFromSkips = on,
                ),
                ListTile(
                  leading: const Icon(Icons.insights),
                  title: const Text('What the radio learned'),
                  subtitle: const Text('Your most skipped songs, singers, composers and films'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () =>
                      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TastePage())),
                ),
                if (Platform.isAndroid)
                  FutureBuilder<bool>(
                    future: androidBatteryExempt(),
                    builder: (context, exempt) => ListTile(
                      leading: const Icon(Icons.battery_saver_outlined),
                      title: const Text('Play with the screen locked'),
                      subtitle: Text(
                        exempt.data == false
                            ? "This phone's battery saving may stop the music when the screen locks. "
                                  'Tap to let Paattu run in the background'
                            : 'Paattu is let run in the background',
                      ),
                      onTap: exempt.data == false ? androidAskBatteryExempt : null,
                    ),
                  ),
                if (Platform.isAndroid)
                  SwitchListTile(
                    secondary: const Icon(Icons.light_mode_outlined),
                    title: const Text('Keep the screen on'),
                    subtitle: const Text('While Paattu is open in front; the screen sleeps as usual otherwise'),
                    value: settings.screenAwake,
                    onChanged: (on) => settings.screenAwake = on,
                  ),
                ListTile(
                  leading: const Icon(Icons.history),
                  title: const Text('Forget what I played'),
                  subtitle: const Text('The play history the daily, weekly and monthly playlists are made from'),
                  onTap: () async {
                    if (await confirm(
                      context,
                      title: 'Forget the play history?',
                      body: 'The playlists made for you start again from your favourites.',
                      action: 'Forget',
                    )) {
                      app.history.clear();
                      app.toast('Forgot the play history');
                    }
                  },
                ),
              ],
            ),
            const SectionHeader('Home layout'),
            GlassGroup(children: [
              for (final discover in [true, false])
                ListTile(
                  leading: Icon(discover ? Icons.explore_outlined : Icons.dashboard_outlined),
                  title: Text(discover ? 'Discover' : 'Classic'),
                  subtitle: Text(discover ? 'Personal picks, new finds and fresh releases' : 'Mixes, charts and your playlists'),
                  trailing: Icon(settings.discoverHome == discover ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                  onTap: () => settings.discoverHome = discover,
                ),
            ]),
            if (Platform.isAndroid && !onTv) ...[
              const SectionHeader('Lock screen player'),
              GlassGroup(children: [
                const ListTile(
                  title: Text('Android controls are always available'),
                  subtitle: Text('Anyone holding your locked phone can see the song and control playback. To revoke background access, turn off Paattu in Android’s Display over other apps settings.'),
                ),
                LockThemePicker(selected: settings.lockPlayer, onChanged: (id) => settings.lockPlayer = id),
                if (settings.lockPlayer != 'system')
                  _ControlChoice<LockButtons>('Lock screen buttons', Icons.skip_next_rounded,
                    LockButtons.values, settings.lockButtons, (v) => v.label, (v) => settings.lockButtons = v),
                if (settings.lockPlayer != 'system')
                  SwitchListTile(
                    secondary: const Icon(Icons.lock_clock_outlined),
                    title: const Text('Automatically show player when locked'),
                    subtitle: const Text('While music plays. Turn on background access below to use it from other apps.'),
                    value: settings.autoCassette,
                    onChanged: (on) => settings.autoCassette = on,
                  ),
                if (settings.autoCassette) const CassetteAccessTile(),
                if (settings.lockPlayer != 'system')
                  SwitchListTile(
                    secondary: const Icon(Icons.blur_on),
                    title: const Text('Blurred video behind player'),
                    subtitle: Text(settings.saveData
                        ? 'Using album art while data saver is on.'
                        : !settings.videoBackground || settings.videoBlur == 0
                            ? 'Enable Video in the background and increase Video blur to use this.'
                            : 'On Android 12 or later, the visible player may search YouTube by song and artist. Uses extra data. Turn off for artwork only.'),
                    value: settings.cassetteVideo,
                    onChanged: (on) => settings.cassetteVideo = on,
                  ),
                if (settings.lockPlayer != 'system')
                  ListTile(
                    leading: const Icon(Icons.play_circle_outline),
                    title: Text('Open ${Settings.lockThemes[settings.lockPlayer]}'),
                    subtitle: const Text('Also in the current song’s More menu'),
                    onTap: () => openCassette(app),
                  ),
              ]),
            ],
            const SectionHeader('Playback controls'),
            GlassGroup(children: [
              if (settings.controlPanel != ControlPanel.original)
                ExcludeSemantics(child: IgnorePointer(child: TransportBar(
                  panel: settings.controlPanel, pulse: settings.playPulse, dots: settings.modeDots,
                  shuffle: true, repeat: AudioServiceRepeatMode.one, playing: false, loading: false,
                  toggle: () async {}, previous: () {}, next: () {}, mix: () {}, loop: () {},
                ))),
              _ControlChoice<ControlPanel>('Now Playing bar', Icons.tune_rounded,
                ControlPanel.values, settings.controlPanel, (v) => v.label, (v) => settings.controlPanel = v),
              _ControlChoice<PlayPulse>('Play and pause animation', Icons.graphic_eq,
                PlayPulse.values, settings.playPulse, (v) => v.label, (v) => settings.playPulse = v),
              if (settings.controlPanel != ControlPanel.original)
                SwitchListTile(
                  title: const Text('Shuffle and repeat dots'),
                  subtitle: const Text('Mark active modes with a dot as well as colour'),
                  value: settings.modeDots, onChanged: (v) => settings.modeDots = v),
            ]),
            const SectionHeader('Now Playing'),
            GlassGroup(
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.smart_display_outlined),
                  title: const Text('Video mode'),
                  subtitle: Text(
                    "Shows the song's video and plays its own sound, so the singing matches the lips "
                    '(${settings.saveData ? 'about 3' : 'about 10'} MB a minute; songs without one play as usual). '
                    'Also the Audio | Video switch at the top of Now Playing',
                  ),
                  value: settings.videoMode,
                  onChanged: (on) => settings.videoMode = on,
                ),
                for (final style in NowPlayingStyle.values)
                  ListTile(
                    leading: Icon(
                      settings.nowPlayingStyle == style ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                      color: settings.nowPlayingStyle == style ? theme.colorScheme.primary : null,
                    ),
                    title: Text(style == NowPlayingStyle.cover ? '${style.label} (the usual)' : style.label),
                    subtitle: Text(style.description),
                    trailing: Icon(switch (style) {
                      NowPlayingStyle.cover => Icons.crop_original,
                      NowPlayingStyle.video => Icons.movie_outlined,
                      NowPlayingStyle.full => Icons.panorama_outlined,
                      NowPlayingStyle.record => Icons.album_outlined,
                      NowPlayingStyle.scene => Icons.movie_filter_outlined,
                    }),
                    onTap: () => settings.nowPlayingStyle = style,
                  ),
                SwitchListTile(
                  secondary: const Icon(Icons.view_in_ar_outlined),
                  title: const Text('Cover in 3D'),
                  subtitle: Text(
                    "Gives the picture depth, what's in it gliding as you "
                    '${Platform.isAndroid ? 'move the phone' : 'move the pointer over it'} '
                    '(the Cover and Video first looks)',
                  ),
                  value: settings.coverDepth,
                  onChanged: (on) => settings.coverDepth = on,
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.palette_outlined),
                  title: const Text('Colours from the cover'),
                  subtitle: const Text(
                    "Now Playing and the bar at the bottom take their colours from the song's cover",
                  ),
                  value: settings.coverColors,
                  onChanged: (on) => settings.coverColors = on,
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.movie_filter_outlined),
                  title: const Text('Video in the background'),
                  subtitle: const Text(
                    "A silent bit of the song's video, kept in time with it "
                    '(about 1 MB a minute)',
                  ),
                  value: settings.videoBackground,
                  onChanged: (on) => settings.videoBackground = on,
                ),
                ListTile(
                  enabled: settings.videoBackground,
                  leading: const Icon(Icons.blur_on),
                  title: const Text('Video blur'),
                  subtitle: Text(switch (settings.videoBlur) {
                    0 => 'None: the video is sharp',
                    < 25 => 'A little (${settings.videoBlur})',
                    < 60 => 'Soft (${settings.videoBlur})',
                    _ => 'Heavy (${settings.videoBlur})',
                  }),
                ),
                Slider(
                  value: settings.videoBlur.toDouble(),
                  max: 100,
                  divisions: 20,
                  label: '${settings.videoBlur}',
                  onChanged: settings.videoBackground ? (v) => settings.videoBlur = v.round() : null,
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.info_outline),
                  title: const Text('About the song'),
                  subtitle: const Text('A bar above Up next: the film and year, singers and music, language and label'),
                  value: settings.songInfo,
                  onChanged: (on) => settings.songInfo = on,
                ),
              ],
            ),
            const SectionHeader('Lyrics'),
            GlassGroup(
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.lyrics_outlined),
                  title: const Text('Lyrics over the cover'),
                  subtitle: const Text(
                    "The line being sung, at the top of the cover, from LRCLIB or YouTube Music. "
                    'Tap them for all the words',
                  ),
                  value: settings.lyricsShown,
                  onChanged: (on) => settings.lyricsShown = on,
                ),
                for (final effect in LyricEffect.values)
                  ListTile(
                    enabled: settings.lyricsShown,
                    leading: Icon(
                      settings.lyricEffect == effect ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                      color: settings.lyricEffect == effect ? theme.colorScheme.primary : null,
                    ),
                    title: Text(effect == LyricEffect.pop ? '${effect.label} (the usual)' : effect.label),
                    subtitle: Text(effect.description),
                    onTap: () => settings.lyricEffect = effect,
                  ),
                SwitchListTile(
                  secondary: const Icon(Icons.gradient),
                  title: const Text("The cover's colours in the words"),
                  subtitle: const Text('A gradient of the colours of the cover moving slowly through the letters'),
                  value: settings.lyricGradient,
                  onChanged: settings.lyricsShown ? (on) => settings.lyricGradient = on : null,
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.translate),
                  title: const Text('In English letters too'),
                  subtitle: const Text(
                    'Malayalam, Tamil, Hindi, Telugu and Kannada words, and under them how they sound '
                    '(thelimaanam, kaadhal)',
                  ),
                  value: settings.lyricsTransliterated,
                  onChanged: settings.lyricsShown ? (on) => settings.lyricsTransliterated = on : null,
                ),
              ],
            ),
            const SectionHeader('Music from'),
            GlassGroup(
              children: [
                for (final source in [...searchSites, 'all'])
                  ListTile(
                    leading: Icon(
                      settings.musicFrom == source ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                      color: settings.musicFrom == source ? theme.colorScheme.primary : null,
                    ),
                    title: Text(source == 'all' ? 'Every site' : siteName(source)),
                    subtitle: Text(switch (source) {
                      'youtube' => 'Nearly everything, Opus around 130–160 kbps',
                      'jiosaavn' => 'Film albums from the labels, mostly 320 kbps AAC',
                      'soundcloud' => 'Covers, remixes and independent artists',
                      _ => 'All three at once, each song once',
                    }),
                    onTap: () => settings.musicFrom = source,
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                  child: Text(
                    "A song that won't play is looked for on the other sites.",
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ),
                SwitchListTile(
                  title: const Text('Save data'),
                  subtitle: const Text(
                    "Stream JioSaavn songs at 128 kbps instead of 320, and don't download the next songs ahead",
                  ),
                  value: settings.saveData,
                  onChanged: (on) {
                    settings.saveData = on;
                    jiosaavnSaveData = on;
                  },
                ),
              ],
            ),
            const SectionHeader('Charts'),
            GlassGroup(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text("Home shows the week's charts in these languages", style: theme.textTheme.bodyMedium),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final language in chartLanguages)
                            FilterChip(
                              label: Text(language),
                              selected: settings.chartLanguages.contains(language),
                              onSelected: (on) => settings.chartLanguages = [
                                for (final l in chartLanguages)
                                  if (l == language ? on : settings.chartLanguages.contains(l)) l,
                              ],
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SectionHeader('On this device'),
            GlassGroup(
              children: [
                ListenableBuilder(
                  listenable: app.offline,
                  builder: (context, _) => ListTile(
                    leading: const Icon(Icons.download_for_offline_outlined),
                    title: const Text('Songs kept offline'),
                    subtitle: Text(
                      app.offline.count == 0
                          ? 'Nothing kept yet'
                          : '${plural(app.offline.count, 'song')} · '
                                '${formatBytes(app.offline.totalBytes)}',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () =>
                        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const OfflinePage())),
                  ),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.save_alt),
                  title: const Text('Keep the songs you listen to'),
                  subtitle: const Text(
                    'A song you play properly is kept, so it plays with no internet '
                    'and no data next time',
                  ),
                  value: settings.offlineAutoSave,
                  onChanged: (on) => settings.offlineAutoSave = on,
                ),
                ListTile(
                  leading: const Icon(Icons.folder_outlined),
                  title: const Text('Folder'),
                  subtitle: Text(app.offline.path),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _pickFolder(app),
                ),
                if (settings.offlineDir.isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.folder_off_outlined),
                    title: const Text("Use the app's own folder"),
                    onTap: () {
                      settings.offlineDir = '';
                      app.toast('Keeping songs in the app\'s own folder');
                    },
                  ),
                _SpaceAllowed(app: app),
              ],
            ),
            const SectionHeader('Sync between devices'),
            if (app.brahma case final brahma?) _BrahmaSyncTiles(app: app, brahma: brahma),
            _ListenBrainzTiles(app: app),
            const SectionHeader('Library'),
            GlassGroup(
              children: [
                ListTile(
                  leading: const Icon(Icons.upload_file),
                  title: const Text('Export the library'),
                  subtitle: const Text('A library.json the desktop Paattu and other devices can import'),
                  onTap: () => _export(context, app),
                ),
                ListTile(
                  leading: const Icon(Icons.download),
                  title: const Text('Import a library'),
                  subtitle: const Text(
                    "From the desktop Paattu (~/.local/share/paattu/library.json) or another device",
                  ),
                  onTap: () => _import(context, app),
                ),
                if (desktop != null)
                  ListTile(
                    leading: const Icon(Icons.computer),
                    title: const Text('Use the desktop Paattu library'),
                    subtitle: Text(desktop.path),
                    onTap: () => attempt(app, () async {
                      final bytes = await desktop.readAsBytes();
                      if (!context.mounted) return;
                      await _importBytes(context, app, bytes, 'The desktop library');
                    }, failure: "Couldn't import"),
                  ),
              ],
            ),
            const SectionHeader('Problem log'),
            GlassGroup(
              children: [
                ListTile(
                  leading: const Icon(Icons.bug_report_outlined),
                  title: const Text('Save the problem log'),
                  subtitle: const Text('What Paattu tried and what went wrong: attach it to a bug report'),
                  onTap: () => _saveLog(app),
                ),
                ListTile(
                  leading: const Icon(Icons.copy),
                  title: const Text('Copy it'),
                  onTap: () => attempt(app, () async {
                    await Clipboard.setData(ClipboardData(text: await problemLog.text()));
                    app.toast('Copied the problem log');
                  }, failure: "Couldn't copy it"),
                ),
                ListTile(
                  leading: const Icon(Icons.article_outlined),
                  title: const Text('Read it'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const _LogPage())),
                ),
                ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: const Text('Clear it'),
                  onTap: () async {
                    final ok = await confirm(
                      context,
                      title: 'Clear the problem log?',
                      body: 'It starts again empty.',
                      action: 'Clear',
                    );
                    if (ok) await attempt(app, problemLog.clear, failure: "Couldn't clear it");
                  },
                ),
              ],
            ),
            const SectionHeader('About'),
            GlassGroup(
              children: [
                ListTile(
                  leading: const Icon(Icons.info_outline),
                  title: Text('Paattu $appVersion'),
                  subtitle: Text(
                    'Malayalam & Tamil music from YouTube, JioSaavn and SoundCloud. MIT licence.',
                    style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ),
                _UpdateTile(app: app),
                ListTile(
                  leading: const Icon(Icons.history_toggle_off),
                  title: const Text('Go back to an earlier version'),
                  subtitle: const Text('When this one misbehaves: your library, plays and settings stay'),
                  onTap: () => _goBack(context, app),
                ),
                ListTile(
                  leading: const Icon(Icons.code),
                  title: const Text('Source code and releases'),
                  subtitle: const Text(repoUrl),
                  onTap: () => fire(launchUrl(Uri.parse(repoUrl), mode: LaunchMode.externalApplication)),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}

class LockThemePicker extends StatelessWidget {
  const LockThemePicker({super.key, required this.selected, required this.onChanged});
  final String selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const options = {'system': 'Android only', ...Settings.lockThemes};
    return Column(children: [
      for (final entry in options.entries)
        Builder(builder: (context) {
          final id = entry.key;
          final (icon, background, ink, detail) = switch (id) {
            'pocket' => (Icons.speaker_rounded, 0xff292a30, 0xffffc531, 'Vertical tape · amber reels'),
            'schematic' => (Icons.speed_rounded, 0xfff6f6f2, 0xffbc400a, 'Precision dial · track progress'),
            'vinyl' => (Icons.album_rounded, 0xff13272c, 0xfff5a244, 'Spinning record · moving tonearm'),
            'graphite' => (Icons.settings_input_component, 0xff24252b, 0xffffda75, 'Charcoal shell · gold details'),
            'silver' => (Icons.settings_input_component, 0xffe6e2f1, 0xff65418f, 'Brushed silver · violet details'),
            _ => (Icons.lock_outline, scheme.surfaceContainerHigh.toARGB32(),
                scheme.onSurface.toARGB32(), 'Use Android media controls'),
          };
          return Semantics(selected: selected == id, inMutuallyExclusiveGroup: true, child: ListTile(
            leading: Container(width: 44, height: 44,
              decoration: BoxDecoration(color: Color(background), borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: scheme.outlineVariant)),
              child: Icon(icon, color: Color(ink))),
            title: Text(entry.value),
            subtitle: Text(detail),
            trailing: Icon(selected == id ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                color: selected == id ? scheme.primary : scheme.onSurfaceVariant),
            onTap: () => onChanged(id),
          ));
        }),
    ]);
  }
}

class CassetteAccessTile extends StatefulWidget {
  const CassetteAccessTile({super.key, this.access = cassetteAccess, this.status = cassetteWakeStatus});
  final Future<String?> Function() status;
  final Future<bool> Function({required bool open}) access;

  @override
  State<CassetteAccessTile> createState() => _CassetteAccessTileState();
}

class _CassetteAccessTileState extends State<CassetteAccessTile> with WidgetsBindingObserver {
  bool? _granted;
  String? _status;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final request = ++_request;
    final allowed = await widget.access(open: false);
    final status = allowed ? await widget.status() : null;
    if (mounted && request == _request) {
      setState(() {
        _granted = allowed;
        _status = status;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListTile(
        leading: Icon(_granted == true ? Icons.check_circle_outline : Icons.open_in_new),
        title: Text(_granted == true ? 'Background access allowed' : 'Set up background access'),
        trailing: _granted == true ? IconButton(
          tooltip: 'Check last wake',
          icon: const Icon(Icons.refresh_rounded),
          onPressed: _refresh,
        ) : null,
        subtitle: Text(_granted == true
            ? switch (_status) {
                'idle' => 'Start a song to enable automatic display.',
                'shown' => 'The player received focus on the last wake.',
                'covered' => 'The player opened behind another window. Close any system dialog and try again.',
                'requested' => 'Android received the request but the player did not get focus. Check background restrictions for Paattu.',
                'blocked' || 'unavailable' || 'denied' => 'Android blocked background access. Tap to review access.',
                'unlocked' => 'No active lock screen detected. Wake with Power without unlocking.',
                'checking' => 'Checking the lock screen…',
                'cancelled' => 'Wake cancelled. Keep music playing and wake without unlocking.',
                _ => 'Waiting for a wake. Play a song, press Power to lock, then press Power again without unlocking.',
              }
            : 'In Android’s Display over other apps settings, choose Paattu and allow access. Otherwise Android controls appear when Paattu is in the background.'),
        onTap: () async {
          final opened = await widget.access(open: true);
          if (!opened && context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('In Android Settings, search for Display over other apps and select Paattu.'),
            ));
          }
        },
      );
}

/// Brahma sync (brahma/sync.dart): your Brahma account carries the songs
/// played here to your other devices, encrypted end to end and private. Off
/// until turned on; then Brahma's own card signs in, adds devices and syncs.
class _BrahmaSyncTiles extends StatelessWidget {
  const _BrahmaSyncTiles({required this.app, required this.brahma});
  final AppState app;
  final BrahmaSync brahma;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: brahma,
    builder: (context, _) {
      final muted = Theme.of(context).colorScheme.onSurfaceVariant;
      if (!brahma.ready || !app.settings.brahmaSync) {
        return GlassGroup(
          children: [
            ListTile(
              leading: const Icon(Icons.cloud_sync_outlined),
              title: const Text('Sync with your Brahma account'),
              subtitle: Text(
                brahma.opening
                    ? 'Starting…'
                    : brahma.problem != null
                    ? "Couldn't start: ${brahma.problem}"
                    : 'Songs you play here show up on your other devices, and theirs here: '
                          'history, made-for-you playlists and the radio follow you. '
                          'Private and encrypted on the device first',
              ),
              trailing: brahma.opening
                  ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.chevron_right),
              onTap: brahma.opening ? null : () => fire(brahma.turnOn()),
            ),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: SyncCard()),
          GlassGroup(
            children: [
              ListTile(
                leading: const Icon(Icons.cloud_off_outlined),
                title: const Text('Turn off Brahma sync here'),
                subtitle: Text('Your plays stay here and on your other devices', style: TextStyle(color: muted)),
                onTap: () async {
                  if (await confirm(
                    context,
                    title: 'Turn off Brahma sync?',
                    body: 'This device signs out of your Brahma account and stops sending its plays. '
                        'Nothing is deleted.',
                    action: 'Turn off',
                  )) {
                    await attempt(app, brahma.turnOff, failure: "Couldn't turn it off");
                  }
                },
              ),
            ],
          ),
        ],
      );
    },
  );
}

/// Scrobbling to ListenBrainz, which carries plays between devices
/// (listenbrainz.dart): connect with a token, sync now, disconnect.
class _ListenBrainzTiles extends StatelessWidget {
  const _ListenBrainzTiles({required this.app});
  final AppState app;

  Future<void> _connect(BuildContext context) async {
    final token = await showDialog<String>(context: context, builder: (_) => const _TokenDialog());
    if (token == null || token.trim().isEmpty) return;
    await attempt(app, () async {
      final user = await app.listenBrainz.connect(token);
      app.toast(
        app.listenBrainz.problem == null
            ? 'Scrobbling to ListenBrainz as $user'
            : 'Connected as $user, but the sync failed: ${app.listenBrainz.problem}',
      );
    }, failure: "Couldn't connect");
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app.listenBrainz,
    builder: (context, _) {
      final lb = app.listenBrainz;
      final muted = Theme.of(context).colorScheme.onSurfaceVariant;
      if (!lb.connected) {
        return GlassGroup(
          children: [
            ListTile(
              leading: const Icon(Icons.sync),
              title: const Text('Scrobble to ListenBrainz'),
              subtitle: const Text(
                'Songs you play here and on your other devices (the desktop Paattu too) '
                'show up in each one\'s history, made-for-you playlists and mixes. '
                'Your listening history on ListenBrainz is public',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _connect(context),
            ),
          ],
        );
      }
      final synced = lb.lastSynced;
      final when = synced == 0 ? 'not yet' : _ago(DateTime.fromMillisecondsSinceEpoch(synced * 1000));
      return GlassGroup(
        children: [
          ListTile(
            leading: const Icon(Icons.sync),
            title: Text('Scrobbling as ${app.settings.listenBrainzUser}'),
            subtitle: Text(
              lb.syncing
                  ? 'Syncing…'
                  : lb.problem != null
                  ? 'Last sync failed: ${lb.problem}'
                  : 'Last synced $when. Tap to sync now',
            ),
            trailing: lb.syncing
                ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : null,
            onTap: lb.syncing
                ? null
                : () async {
                    final added = await lb.sync();
                    if (lb.problem == null) {
                      app.toast(added == 0 ? 'Up to date' : '${plural(added, 'play')} came in from your other devices');
                    }
                  },
          ),
          ListTile(
            leading: const Icon(Icons.link_off),
            title: const Text('Stop scrobbling'),
            subtitle: Text('Your listens stay on ListenBrainz', style: TextStyle(color: muted)),
            onTap: () async {
              if (await confirm(
                context,
                title: 'Stop scrobbling?',
                body: 'Paattu forgets the token. Your listens stay on ListenBrainz.',
                action: 'Stop',
              )) {
                lb.disconnect();
              }
            },
          ),
        ],
      );
    },
  );
}

/// "just now", "5 minutes ago", "3 hours ago", "2 days ago".
String _ago(DateTime then) {
  final gone = DateTime.now().difference(then);
  if (gone.inMinutes < 1) return 'just now';
  if (gone.inHours < 1) return '${plural(gone.inMinutes, 'minute')} ago';
  if (gone.inDays < 1) return '${plural(gone.inHours, 'hour')} ago';
  return '${plural(gone.inDays, 'day')} ago';
}

class _TokenDialog extends StatefulWidget {
  const _TokenDialog();

  @override
  State<_TokenDialog> createState() => _TokenDialogState();
}

class _TokenDialogState extends State<_TokenDialog> {
  final _token = TextEditingController();

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Connect ListenBrainz'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Paste your user token from your ListenBrainz settings. '
          'Songs you play properly are sent there, and so are the plays already in this device\'s history. '
          'Your listening history on ListenBrainz is public.',
        ),
        TextButton.icon(
          icon: const Icon(Icons.open_in_new, size: 18),
          label: const Text('listenbrainz.org/settings'),
          onPressed: () => fire(launchUrl(Uri.parse(listenBrainzTokenPage), mode: LaunchMode.externalApplication)),
        ),
        TextField(
          controller: _token,
          autofocus: true,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'User token'),
          onSubmitted: (text) => Navigator.of(context).pop(text),
        ),
      ],
    ),
    actions: [
      TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.of(context).pop(_token.text), child: const Text('Connect')),
    ],
  );
}

class _ThemeSwatch extends StatelessWidget {
  const _ThemeSwatch({required this.theme, required this.selected, required this.onTap});
  final PaattuTheme theme;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: theme.description,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
            padding: EdgeInsets.all(selected ? 9.5 : 11),
          decoration: BoxDecoration(
            color: theme.background,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: selected ? scheme.primary : scheme.outlineVariant, width: selected ? 2.5 : 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  for (final c in [theme.accent, theme.highlight, theme.surface])
                    Container(
                      width: 18,
                      height: 18,
                      margin: const EdgeInsets.only(right: 4),
                      decoration: BoxDecoration(
                        color: c,
                        shape: BoxShape.circle,
                        border: Border.all(color: theme.muted.withValues(alpha: 0.4)),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                theme.name,
                style: TextStyle(color: theme.foreground, fontWeight: FontWeight.w600, fontSize: 13),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The problem log to read, newest at the bottom.
class _LogPage extends StatelessWidget {
  const _LogPage();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Problem log')),
      body: FutureBuilder<String>(
        future: problemLog.text(),
        builder: (context, snapshot) {
          final text = snapshot.data;
          if (text == null) return const Center(child: CircularProgressIndicator());
          if (text.trim().isEmpty) return const Center(child: Text('Nothing logged yet'));
          return SingleChildScrollView(
            reverse: true,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            child: SelectableText(
              text,
              style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace', height: 1.4),
            ),
          );
        },
      ),
    );
  }
}

/// Looking for a newer Paattu, and installing it when there is one.
/// How much room kept songs may take. The limit is set when the slider is
/// let go (a moment after the last press, with the arrow keys), and one that
/// would take kept songs off asks first: dragging past a small limit on the
/// way to a big one, or to "No limit", takes nothing.
class _SpaceAllowed extends StatefulWidget {
  const _SpaceAllowed({required this.app});
  final AppState app;

  @override
  State<_SpaceAllowed> createState() => _SpaceAllowedState();
}

class _SpaceAllowedState extends State<_SpaceAllowed> {
  int? _moving;
  Timer? _settle;

  @override
  void dispose() {
    _settle?.cancel();
    super.dispose();
  }

  Future<void> _set(int mb) async {
    final settings = widget.app.settings, kept = widget.app.offline.totalBytes;
    if (mb > 0 && kept > mb << 20 && mb != settings.offlineLimitMb) {
      final ok = await confirm(
        context,
        title: 'Take kept songs off?',
        body: '${formatBytes(kept)} of songs are kept. To fit in ${formatBytes(mb << 20)}, '
            'the ones played least recently are taken off this device.',
        action: 'Take them off',
      );
      if (!mounted) return;
      if (!ok) return setState(() => _moving = null);
    }
    settings.offlineLimitMb = mb;
    setState(() => _moving = null);
  }

  @override
  Widget build(BuildContext context) {
    final mb = _moving ?? widget.app.settings.offlineLimitMb;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          leading: const Icon(Icons.sd_storage_outlined),
          title: const Text('Space allowed'),
          subtitle: Text(
            mb == 0
                ? 'No limit: songs are kept until you take them off'
                : '${formatBytes(mb << 20)} · the songs played least recently go first',
          ),
        ),
        Slider(
          value: mb.toDouble().clamp(0, _limitSliderMax),
          max: _limitSliderMax,
          divisions: _limitSliderMax ~/ 512,
          label: mb == 0 ? 'No limit' : formatBytes(mb << 20),
          onChanged: (v) {
            _settle?.cancel();
            setState(() => _moving = (v.round() ~/ 512) * 512);
          },
          onChangeEnd: (v) {
            _settle?.cancel();
            _settle = Timer(const Duration(milliseconds: 800), () => _set((v.round() ~/ 512) * 512));
          },
        ),
      ],
    );
  }
}

class _UpdateTile extends StatelessWidget {
  const _UpdateTile({required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) {
    final updates = app.updates;
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: updates,
      builder: (context, _) {
        final release = updates.available;
        final version = release?.version ?? '';
        final busy =
            updates.state == UpdateState.downloading ||
            updates.state == UpdateState.installing ||
            updates.state == UpdateState.checking;
        final asset = release?.installerFor(updates.platform, tv: onTv);
        final (title, subtitle) = switch (updates.state) {
          UpdateState.checking => ('Looking for a newer version…', ''),
          UpdateState.upToDate => ('Paattu $appVersion is the newest', ''),
          UpdateState.available => (
            'Update to $version',
            [if (asset != null && asset.size > 0) formatBytes(asset.size), 'From the releases on GitHub'].join(' · '),
          ),
          UpdateState.downloading => ('Downloading $version…', '${(updates.progress * 100).round()}%'),
          UpdateState.installing => ('Installing $version…', ''),
          UpdateState.ready => ('$version is ready', updates.problem),
          UpdateState.failed => ('Check for updates', updates.problem),
          UpdateState.idle => ('Check for updates', 'From the releases on GitHub'),
        };
        final found = updates.state == UpdateState.available || updates.state == UpdateState.ready;
        return ListTile(
          leading: Icon(switch (updates.state) {
            UpdateState.available || UpdateState.ready => Icons.system_update,
            UpdateState.failed => Icons.error_outline,
            _ => Icons.update,
          }, color: found ? scheme.primary : null),
          title: Text(title),
          subtitle: subtitle.isEmpty ? null : Text(subtitle, style: TextStyle(color: scheme.onSurfaceVariant)),
          trailing: busy
              ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : null,
          onTap: busy ? null : () => _tap(context),
        );
      },
    );
  }

  /// Ask GitHub, and offer what it finds.
  Future<void> _tap(BuildContext context) async {
    final updates = app.updates;
    if (updates.state == UpdateState.available && updates.available != null) {
      await offerUpdate(context, app, updates.available!);
      return;
    }
    await updates.check();
    switch (updates.state) {
      case UpdateState.upToDate:
        app.toast('Paattu $appVersion is the newest');
      case UpdateState.available:
        if (context.mounted) await offerUpdate(context, app, updates.available!);
      default:
        app.toast(updates.problem.isEmpty ? "Couldn't look for a newer version" : updates.problem);
    }
  }
}

/// What's new, and whether to download and install it.
Future<void> offerUpdate(BuildContext context, AppState app, Release release) async {
  final go = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text('Paattu ${release.version}'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 320),
        child: SingleChildScrollView(
          child: SelectableText(
            release.notes.trim().isEmpty ? 'A newer version of Paattu.' : release.notes.trim(),
            style: Theme.of(dialog).textTheme.bodyMedium?.copyWith(height: 1.5),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Not now')),
        FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Download and install')),
      ],
    ),
  );
  if (go != true) return;
  await app.updates.downloadAndInstall();
  if (!context.mounted) return;
  // Windows closes the app so the installer can replace it, and a phone hands
  // the APK to its own installer: neither comes back here. Linux says what
  // to do next.
  switch (app.updates.state) {
    case UpdateState.ready:
    case UpdateState.failed:
      final reason = app.updates.problem;
      app.toast(
        app.updates.state == UpdateState.ready
            ? reason
            : '${reason.isEmpty ? "Couldn't install it" : reason}. Get it from the releases page',
      );
    default:
      break;
  }
}

/// The earlier versions this device can go back to, and going back to the
/// one picked. Android won't install an older version over a newer one, so
/// on a phone or TV it opens that release's page instead, with what to do.
Future<void> _goBack(BuildContext context, AppState app) async {
  final updates = app.updates;
  final load = updates.earlier();
  final picked = await showDialog<Release>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: const Text('Go back to'),
      content: SizedBox(
        width: 360,
        child: FutureBuilder<List<Release>?>(
          future: load,
          builder: (context, found) {
            if (found.connectionState != ConnectionState.done) {
              return const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()));
            }
            final releases = found.data;
            if (releases == null || releases.isEmpty) {
              return Text(
                releases == null ? "Couldn't reach the releases on GitHub" : 'There is no earlier version for this device',
              );
            }
            return ListView(
              shrinkWrap: true,
              children: [
                for (final (i, r) in releases.indexed)
                  ListTile(
                    autofocus: i == 0,
                    title: Text('Paattu ${r.version}'),
                    subtitle: Text([
                      if (i == 0) 'The one before this',
                      r.prerelease ? 'Pre-release' : 'Stable',
                    ].join(' · ')),
                    onTap: () => Navigator.pop(dialog, r),
                  ),
              ],
            );
          },
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel'))],
    ),
  );
  if (picked == null || !context.mounted) return;
  final android = updates.platform == 'android';
  final go = await confirm(
    context,
    title: 'Go back to Paattu ${picked.version}?',
    body: android
        ? "Android won't put an older version over a newer one. Save your library first (Settings › Library › "
            'Export the library), then uninstall Paattu, install ${picked.installerFor('android', tv: onTv)?.name ?? 'the APK'} '
            'from the page that opens, and import the library again.'
        : 'Paattu downloads ${picked.version}, checks it and installs it over this one. Your library, plays and '
            'settings stay. As it starts, ${picked.version} may offer $appVersion or a newer one: "Not now" '
            'keeps ${picked.version}.',
    action: android ? 'Open the page' : 'Go back',
  );
  if (!go || !context.mounted) return;
  if (android) {
    fire(launchUrl(Uri.parse(picked.page.isEmpty ? releasePageUrl : picked.page), mode: LaunchMode.externalApplication));
    return;
  }
  problemLog.info('update: going back from $appVersion to ${picked.version}');
  // Not offered again as it starts (from 1.0.1 on, which reads this).
  app.settings.updateSkipped = appVersion;
  await updates.downloadAndInstall(release: picked);
  if (!context.mounted) return;
  if (updates.state == UpdateState.ready || updates.state == UpdateState.failed) {
    final reason = updates.problem;
    app.toast(
      updates.state == UpdateState.ready
          ? reason
          : '${reason.isEmpty ? "Couldn't install it" : reason}. Get it from the releases page',
    );
  }
}
