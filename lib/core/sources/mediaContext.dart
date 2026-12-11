import 'package:animestream/core/sources/sourceTypes.dart';

/// Remembers title/year for TMDB ids so the player (next episode, autoplay)
/// can build source requests from just "id+season+episode".
class MediaContext {
  static final Map<int, MediaRequest> _byId = {};

  static void remember(MediaRequest r) => _byId[r.tmdbId] = r;

  /// Parses "550" (movie) or "1396+1+2" (tv).
  static MediaRequest? fromEpisodeLink(String link) {
    final parts = link.split('+');
    final id = int.tryParse(parts.first);
    if (id == null) return null;
    final base = _byId[id] ?? MediaRequest(kind: parts.length == 3 ? 'tv' : 'movie', tmdbId: id);
    if (parts.length == 3) {
      return base.copyWith(season: int.tryParse(parts[1]) ?? 1, episode: int.tryParse(parts[2]) ?? 1);
    }
    return base;
  }
}
