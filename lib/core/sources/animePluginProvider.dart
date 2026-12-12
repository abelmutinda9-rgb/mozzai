import 'dart:convert';

import 'package:animestream/core/anime/providers/animeProvider.dart';
import 'package:animestream/core/anime/providers/types.dart';
import 'package:animestream/core/sources/sourceEngine.dart';
import 'package:animestream/core/sources/sourceRepository.dart';
import 'package:http/http.dart' as http;

/// An anime source that runs as an over-the-air plugin (from mozzai-sources)
/// inside the hidden source runtime. Works with AniList IDs, so no title
/// guessing is needed: the alias is the AniList ID itself.
class AnimePluginProvider extends AnimeProvider {
  final String pluginId;
  final String name;
  AnimePluginProvider(this.pluginId, this.name);

  @override
  String get providerName => pluginId;

  bool get installed => SourceRepository.instance.codeFor(pluginId) != null;

  /// Manual search: finds AniList entries for the query (alias = AniList id).
  @override
  Future<List<Map<String, String?>>> search(String query) async {
    const q = r'query($s:String){Page(perPage:15){media(search:$s,type:ANIME){id title{english romaji} coverImage{large}}}}';
    final res = await http.post(
      Uri.parse('https://graphql.anilist.co'),
      headers: {'Content-Type': 'application/json', 'Accept': 'application/json'},
      body: jsonEncode({'query': q, 'variables': {'s': query}}),
    );
    final list = (jsonDecode(res.body)['data']?['Page']?['media'] as List?) ?? [];
    return list
        .map<Map<String, String?>>((m) => {
              'name': (m['title']?['english'] ?? m['title']?['romaji'])?.toString(),
              'alias': m['id'].toString(),
              'imageUrl': m['coverImage']?['large']?.toString(),
            })
        .toList();
  }

  @override
  Future<List<Map<String, dynamic>>> getAnimeEpisodeLink(String aliasId, {bool dub = false}) async {
    if (!installed) throw Exception('$name is still downloading, try again in a moment');
    final v = await SourceEngine.instance.callPlugin(pluginId, 'episodes', [int.tryParse(aliasId) ?? aliasId]);
    final sub = ((v?['sub'] as List?) ?? []).whereType<Map>().toList();
    final dubList = ((v?['dub'] as List?) ?? []).whereType<Map>().toList();
    final base = sub.isNotEmpty ? sub : dubList;
    return base
        .map((e) => {
              'episodeNumber': (e['number'] as num).toInt(),
              'episodeLink': e['id'].toString(),
              'episodeTitle': e['title']?.toString(),
              'thumbnail': e['image']?.toString(),
              'description': e['description']?.toString(),
              'hasDub': e['hasDub'] == true,
              'isFiller': e['filler'] == true,
            })
        .toList();
  }

  @override
  Future<void> getStreams(String episodeId, Function(List<VideoStream>, bool) update,
      {bool dub = false, String? metadata}) async {
    try {
      final path = dub ? episodeId.replaceFirst('/sub/', '/dub/') : episodeId;
      final v = await SourceEngine.instance.callPlugin(pluginId, 'watch', [path]);
      final streams = ((v as List?) ?? []).whereType<Map>().toList();
      int i = 0;
      final out = streams.map((s) {
        final headers = <String, String>{};
        (s['headers'] as Map?)?.forEach((k, val) {
          if (val != null) headers[k.toString()] = val.toString();
        });
        final subs = (s['subtitles'] as List?)?.whereType<Map>().where((t) {
          final l = (t['lang'] ?? t['label'] ?? '').toString().toLowerCase();
          return l.contains('eng');
        }).toList();
        final subUrl = subs != null && subs.isNotEmpty ? (subs.first['url'] ?? subs.first['file'])?.toString() : null;
        return VideoStream(
          quality: (s['quality'] ?? 'Auto').toString(),
          url: s['url'].toString(),
          server: '$name${(s['server'] != null && s['server'] != pluginId) ? ' · ${s['server']}' : ''}',
          backup: i++ > 0,
          customHeaders: headers.isEmpty ? null : headers,
          subtitle: subUrl,
          subtitleFormat: subUrl == null ? null : (subUrl.endsWith('.ass') ? 'ASS' : 'VTT'),
          dub: dub,
        );
      }).toList();
      update(out, true);
    } catch (e) {
      update([], true);
      rethrow;
    }
  }

  @override
  Future<void> getDownloadSources(String episodeUrl, Function(List<VideoStream>, bool) update,
      {bool dub = false, String? metadata}) =>
      getStreams(episodeUrl, update, dub: dub, metadata: metadata);
}
