import 'package:animestream/core/anime/providers/types.dart';
import 'package:animestream/core/sources/sourceTypes.dart';
import 'package:animestream/core/sources/streamRace.dart';

/// Movie/TV stream lookup. Streams now come from the in-app source race
/// (real m3u8 / mp4 links), not embed web pages.
class MediaStreamResolver {
  static Future<RaceResult> resolve(MediaRequest req, {bool fresh = false}) =>
      StreamRace.instance.resolve(req, fresh: fresh);

  static List<VideoStream> toVideoStreams(List<ResolvedStream> streams) {
    int n = 0;
    return streams.map((s) {
      n++;
      final sub = s.subtitles.isNotEmpty ? s.subtitles.first : null;
      return VideoStream(
        quality: s.quality,
        url: s.url,
        // Neutral server names: sources stay invisible to users.
        server: 'Server $n',
        backup: !s.validated,
        customHeaders: s.headers.isEmpty ? null : s.headers,
        subtitle: sub?['url']?.toString(),
        subtitleFormat: sub == null ? null : ((sub['url']?.toString() ?? '').endsWith('.srt') ? 'srt' : 'vtt'),
      );
    }).toList();
  }
}
