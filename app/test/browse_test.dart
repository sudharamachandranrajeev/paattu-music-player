// Search results beyond songs (albums, artists, playlists), merging pages
// from several sites, and picking YouTube's audio stream.

import 'package:flutter_test/flutter_test.dart';
import 'package:paattu/src/sources/jiosaavn.dart';
import 'package:paattu/src/sources/soundcloud.dart';
import 'package:paattu/src/sources/sources.dart';
import 'package:paattu/src/sources/youtube.dart';
import 'package:paattu/src/util.dart';

Json _format(int itag, String mime, int bitrate, {int? average, bool drc = false, bool? original, int? height}) => {
      'itag': itag,
      'url': 'https://rr1---sn-x.googlevideo.com/videoplayback?itag=$itag',
      'mimeType': mime,
      'bitrate': bitrate,
      'averageBitrate': ?average,
      'height': ?height,
      if (drc) 'isDrc': true,
      if (original != null) 'audioTrack': {'displayName': original ? 'English original' : 'Hindi', 'audioIsDefault': original},
    };

Json _player(List<Json> formats, {String status = 'OK', String reason = ''}) => {
      'playabilityStatus': {'status': status, 'reason': reason},
      'streamingData': {'expiresInSeconds': '21540', 'adaptiveFormats': formats},
    };

void main() {
  group('YouTube audio', () {
    test('the best plain audio: not video, not levelled, not dubbed', () {
      final stream = bestAudio(
        _player([
          _format(137, 'video/mp4; codecs="avc1.640028"', 4000000),
          _format(140, 'audio/mp4; codecs="mp4a.40.2"', 130000),
          _format(251, 'audio/webm; codecs="opus"', 140000, average: 135000),
          _format(251, 'audio/webm; codecs="opus"', 150000, drc: true),
        ]),
        android: false,
      );
      expect(stream.uri.queryParameters['itag'], '251');
      expect((stream.codec, stream.kbps), ('opus', 135));
      expect(stream.headers, {'User-Agent': isNotEmpty});
      final hours = stream.expires.difference(DateTime.now()).inMinutes / 60;
      expect(hours, closeTo(5.48, 0.05)); // 21540 s less half an hour
    });

    test('the original language over a louder dubbed copy', () {
      final stream = bestAudio(
        _player([
          _format(251, 'audio/webm; codecs="opus"', 160000, original: false),
          _format(140, 'audio/mp4; codecs="mp4a.40.2"', 130000, original: true),
        ]),
        android: false,
      );
      expect((stream.uri.queryParameters['itag'], stream.codec), ('140', 'aac'));
    });

    test("Android's player is asked to send a range, so it isn't throttled", () {
      final response = _player([_format(140, 'audio/mp4', 130000)]);
      response['playerConfig'] = {'audioConfig': {'loudnessDb': 5.6}};
      final stream = bestAudio(response, android: true);
      expect(stream.loudnessDb, 5.6);
      expect(stream.headers?['Range'], 'bytes=0-');
      expect(streamHeaders('x', android: false), {'User-Agent': 'x'});
    });

    test("YouTube's reason when it won't play", () {
      expect(
        () => bestAudio(_player([], status: 'LOGIN_REQUIRED', reason: 'Sign in to confirm  you’re not a bot')),
        throwsA(isA<SourceException>().having((e) => e.message, 'message', 'Sign in to confirm you’re not a bot')),
      );
      expect(() => bestAudio(_player([_format(137, 'video/mp4', 1)])), throwsA(isA<SourceException>()));
    });

    test('an H.264 picture, the smallest for the background or as tall as asked', () {
      final video = videoPicture(
        _player([
          _format(140, 'audio/mp4; codecs="mp4a.40.2"', 130000),
          _format(133, 'video/mp4; codecs="avc1.4D4015"', 282634, height: 240),
          _format(278, 'video/webm; codecs="vp9"', 247685, height: 144),
          _format(160, 'video/mp4; codecs="avc1.4D400C"', 133229, height: 144),
        ]),
        android: true,
      );
      expect((video?.uri.queryParameters['itag'], video?.codec, video?.kbps), ('160', 'h264', 133));
      expect(video?.headers?['Range'], 'bytes=0-');
      final formats = [
        _format(133, 'video/mp4; codecs="avc1.4D4015"', 282634, height: 240),
        _format(136, 'video/mp4; codecs="avc1.4d401f"', 1100000, height: 720),
        _format(135, 'video/mp4; codecs="avc1.4D401E"', 600000, height: 480),
        _format(160, 'video/mp4; codecs="avc1.4D400C"', 133229, height: 144),
      ];
      expect(videoPicture(_player(formats), height: 480)?.uri.queryParameters['itag'], '135');
      expect(videoPicture(_player(formats), height: 1080)?.uri.queryParameters['itag'], '136');
      expect(videoPicture(_player(formats), height: 100)?.uri.queryParameters['itag'], '160');
      expect(videoPicture(_player([_format(278, 'video/webm; codecs="vp9"', 1, height: 144)])), isNull);
      expect(videoPicture(_player([], status: 'LOGIN_REQUIRED')), isNull);
    });

    test("an art track's still cover is no video", () {
      Json still(int average) => _player([
            _format(133, 'video/mp4; codecs="avc1.4D4015"', 16000, average: 13000, height: 240),
            _format(160, 'video/mp4; codecs="avc1.4D400C"', 11468, average: average, height: 144),
          ]);
      expect(videoPicture(still(10382)), isNull);
      expect(videoPicture(still(96879))?.uri.queryParameters['itag'], '160');
    });

    test('a song whose own video is still gets one found by search', () async {
      final tried = <String>[];
      Future<List<Json>> search(String query, {int limit = 12}) async {
        expect(query, 'Naan Naan Anirudh');
        Json found(String id, int duration) => {'id': id, 'duration': duration, 'title': 'Naan Naan', 'credits': ['Anirudh']};
        return [found('NAkQVL61BRI', 241), found('XXXXXXXXXXX', 400), found('rcdWUeVKFnA', 230), found('S3oq6IwPWBw', 250)];
      }

      Future<ResolvedStream?> video(String id) async {
        tried.add(id);
        if (id == 'rcdWUeVKFnA') throw SourceException('Video unavailable');
        return id == 'S3oq6IwPWBw' ? ResolvedStream(Uri.parse('https://v/$id'), codec: 'h264') : null;
      }

      final song = {'id': 'NAkQVL61BRI', 'site': 'youtube', 'title': 'Naan Naan', 'credits': ['Anirudh'], 'duration': 240};
      final found = await findVideo(song, search, video);
      expect((found?.id, found?.picture.uri.path), ('S3oq6IwPWBw', '/S3oq6IwPWBw'));
      expect(tried, ['NAkQVL61BRI', 'rcdWUeVKFnA', 'S3oq6IwPWBw']);
      expect(await findVideo({...song, 'duration': null}, search, (_) async => null), isNull);
    });

    test('visual matches reject unrelated titles and conflicting credits even at identical lengths', () {
      final song = {'title': 'By the sea', 'duration': 222, 'credits': ['Arun Raj']};
      expect(matchesVideo(song, {...song, 'title': 'Other song'}), isFalse);
      expect(matchesVideo(song, {...song, 'credits': ['Ravi']}), isFalse);
      expect(matchesVideo(song, {...song, 'duration': 280}), isFalse);
      expect(matchesVideo(song, {...song, 'credits': [], 'rawTitle': 'By the sea | Arun Raj'}), isTrue);
      expect(matchesVideo(song, {...song, 'credits': []}), isFalse);
      expect(matchesVideo({...song, 'movie': 'Water'}, {...song, 'movie': 'Water', 'credits': []}), isTrue);
    });
  });

  group('merging pages', () {
    final saavn = {'id': 'jiosaavn.com_song_malare_x', 'site': 'jiosaavn', 'title': 'Malare', 'movie': 'Premam'};
    final tube = {'id': 'AAAAAAAAAAA', 'site': 'youtube', 'title': 'Malare', 'movie': 'Premam'};
    final other = {'id': 'BBBBBBBBBBB', 'site': 'youtube', 'title': 'Malare cover', 'movie': ''};
    final cloud = {'id': 'soundcloud.com_a_b', 'site': 'soundcloud', 'title': 'Malare lofi', 'movie': ''};

    test('a film song is one song on every site', () {
      expect(resultKey(saavn), resultKey(tube));
      expect(resultKey(other), isNot(resultKey(cloud)));
      expect(resultKey({'type': 'album', 'site': 'jiosaavn', 'id': '1'}), isNot(resultKey({'type': 'album', 'site': 'soundcloud', 'id': '1'})));
    });

    test('sites take turns, and nothing comes twice', () {
      final seen = <String>{};
      final first = interleave([
        [saavn],
        [tube, other],
        [cloud],
      ], seen);
      expect(first.map((t) => t['id']), [saavn['id'], cloud['id'], other['id']]);
      expect(interleave([[other, cloud]], seen), isEmpty);
    });
  });

  group('JioSaavn collections', () {
    test('an album', () {
      final album = jiosaavnCollection({
        'id': '1234', 'title': 'Premam', 'subtitle': 'Rajesh Murugesan', 'type': 'album', 'year': '2015', //
        'language': 'malayalam', 'perma_url': 'https://www.jiosaavn.com/album/premam/abc',
        'image': 'https://c.saavncdn.com/665/Premam-Malayalam-2015-150x150.jpg',
        'more_info': {'song_count': '9'},
      })!;
      expect((album['type'], album['site'], album['count'], album['language']), ('album', 'jiosaavn', 9, 'Malayalam'));
      expect(album['subtitle'], 'Rajesh Murugesan · 2015');
      expect(album['art'], 'https://c.saavncdn.com/665/Premam-Malayalam-2015-500x500.jpg');
    });

    test('an artist', () {
      final artist = jiosaavnCollection({
        'id': '455', 'name': 'K. S. Chithra', 'type': 'artist', 'role': 'Artist',
        'perma_url': 'https://www.jiosaavn.com/artist/k.-s.-chithra-songs/abc_',
        'image': 'https://c.saavncdn.com/artists/Chithra_50x50.jpg',
      })!;
      expect((artist['type'], artist['title'], artist['subtitle']), ('artist', 'K. S. Chithra', 'Singer'));
      expect(artist['art'], 'https://c.saavncdn.com/artists/Chithra_500x500.jpg');
    });

    test('nameless or unknown things are skipped', () {
      expect(jiosaavnCollection({'id': '1', 'type': 'album'}), isNull);
      expect(jiosaavnCollection({'id': '1', 'title': 'x', 'type': 'show'}), isNull);
    });
  });

  group('SoundCloud collections', () {
    test('a user is an artist; a set is an album or a playlist', () {
      final user = soundcloudCollection({
        'kind': 'user', 'id': 7, 'username': 'Masala Coffee', 'followers_count': 1200,
        'permalink_url': 'https://soundcloud.com/masalacoffee',
        'avatar_url': 'https://i1.sndcdn.com/avatars-x-large.jpg',
      })!;
      expect((user['type'], user['subtitle'], user['art']),
          ('artist', '1.2K followers', 'https://i1.sndcdn.com/avatars-x-t500x500.jpg'));
      final set = {
        'kind': 'playlist', 'id': 9, 'title': 'Live', 'track_count': 6, 'user': {'username': 'Masala Coffee'},
        'permalink_url': 'https://soundcloud.com/masalacoffee/sets/live',
      };
      expect(soundcloudCollection({...set, 'is_album': true})!['type'], 'album');
      expect(soundcloudCollection(set)!['type'], 'playlist');
      expect(soundcloudCollection(set)!['count'], 6);
      expect(soundcloudCollection({'kind': 'user'}), isNull);
    });
  });
}
