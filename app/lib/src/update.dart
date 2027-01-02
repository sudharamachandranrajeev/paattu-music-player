// A newer Paattu, found and installed from inside the app: the releases this
// project already publishes on GitHub — the same ones the README sends people
// to — so there's nothing extra to publish. Tag a version and the Release
// workflow builds the APK, the Windows installer and the Linux AppImage, with
// a SHA256SUMS.txt beside them.
//
// What is downloaded is checked against that SHA-256 before it is installed:
// installing a program is the one thing here worth being careful about, so a
// release that can't be checked isn't installed at all.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'device.dart';
import 'log.dart';
import 'save.dart';
import 'sources/http.dart' show browserAgent, httpClient;
import 'util.dart';

/// Where the app looks, and where it sends the person when it can't install.
// The list, not /releases/latest: that one passes over pre-releases, and
// every Paattu release is published as one, so it answered 404.
const releaseApiUrl = 'https://api.github.com/repos/sudharamachandranrajeev/paattu-music-player/releases?per_page=20';
const releasePageUrl = 'https://github.com/sudharamachandranrajeev/paattu-music-player/releases';

/// The file the releases publish their checksums in.
const checksumsName = 'SHA256SUMS.txt';

/// Android's installer is handed over through this (MainActivity.kt).
const updateChannel = MethodChannel('dev.paattu.paattu/update');

/// One file of a release.
class ReleaseAsset {
  const ReleaseAsset(this.name, this.url, {this.size = 0, this.digest = ''});

  final String name;
  final Uri url;
  final int size;

  /// GitHub's own checksum for it ("sha256:07412d…"), when it gave one.
  final String digest;

  /// The checksum without its "sha256:" in front, or empty.
  String get sha256 => digest.startsWith('sha256:') ? digest.substring(7) : '';
}

/// A published release, as far as this device cares.
class Release {
  const Release({
    required this.version,
    required this.assets,
    this.notes = '',
    this.page = '',
    this.prerelease = false,
  });

  factory Release.fromJson(Json json) => Release(
        version: asString(json['tag_name']).replaceFirst(RegExp(r'^[vV]'), ''),
        notes: asString(json['body']),
        page: asString(json['html_url']),
        prerelease: json['prerelease'] == true,
        assets: {
          for (final raw in asList(json['assets']).map(asJson))
            asString(raw['name']): ReleaseAsset(
              asString(raw['name']),
              Uri.parse(asString(raw['browser_download_url'])),
              size: toInt(raw['size']) ?? 0,
              digest: asString(raw['digest']),
            ),
        },
      );

  final String version;
  final String notes;
  final String page;
  final Map<String, ReleaseAsset> assets;

  /// Published as a pre-release (every one before 1.0.0 was).
  final bool prerelease;

  /// The file to install on this device, if the release has one for it.
  /// A TV takes the TV's build, or (in a release from before there was one)
  /// the phone's.
  ReleaseAsset? installerFor(String os, {bool tv = false}) {
    for (final suffix in [if (tv) installerSuffix(os, tv: true), installerSuffix(os)]) {
      if (suffix == null) continue;
      for (final asset in assets.values) {
        if (asset.name.endsWith(suffix)) return asset;
      }
    }
    return null;
  }

  /// The checksums file, when the release published one.
  ReleaseAsset? get checksums => assets[checksumsName];

  /// Kept in settings.json between runs, so the app can say what it found
  /// without asking GitHub again.
  Json toJson() => <String, dynamic>{
        'version': version,
        'notes': notes,
        'page': page,
        'assets': {
          for (final a in assets.values)
            a.name: <String, dynamic>{'url': a.url.toString(), 'size': a.size, 'digest': a.digest},
        },
      };

  factory Release.fromJsonKept(Json json) => Release(
        version: asString(json['version']),
        notes: asString(json['notes']),
        page: asString(json['page']),
        assets: {
          for (final entry in asJson(json['assets']).entries)
            entry.key: ReleaseAsset(
              entry.key,
              Uri.parse(asString(asJson(entry.value)['url'])),
              size: toInt(asJson(entry.value)['size']) ?? 0,
              digest: asString(asJson(entry.value)['digest']),
            ),
        },
      );
}

/// What the installer for [os] is called: 'android', 'windows' or 'linux'
/// ([tv]: Android TV's). Null for one Paattu can't install for (a phone's
/// other OS, the web).
String? installerSuffix(String os, {bool tv = false}) => switch (os) {
      'android' => tv ? '-android-tv.apk' : '-android.apk',
      'windows' => '-windows-x64-setup.exe',
      'linux' => '.AppImage',
      _ => null,
    };

/// The numbers of a version, "v0.7.10" → [0, 7, 10]. A part that isn't a
/// number counts as 0, and anything after a '-' (a pre-release) is dropped.
List<int> versionParts(String version) {
  final plain = version.trim().replaceFirst(RegExp(r'^[vV]'), '').split('-').first;
  return [for (final part in plain.split('.')) int.tryParse(part.trim()) ?? 0];
}

/// Whether [candidate] is newer than [current], part by part, so 0.10.0 beats
/// 0.9.9 the way a person reads it.
bool isNewerVersion(String candidate, String current) {
  final a = versionParts(candidate), b = versionParts(current);
  for (var i = 0; i < (a.length > b.length ? a.length : b.length); i++) {
    final x = i < a.length ? a[i] : 0;
    final y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}

/// Where the updater has got to.
enum UpdateState { idle, checking, upToDate, available, downloading, ready, installing, failed }

class UpdateManager extends ChangeNotifier {
  UpdateManager({required this.currentVersion, required this.dir, this.os = ''});

  /// What this build says it is.
  final String currentVersion;

  /// Where downloads go.
  final Directory dir;

  /// The OS to pick an installer for (empty for the one it's running on).
  final String os;

  String get platform => os.isEmpty ? Platform.operatingSystem : os;

  UpdateState state = UpdateState.idle;

  /// The newer release found, when there is one.
  Release? available;

  /// What went wrong, in plain words.
  String problem = '';

  /// How much of the download has arrived, 0 to 1.
  double progress = 0;

  /// The checked file, once it's downloaded.
  File? downloaded;

  /// Prefer compatible files. If the feed contains none, keep the newest
  /// release so check() can distinguish a missing installer from a network error.
  Future<Release?> latest() async {
    final list = await _releases();
    return newestRelease(list, os: platform, tv: onTv) ?? newestRelease(list);
  }

  /// The versions before this one that have a file for this device, newest
  /// first, to go back to when this one misbehaves. Null when GitHub
  /// couldn't be read.
  Future<List<Release>?> earlier() async {
    final list = await _releases();
    return list == null ? null : earlierReleases(list, currentVersion, platform, tv: onTv);
  }

  /// GitHub's list of releases (the newest 20), or null.
  Future<Object?> _releases() async {
    final response = await httpClient
        .get(Uri.parse(releaseApiUrl),
            headers: {'User-Agent': browserAgent, 'Accept': 'application/vnd.github+json'})
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      problemLog.warn('update: GitHub said ${response.statusCode} about the releases');
      return null;
    }
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  /// Look for a newer version. [quiet] keeps an "up to date" or a failure to
  /// itself, for the check at start-up.
  Future<void> check({bool quiet = false}) async {
    // Not over a download or an install going on (going back, say).
    if (state == UpdateState.downloading || state == UpdateState.installing) return;
    state = UpdateState.checking;
    problem = '';
    notifyListeners();
    Release? release;
    try {
      release = await latest();
    } catch (error) {
      problem = errorText(error);
    }
    if (release == null) {
      state = UpdateState.failed;
      problem = problem.isEmpty ? "couldn't reach the releases" : problem;
      if (!quiet) problemLog.warn('update: $problem');
      notifyListeners();
      return;
    }
    if (!isNewerVersion(release.version, currentVersion)) {
      available = null;
      state = UpdateState.upToDate;
      notifyListeners();
      return;
    }
    if (release.installerFor(platform, tv: onTv) == null) {
      state = UpdateState.failed;
      problem = 'the new version has no file for this device';
      notifyListeners();
      return;
    }
    available = release;
    state = UpdateState.available;
    problemLog.info('update: ${release.version} is out (this is $currentVersion)');
    notifyListeners();
  }

  /// Download the new version (or [release], an earlier one to go back to),
  /// check it, and install it.
  Future<bool> downloadAndInstall({Release? release}) async {
    release ??= available;
    final asset = release?.installerFor(platform, tv: onTv);
    if (release == null || asset == null) {
      state = UpdateState.failed;
      problem = 'nothing to install';
      notifyListeners();
      return false;
    }
    // What the tile says while it downloads and installs.
    available = release;
    state = UpdateState.downloading;
    progress = 0;
    problem = '';
    notifyListeners();
    try {
      await dir.create(recursive: true);
      // The last one's file goes: the folder holds one download at most.
      await for (final old in dir.list()) {
        await old.delete(recursive: true).then((_) {}, onError: (Object _) {});
      }
      final target = File('${dir.path}${Platform.pathSeparator}${asset.name}');
      await _download(asset, target);
      await _verify(asset, release, target);
      downloaded = target;
      state = UpdateState.installing;
      notifyListeners();
      await install(target);
      if (platform == 'android') {
        // Handed to the phone's installer: if that's cancelled, the tile is
        // there to try again.
        final newer = isNewerVersion(release.version, currentVersion);
        available = newer ? release : null;
        state = newer ? UpdateState.available : UpdateState.idle;
        notifyListeners();
      }
      return true;
    } catch (error) {
      state = UpdateState.failed;
      problem = errorText(error);
      problemLog.error('update: ${asset.name}', error);
      notifyListeners();
      return false;
    }
  }

  Future<void> _download(ReleaseAsset asset, File target) async {
    final request = await httpClient
        .send(http.Request('GET', asset.url)..headers['User-Agent'] = browserAgent)
        .timeout(const Duration(seconds: 30));
    if (request.statusCode != 200) {
      unawaited(request.stream.listen(null).cancel());
      throw SourceException('the download said ${request.statusCode}');
    }
    // The server may not say how big it is; the release's own size then.
    final said = request.contentLength ?? 0;
    final total = said > 0 ? said : asset.size;
    final part = File('${target.path}.part');
    final sink = part.openWrite();
    var got = 0;
    try {
      await for (final bytes in request.stream.timeout(const Duration(seconds: 60))) {
        sink.add(bytes);
        got += bytes.length;
        if (total > 0) {
          final now = got / total;
          // Only tell the screen when it has actually moved.
          if ((now - progress) > 0.01 || got >= total) {
            progress = now.clamp(0.0, 1.0);
            notifyListeners();
          }
        }
      }
      await sink.close();
      await part.rename(target.path);
    } catch (error) {
      await sink.close().catchError((Object _) {});
      await part.delete().then((_) {}, onError: (Object _) {});
      rethrow;
    }
    if (got == 0) throw SourceException('the download sent nothing');
    problemLog.info('update: downloaded ${asset.name} (${got ~/ 1024} KB)');
  }

  /// Check the file against the SHA-256 the release publishes, so a broken or
  /// meddled-with download isn't installed. No checksum anywhere means no
  /// install: the person can get it from the releases page instead.
  Future<void> _verify(ReleaseAsset asset, Release release, File file) async {
    final expected = (await _publishedChecksums(release))[asset.name] ?? asset.sha256;
    if (expected.isEmpty) {
      await file.delete().then((_) {}, onError: (Object _) {});
      throw SourceException('the release published no checksum, so Paattu won\'t install it');
    }
    // The file is hashed as it is read, so a big APK isn't held in memory.
    final actual = (await sha256.bind(file.openRead()).first).toString();
    if (actual.toLowerCase() != expected.toLowerCase()) {
      await file.delete().then((_) {}, onError: (Object _) {});
      throw SourceException('the download didn\'t match its checksum');
    }
    problemLog.info('update: ${asset.name} checked ($actual)');
  }

  /// SHA256SUMS.txt as a map of file name to checksum.
  Future<Map<String, String>> _publishedChecksums(Release release) async {
    final sums = release.checksums;
    if (sums == null) return const {};
    try {
      final response = await httpClient
          .get(sums.url, headers: {'User-Agent': browserAgent})
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) return const {};
      return parseChecksums(utf8.decode(response.bodyBytes));
    } catch (error) {
      // The asset's own digest may still be there to check against.
      problemLog.warn('update: reading $checksumsName: ${errorText(error)}');
      return const {};
    }
  }

  /// Install [file] the way this device can. What it does differs a lot:
  /// a phone hands the APK to its installer, Windows runs the setup, and a
  /// Linux AppImage is replaced where it stands.
  Future<void> install(File file) async {
    // Both installers may close Paattu. Keep it open if a document failed.
    if (platform == 'android' || platform == 'windows') {
      try {
        await saveBeforeUpdate();
      } catch (_) {
        throw SourceException('Could not save your changes. Check free space and retry the update.');
      }
    }
    switch (platform) {
      case 'android':
        await updateChannel.invokeMethod<bool>('installApk', {'path': file.path});
      case 'windows':
        await Process.start(file.path, ['/CURRENTUSER', '/NORESTART'], mode: ProcessStartMode.detached);
        problemLog.info('update: the installer is running; Paattu is closing');
        await problemLog.flush();
        exit(0);
      case 'linux':
        await _installLinux(file);
      default:
        throw SourceException("Paattu can't install its own update on $platform");
    }
  }

  /// An AppImage running replaces itself (a rename leaves the running one
  /// alone until it's opened again); anything else is left in Downloads with
  /// the person told where.
  Future<void> _installLinux(File file) async {
    final running = Platform.environment['APPIMAGE'];
    if (running == null || running.isEmpty) {
      final home = Platform.environment['HOME'] ?? '';
      final downloads = Directory('$home${Platform.pathSeparator}Downloads');
      final where = await downloads.exists() ? downloads : Directory(home);
      final target = File('${where.path}${Platform.pathSeparator}${file.uri.pathSegments.last}');
      await file.copy(target.path);
      await Process.run('chmod', ['+x', target.path]);
      state = UpdateState.ready;
      problem = 'Saved to ${target.path} — open it to use the new version';
      notifyListeners();
      return;
    }
    // Copied beside it first: the AppImage may be on another drive than the
    // download, and a rename only works on the same one.
    final next = File('$running.new');
    await file.copy(next.path);
    await Process.run('chmod', ['+x', next.path]);
    await next.rename(running);
    await file.delete().then((_) {}, onError: (Object _) {});
    state = UpdateState.ready;
    problem = 'Open Paattu again to use the new version';
    notifyListeners();
  }
}

/// A SHA256SUMS.txt as a map: "07412d…  Paattu-0.7.1-android.apk" per line,
/// with either one or two spaces before the name and an optional "*" marker.
Map<String, String> parseChecksums(String text) {
  final out = <String, String>{};
  for (final line in text.split('\n')) {
    final parts = line.trim().split(RegExp(r'\s+\*?'));
    if (parts.length < 2) continue;
    final sum = parts.first;
    final name = parts.last;
    if (sum.length != 64 || name.isEmpty) continue;
    out[name] = sum.toLowerCase();
  }
  return out;
}

/// The oldest version to go back to: it and the ones after it read this
/// version's library, plays and settings (and check their downloads).
const oldestToGoBackTo = '0.23.1';

/// The releases in GitHub's [list] older than [current], from
/// [oldestToGoBackTo] on, with a file for [os] (drafts left out), newest
/// first.
List<Release> earlierReleases(Object? list, String current, String os, {bool tv = false}) {
  final out = [
    for (final item in list is List ? list : const [])
      if (asJson(item)['draft'] != true) Release.fromJson(asJson(item)),
  ].where((r) =>
      r.version.isNotEmpty &&
      isNewerVersion(current, r.version) &&
      !isNewerVersion(oldestToGoBackTo, r.version) &&
      r.installerFor(os, tv: tv) != null);
  return out.toList()..sort((a, b) => isNewerVersion(a.version, b.version) ? -1 : (isNewerVersion(b.version, a.version) ? 1 : 0));
}

/// The newest version among GitHub's list of releases (pre-releases count;
/// drafts don't), or null when there's none.
Release? newestRelease(Object? list, {String? os, bool tv = false}) {
  Release? best;
  for (final item in list is List ? list : const []) {
    final json = asJson(item);
    if (json['draft'] == true) continue;
    final release = Release.fromJson(json);
    if (release.version.isEmpty) continue;
    if (os != null && release.installerFor(os, tv: tv) == null) continue;
    if (best == null || isNewerVersion(release.version, best.version)) best = release;
  }
  return best;
}
