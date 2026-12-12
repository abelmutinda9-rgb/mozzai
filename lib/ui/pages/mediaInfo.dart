import 'package:animestream/core/sources/mediaHistory.dart';
import 'dart:io';
import 'dart:ui';
import 'package:animestream/core/anime/downloader/downloadManager.dart';
import 'package:animestream/core/anime/providers/types.dart';
import 'package:animestream/core/app/runtimeDatas.dart';
import 'package:animestream/core/database/tmdb/tmdb.dart';
import 'package:animestream/core/database/tmdb/tmdbTypes.dart';
import 'package:animestream/core/media/mediaStreamResolver.dart';
import 'package:animestream/core/sources/mediaContext.dart';
import 'package:animestream/core/sources/sourceTypes.dart';
import 'package:animestream/core/sources/streamRace.dart';
import 'package:animestream/ui/models/playerControllers/betterPlayer.dart';
import 'package:animestream/ui/models/playerControllers/fvp.dart';
import 'package:animestream/ui/models/providers/playerDataProvider.dart';
import 'package:animestream/ui/models/providers/playerProvider.dart';
import 'package:animestream/ui/models/snackBar.dart';
import 'package:animestream/ui/pages/watch.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

class MediaInfo extends StatefulWidget {
  final TMDBItem item;

  const MediaInfo({super.key, required this.item});

  @override
  State<MediaInfo> createState() => _MediaInfoState();
}

class _MediaInfoState extends State<MediaInfo> {
  int _selectedSeason = 1;
  int _totalSeasons = 1;
  List<TMDBEpisode> _episodes = [];
  bool _loadingEpisodes = false;
  MediaHistoryEntry? _history;

  @override
  void initState() {
    super.initState();
    // Start finding links the moment the page opens.
    final first = _request(1, 1);
    MediaContext.remember(first);
    StreamRace.instance.prefetch(first);
    if (!widget.item.isMovie) {
      _loadSeasonData();
    }
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    final h = await MediaHistory.instance.get(widget.item);
    if (!mounted || h == null) return;
    setState(() => _history = h);
    if (!widget.item.isMovie && (h.season != 1 || h.episode != 1)) {
      StreamRace.instance.prefetch(_request(h.season, h.episode));
      if (h.season != _selectedSeason) {
        _selectedSeason = h.season;
        _loadEpisodesForSeason(h.season);
      }
    }
  }

  String _fmt(int ms) {
    final d = Duration(milliseconds: ms);
    final h = d.inHours, m = d.inMinutes % 60, sec = d.inSeconds % 60;
    return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}' : '$m:${sec.toString().padLeft(2, '0')}';
  }

  String get _playLabel {
    final h = _history;
    final isMovie = widget.item.isMovie;
    if (h != null && !h.finished && h.positionMs > 30000) {
      return isMovie ? 'Resume · ${_fmt(h.positionMs)}' : 'Resume S${h.season} E${h.episode} · ${_fmt(h.positionMs)}';
    }
    if (h != null && !isMovie) {
      // Finished that episode: offer the next one.
      return h.finished ? 'Play S${h.season} E${h.episode + 1}' : 'Play S${h.season} E${h.episode}';
    }
    return isMovie ? 'Watch Movie' : 'Play S1 E1';
  }

  Future<void> _playMain() async {
    final h = _history;
    if (h == null) return _go();
    if (widget.item.isMovie) return _go(resumeMs: (!h.finished && h.positionMs > 30000) ? h.positionMs : null);
    if (h.finished) return _go(season: h.season, episode: h.episode + 1);
    return _go(season: h.season, episode: h.episode, resumeMs: h.positionMs > 30000 ? h.positionMs : null);
  }

  Future<void> _loadSeasonData() async {
    final count = await TMDBService.getTVSeasonCount(widget.item.id);
    if (mounted) {
      setState(() => _totalSeasons = count > 0 ? count : 1);
    }
    _loadEpisodesForSeason(_selectedSeason);
  }

  Future<void> _loadEpisodesForSeason(int season) async {
    setState(() => _loadingEpisodes = true);
    final eps = await TMDBService.getTVSeasonEpisodes(widget.item.id, season);
    if (mounted) {
      setState(() {
        _episodes = eps;
        _loadingEpisodes = false;
      });
    }
  }

  void _playInNativePlayer({
    required List<VideoStream> videoStreams,
    required String title,
    required int episodeIndex,
    required List<EpisodeDetails> epLinks,
    int? resumeMs,
  }) {
    try {
      final controller = Platform.isAndroid ? BetterPlayerWrapper() : FvpWrapper();

      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (context) => MultiProvider(
            providers: [
              ChangeNotifierProvider(
                create: (context) => PlayerDataProvider(
                  initialStreams: videoStreams,
                  initialStream: videoStreams.first,
                  epLinks: epLinks,
                  showTitle: title,
                  coverImageUrl: widget.item.posterUrl.isNotEmpty ? widget.item.posterUrl : widget.item.backdropUrl,
                  showId: widget.item.id,
                  selectedSource: 'tmdb_media',
                  startIndex: episodeIndex,
                  altDatabases: [],
                  lastWatchDuration: null,
                  resumeFromMs: resumeMs,
                ),
              ),
              ChangeNotifierProvider(
                create: (context) => PlayerProvider(controller, true),
              ),
            ],
            child: Watch(
              controller: controller,
            ),
          ),
        ),
      ).then((_) => _loadHistory());
    } catch (e) {
      floatingSnackBar("Error launching native player: $e");
    }
  }

  void _startDownload({
    required String streamUrl,
    required String fileName,
    Map<String, String>? headers,
    String? subtitleUrl,
  }) async {
    try {
      await DownloadManager().addDownloadTask(
        streamUrl,
        fileName,
        customHeaders: headers ?? const {},
        subtitleUrl: subtitleUrl,
      );
      floatingSnackBar("Queued download: $fileName");
    } catch (e) {
      floatingSnackBar("Download error: $e");
    }
  }

  List<EpisodeDetails> _generateEpisodeDetailsList(int season) {
    if (widget.item.isMovie) {
      return [
        EpisodeDetails(
          episodeLink: widget.item.id.toString(),
          episodeNumber: 1,
          episodeTitle: widget.item.title,
          thumbnail: widget.item.backdropUrl.isNotEmpty ? widget.item.backdropUrl : widget.item.posterUrl,
          description: widget.item.overview,
        )
      ];
    }

    if (_episodes.isNotEmpty) {
      return _episodes
          .map((ep) => EpisodeDetails(
                episodeLink: "${widget.item.id}+${ep.seasonNumber}+${ep.episodeNumber}",
                episodeNumber: ep.episodeNumber,
                episodeTitle: ep.name,
                thumbnail: ep.stillUrl,
                description: ep.overview,
              ))
          .toList();
    }

    return [
      EpisodeDetails(
        episodeLink: "${widget.item.id}+$season+1",
        episodeNumber: 1,
        episodeTitle: "Episode 1",
      )
    ];
  }

  MediaRequest _request(int season, int episode) {
    final item = widget.item;
    return MediaRequest(
      kind: item.isMovie ? 'movie' : 'tv',
      tmdbId: item.id,
      season: season,
      episode: episode,
      title: item.title,
      year: int.tryParse(item.releaseDate.length >= 4 ? item.releaseDate.substring(0, 4) : ''),
    );
  }

  bool _starting = false;

  /// Tap Play -> playback. Links are usually already resolved in the
  /// background, so this normally opens the player straight away.
  Future<void> _go({int season = 1, int episode = 1, bool isDownload = false, int? resumeMs}) async {
    if (_starting) return;
    final isMovie = widget.item.isMovie;
    final epTitle = isMovie
        ? widget.item.title
        : "${widget.item.title} S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}";
    final epLinks = _generateEpisodeDetailsList(season);
    final epIdx = isMovie ? 0 : epLinks.indexWhere((e) => e.episodeNumber == episode).clamp(0, epLinks.length - 1);
    final req = _request(season, episode);
    MediaContext.remember(req);

    setState(() => _starting = true);
    RaceResult result;
    try {
      result = await MediaStreamResolver.resolve(req);
      if (result.isEmpty) result = await MediaStreamResolver.resolve(req, fresh: true);
    } catch (_) {
      result = RaceResult([], Duration.zero);
    }
    if (!mounted) return;
    setState(() => _starting = false);

    if (result.isEmpty) {
      floatingSnackBar(isMovie ? "This title isn't available right now. Try again later." : "This episode isn't available right now. Try again later.");
      return;
    }

    if (isDownload) {
      final best = result.streams.firstWhere((s) => s.validated, orElse: () => result.streams.first);
      final sub = best.subtitles.isNotEmpty ? best.subtitles.first['url']?.toString() : null;
      _startDownload(streamUrl: best.url, fileName: epTitle, headers: best.headers, subtitleUrl: sub);
      return;
    }

    // Warm up the next episode while this one plays.
    if (!isMovie) StreamRace.instance.prefetch(req.copyWith(episode: episode + 1));

    MediaHistory.instance.begin(widget.item, season, episode);
    _playInNativePlayer(
      videoStreams: MediaStreamResolver.toVideoStreams(result.streams),
      title: epTitle,
      episodeIndex: epIdx,
      epLinks: epLinks,
      resumeMs: resumeMs,
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return Scaffold(
      backgroundColor: appTheme.backgroundColor,
      body: Stack(
        children: [
          CustomScrollView(
            slivers: [
              // Hero Backdrop with Parallax
              SliverAppBar(
                expandedHeight: 380,
                pinned: true,
                backgroundColor: appTheme.backgroundColor,
                leading: IconButton(
                  icon: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.arrow_back, color: Colors.white),
                  ),
                  onPressed: () => Navigator.pop(context),
                ),
                flexibleSpace: FlexibleSpaceBar(
                  background: Stack(
                    fit: StackFit.expand,
                    children: [
                      CachedNetworkImage(
                        imageUrl: item.backdropUrl.isNotEmpty ? item.backdropUrl : item.posterUrl,
                        fit: BoxFit.cover,
                        placeholder: (context, url) => Container(color: appTheme.backgroundSubColor),
                        errorWidget: (context, url, error) => Container(color: appTheme.backgroundSubColor),
                      ),
                      Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.transparent,
                              appTheme.backgroundColor.withValues(alpha: 0.8),
                              appTheme.backgroundColor,
                            ],
                            stops: const [0.3, 0.7, 1.0],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // Content Details
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Badges Row
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: appTheme.accentColor,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              item.isMovie ? "MOVIE" : "TV SERIES",
                              style: TextStyle(
                                color: appTheme.onAccent,
                                fontWeight: FontWeight.bold,
                                fontSize: 11,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (item.releaseDate.isNotEmpty)
                            Text(
                              item.releaseDate.length >= 4 ? item.releaseDate.substring(0, 4) : item.releaseDate,
                              style: TextStyle(color: appTheme.textSubColor, fontSize: 13),
                            ),
                          const SizedBox(width: 12),
                          Row(
                            children: [
                              const Icon(Icons.star, color: Colors.amber, size: 14),
                              const SizedBox(width: 3),
                              Text(
                                "${item.rating} TMDB",
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),

                      // Title
                      Text(
                        item.title,
                        style: TextStyle(
                          color: appTheme.textMainColor,
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                          fontFamily: "NotoSans",
                        ),
                      ),
                      const SizedBox(height: 12),

                      // Play / Resume (movies and shows) + Download (movies)
                      ...[
                        Row(
                          children: [
                            Expanded(
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: appTheme.accentColor,
                                  foregroundColor: appTheme.onAccent,
                                  padding: const EdgeInsets.symmetric(vertical: 12),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                ),
                                icon: _starting
                                    ? SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(strokeWidth: 2, color: appTheme.onAccent),
                                      )
                                    : const Icon(Icons.play_arrow),
                                label: Text(
                                  _starting ? "Starting…" : _playLabel,
                                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                ),
                                onPressed: _playMain,
                              ),
                            ),
                            if (item.isMovie) const SizedBox(width: 10),
                            if (item.isMovie) OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: BorderSide(color: Colors.white.withValues(alpha: 0.2)),
                                padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                              icon: const Icon(Icons.download_rounded),
                              label: const Text("Download"),
                              onPressed: () => _go(isDownload: true),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                      ],

                      // Overview
                      if (item.overview.isNotEmpty) ...[
                        Text(
                          "Synopsis",
                          style: TextStyle(
                            color: appTheme.textMainColor,
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          item.overview,
                          style: TextStyle(
                            color: appTheme.textSubColor,
                            height: 1.4,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 20),
                      ],

                      // TV Series Seasons & Episodes
                      if (!item.isMovie) ...[
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              "Episodes",
                              style: TextStyle(
                                color: appTheme.textMainColor,
                                fontWeight: FontWeight.bold,
                                fontSize: 18,
                              ),
                            ),
                            if (_totalSeasons > 1)
                              DropdownButton<int>(
                                value: _selectedSeason,
                                dropdownColor: appTheme.backgroundSubColor,
                                style: TextStyle(color: appTheme.accentColor, fontWeight: FontWeight.bold),
                                underline: const SizedBox(),
                                items: List.generate(
                                  _totalSeasons,
                                  (i) => DropdownMenuItem(
                                    value: i + 1,
                                    child: Text("Season ${i + 1}"),
                                  ),
                                ),
                                onChanged: (val) {
                                  if (val != null) {
                                    setState(() => _selectedSeason = val);
                                    _loadEpisodesForSeason(val);
                                  }
                                },
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),

                        if (_loadingEpisodes)
                          Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: CircularProgressIndicator(color: appTheme.accentColor),
                            ),
                          )
                        else if (_episodes.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(
                              "No episodes found for this season.",
                              style: TextStyle(color: appTheme.textSubColor),
                            ),
                          )
                        else
                          ListView.separated(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            itemCount: _episodes.length,
                            separatorBuilder: (context, i) => const Divider(color: Colors.white12),
                            itemBuilder: (context, i) {
                              final ep = _episodes[i];
                              return ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: Container(
                                    width: 80,
                                    height: 50,
                                    color: appTheme.backgroundSubColor,
                                    child: ep.stillUrl.isNotEmpty
                                        ? CachedNetworkImage(
                                            imageUrl: ep.stillUrl,
                                            fit: BoxFit.cover,
                                            errorWidget: (context, url, error) =>
                                                const Icon(Icons.tv, color: Colors.white24),
                                          )
                                        : const Icon(Icons.tv, color: Colors.white24),
                                  ),
                                ),
                                title: Text(
                                  "E${ep.episodeNumber} • ${ep.name}",
                                  style: TextStyle(
                                    color: appTheme.textMainColor,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: ep.overview.isNotEmpty
                                    ? Text(
                                        ep.overview,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(color: appTheme.textSubColor, fontSize: 11),
                                      )
                                    : null,
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      icon: Icon(Icons.download_rounded, color: appTheme.textSubColor, size: 20),
                                      onPressed: () => _go(
                                        season: ep.seasonNumber,
                                        episode: ep.episodeNumber,
                                        isDownload: true,
                                      ),
                                    ),
                                    IconButton(
                                      icon: Icon(Icons.play_circle_fill, color: appTheme.accentColor, size: 24),
                                      onPressed: () => _go(
                                        season: ep.seasonNumber,
                                        episode: ep.episodeNumber,
                                        isDownload: false,
                                      ),
                                    ),
                                  ],
                                ),
                                onTap: () => _go(
                                  season: ep.seasonNumber,
                                  episode: ep.episodeNumber,
                                  isDownload: false,
                                ),
                              );
                            },
                          ),
                        const SizedBox(height: 40),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (_starting)
            Positioned.fill(
              child: AbsorbPointer(
                child: Container(
                  color: Colors.black45,
                  alignment: Alignment.center,
                  child: CircularProgressIndicator(color: appTheme.accentColor),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
