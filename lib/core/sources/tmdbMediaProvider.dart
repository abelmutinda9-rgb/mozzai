import 'package:animestream/core/anime/providers/animeProvider.dart';
import 'package:animestream/core/anime/providers/types.dart';
import 'package:animestream/core/media/mediaStreamResolver.dart';
import 'package:animestream/core/sources/mediaContext.dart';
import 'package:animestream/core/sources/streamRace.dart';

/// Lets the existing player (next episode, preloading, server switch) pull
/// movie/TV streams from the source race through SourceManager.
class TmdbMediaProvider extends AnimeProvider {
  @override
  String get providerName => 'tmdb_media';

  @override
  Future<List<Map<String, String?>>> search(String query) async => [];

  @override
  Future<List<Map<String, dynamic>>> getAnimeEpisodeLink(String aliasId, {bool dub = false}) async => [];

  @override
  Future<void> getStreams(String episodeId, Function(List<VideoStream>, bool) update,
      {bool dub = false, String? metadata}) async {
    final req = MediaContext.fromEpisodeLink(episodeId);
    if (req == null) return update([], true);
    final r = await StreamRace.instance.resolve(req);
    update(MediaStreamResolver.toVideoStreams(r.streams), true);
  }

  @override
  Future<void> getDownloadSources(String episodeUrl, Function(List<VideoStream>, bool) update,
          {bool dub = false, String? metadata}) =>
      getStreams(episodeUrl, update, dub: dub, metadata: metadata);
}
