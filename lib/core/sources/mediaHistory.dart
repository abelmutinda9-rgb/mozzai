import 'dart:convert';

import 'package:animestream/core/database/tmdb/tmdbTypes.dart';
import 'package:hive_flutter/hive_flutter.dart';

/// One movie/show the user has started, with where they stopped.
class MediaHistoryEntry {
  final TMDBItem item;
  final int season;
  final int episode;
  final int positionMs;
  final int durationMs;
  final int updatedAt;

  MediaHistoryEntry({
    required this.item,
    required this.season,
    required this.episode,
    required this.positionMs,
    required this.durationMs,
    required this.updatedAt,
  });

  double get progress => durationMs <= 0 ? 0 : (positionMs / durationMs).clamp(0.0, 1.0);

  /// Finished = more than 92% watched; such entries are not resumed.
  bool get finished => progress >= 0.92;

  Map<String, dynamic> toJson() => {
        'item': {
          'id': item.id,
          'title': item.title,
          'name': item.title,
          'poster_path': item.posterPath,
          'backdrop_path': item.backdropPath,
          'vote_average': item.rating,
          'overview': item.overview,
          'release_date': item.releaseDate,
          'first_air_date': item.releaseDate,
          'isMovie': item.isMovie,
        },
        'season': season,
        'episode': episode,
        'positionMs': positionMs,
        'durationMs': durationMs,
        'updatedAt': updatedAt,
      };

  static MediaHistoryEntry fromJson(Map<String, dynamic> j) {
    final i = Map<String, dynamic>.from(j['item'] as Map);
    return MediaHistoryEntry(
      item: TMDBItem.fromJson(i, forceMovie: i['isMovie'] == true),
      season: j['season'] ?? 1,
      episode: j['episode'] ?? 1,
      positionMs: j['positionMs'] ?? 0,
      durationMs: j['durationMs'] ?? 0,
      updatedAt: j['updatedAt'] ?? 0,
    );
  }
}

/// Local "Continue Watching" store for TMDB movies and shows.
class MediaHistory {
  MediaHistory._();
  static final MediaHistory instance = MediaHistory._();

  static const _boxName = 'mz_media_history';
  Box<String>? _box;

  Future<Box<String>> _open() async => _box ??= await Hive.openBox<String>(_boxName);

  static String _key(TMDBItem item) => '${item.isMovie ? 'm' : 't'}${item.id}';

  Future<MediaHistoryEntry?> get(TMDBItem item) async {
    final raw = (await _open()).get(_key(item));
    if (raw == null) return null;
    try {
      return MediaHistoryEntry.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  /// The title the user is about to play (keeps old progress if it is the same episode).
  TMDBItem? _pendingItem;
  int _pendingSeason = 1, _pendingEpisode = 1;

  void begin(TMDBItem item, int season, int episode) {
    _pendingItem = item;
    _pendingSeason = season;
    _pendingEpisode = episode;
  }

  /// Called by the player when it closes or moves on.
  Future<void> save({required int showId, required int season, required int episode, required int positionMs, required int durationMs}) async {
    final item = _pendingItem;
    if (item == null || item.id != showId || durationMs <= 0) return;
    final e = MediaHistoryEntry(
      item: item,
      season: season,
      episode: episode,
      positionMs: positionMs,
      durationMs: durationMs,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await (await _open()).put(_key(item), jsonEncode(e.toJson()));
  }

  int get pendingSeason => _pendingSeason;
  int get pendingEpisode => _pendingEpisode;

  Future<void> remove(TMDBItem item) async => (await _open()).delete(_key(item));

  /// Most recent first, unfinished only.
  Future<List<MediaHistoryEntry>> recent({bool? movies, int limit = 20}) async {
    final box = await _open();
    final list = <MediaHistoryEntry>[];
    for (final raw in box.values) {
      try {
        final e = MediaHistoryEntry.fromJson(jsonDecode(raw));
        if (movies != null && e.item.isMovie != movies) continue;
        if (e.finished && e.item.isMovie) continue;
        list.add(e);
      } catch (_) {}
    }
    list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list.take(limit).toList();
  }
}
