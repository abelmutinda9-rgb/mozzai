/// Shared types for the MOZZAI source engine.
class MediaRequest {
  final String kind; // "movie" | "tv"
  final int tmdbId;
  final int season;
  final int episode;
  final String title;
  final int? year;

  const MediaRequest({
    required this.kind,
    required this.tmdbId,
    this.season = 1,
    this.episode = 1,
    this.title = '',
    this.year,
  });

  bool get isMovie => kind == 'movie';

  String get cacheKey => isMovie ? 'movie:$tmdbId' : 'tv:$tmdbId:$season:$episode';

  MediaRequest copyWith({int? season, int? episode}) => MediaRequest(
        kind: kind,
        tmdbId: tmdbId,
        season: season ?? this.season,
        episode: episode ?? this.episode,
        title: title,
        year: year,
      );

  Map<String, dynamic> toJson() => {
        'kind': kind,
        'tmdbId': tmdbId,
        'season': season,
        'episode': episode,
        'title': title,
        'year': year,
      };
}

class ResolvedStream {
  final String source; // plugin id
  final String sourceName;
  final String url;
  final String type; // "hls" | "file"
  final String quality;
  final Map<String, String> headers;
  final List<Map<String, dynamic>> subtitles;
  bool validated;

  ResolvedStream({
    required this.source,
    required this.sourceName,
    required this.url,
    required this.type,
    required this.quality,
    required this.headers,
    this.subtitles = const [],
    this.validated = false,
  });

  factory ResolvedStream.fromPlugin(String id, String name, Map m) => ResolvedStream(
        source: id,
        sourceName: name,
        url: m['url'].toString(),
        type: (m['type'] ?? 'hls').toString(),
        quality: (m['quality'] ?? 'Auto').toString(),
        headers: Map<String, String>.from(
            ((m['headers'] as Map?) ?? {}).map((k, v) => MapEntry(k.toString(), v.toString()))),
        subtitles: ((m['subtitles'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList(),
      );

  Map<String, dynamic> toJson() => {
        'source': source,
        'sourceName': sourceName,
        'url': url,
        'type': type,
        'quality': quality,
        'headers': headers,
        'subtitles': subtitles,
        'validated': validated,
      };

  factory ResolvedStream.fromJson(Map m) => ResolvedStream(
        source: m['source'],
        sourceName: m['sourceName'],
        url: m['url'],
        type: m['type'],
        quality: m['quality'],
        headers: Map<String, String>.from(m['headers'] ?? {}),
        subtitles: ((m['subtitles'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e)).toList(),
        validated: m['validated'] == true,
      );
}

class PluginInfo {
  final String id;
  final String name;
  final List<String> kinds;
  final bool enabled;
  final int priority;
  final int wave;
  final int version;
  final String sha256;
  final String file;

  PluginInfo.fromJson(Map m)
      : id = m['id'],
        name = m['name'] ?? m['id'],
        kinds = List<String>.from(m['kinds'] ?? const ['movie', 'tv']),
        enabled = m['enabled'] != false,
        priority = (m['priority'] as num?)?.toInt() ?? 50,
        wave = (m['wave'] as num?)?.toInt() ?? 1,
        version = (m['version'] as num?)?.toInt() ?? 1,
        sha256 = m['sha256'] ?? '',
        file = m['file'];
}

class RaceSettings {
  final int providerTimeoutMs;
  final int graceAfterFirstMs;
  final int hardDeadlineMs;
  final int validateTimeoutMs;
  final int cacheMinutes;

  const RaceSettings({
    this.providerTimeoutMs = 6000,
    this.graceAfterFirstMs = 2500,
    this.hardDeadlineMs = 9000,
    this.validateTimeoutMs = 3500,
    this.cacheMinutes = 180,
  });

  factory RaceSettings.fromJson(Map? m) {
    if (m == null) return const RaceSettings();
    int v(String k, int d) => (m[k] as num?)?.toInt() ?? d;
    return RaceSettings(
      providerTimeoutMs: v('providerTimeoutMs', 6000),
      graceAfterFirstMs: v('graceAfterFirstMs', 2500),
      hardDeadlineMs: v('hardDeadlineMs', 9000),
      validateTimeoutMs: v('validateTimeoutMs', 3500),
      cacheMinutes: v('cacheMinutes', 180),
    );
  }
}
