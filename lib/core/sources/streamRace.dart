import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animestream/core/sources/sourceEngine.dart';
import 'package:animestream/core/sources/sourceRepository.dart';
import 'package:animestream/core/sources/sourceTypes.dart';
import 'package:hive/hive.dart';

class RaceResult {
  /// Best first: validated streams, then unvalidated backups.
  final List<ResolvedStream> streams;
  final Duration took;
  RaceResult(this.streams, this.took);
  bool get isEmpty => streams.isEmpty;
  ResolvedStream? get primary => streams.isEmpty ? null : streams.first;
}

/// Contacts every source at the same time, checks that links really play,
/// and returns the first good one plus backups. The user never sees a list.
class StreamRace {
  StreamRace._();
  static final instance = StreamRace._();

  final Map<String, Future<RaceResult>> _inflight = {};
  final Map<String, (DateTime, RaceResult)> _memCache = {};
  Box? _stats;

  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 4)
    ..autoUncompress = false;

  /// Starts resolving in the background (title opened, next episode, Continue Watching).
  void prefetch(MediaRequest req) {
    resolve(req).ignore();
  }

  Future<RaceResult> resolve(MediaRequest req, {bool fresh = false}) {
    final key = req.cacheKey;
    final settings = SourceRepository.instance.raceSettings;
    if (!fresh) {
      final c = _memCache[key];
      if (c != null && DateTime.now().difference(c.$1).inMinutes < settings.cacheMinutes && !c.$2.isEmpty) {
        return Future.value(c.$2);
      }
      final f = _inflight[key];
      if (f != null) return f;
    }
    final fut = _race(req, settings).then((r) {
      if (!r.isEmpty) _memCache[key] = (DateTime.now(), r);
      return r;
    }).whenComplete(() => _inflight.remove(key));
    _inflight[key] = fut;
    return fut;
  }

  /// Drop a cached result (e.g. playback failed on every link).
  void invalidate(MediaRequest req) => _memCache.remove(req.cacheKey);

  Future<double> _score(PluginInfo p) async {
    _stats ??= await Hive.openBox('mz_source_stats');
    final s = _stats!.get(p.id) as Map?;
    if (s == null) return p.priority.toDouble();
    final ok = (s['ok'] as num? ?? 0).toDouble(), fail = (s['fail'] as num? ?? 0).toDouble();
    final avgMs = (s['ms'] as num? ?? 2000).toDouble();
    final rate = (ok + 1) / (ok + fail + 2);
    return p.priority + 40 * (rate - 0.5) - (avgMs / 1000).clamp(0, 10) * 2;
  }

  Future<void> _record(String id, bool ok, int ms) async {
    _stats ??= await Hive.openBox('mz_source_stats');
    final s = Map<String, dynamic>.from((_stats!.get(id) as Map?) ?? {'ok': 0, 'fail': 0, 'ms': 2000});
    // Decay old history so a source that recovers climbs back quickly.
    s['ok'] = (s['ok'] as num) * 0.9 + (ok ? 1 : 0);
    s['fail'] = (s['fail'] as num) * 0.9 + (ok ? 0 : 1);
    if (ok) s['ms'] = ((s['ms'] as num) * 0.7 + ms * 0.3).round();
    await _stats!.put(id, s);
  }

  Future<RaceResult> _race(MediaRequest req, RaceSettings st) async {
    final sw = Stopwatch()..start();
    final repo = SourceRepository.instance;
    final plugins = repo.plugins.where((p) => p.kinds.contains(req.kind)).toList();
    if (plugins.isEmpty) return RaceResult([], sw.elapsed);

    final scores = {for (final p in plugins) p.id: await _score(p)};
    plugins.sort((a, b) => scores[b.id]!.compareTo(scores[a.id]!));

    final validated = <ResolvedStream>[];
    final backups = <ResolvedStream>[];
    final done = Completer<void>();
    Timer? grace;
    int pending = 0;

    void finishSoon() {
      grace ??= Timer(Duration(milliseconds: st.graceAfterFirstMs), () {
        if (!done.isCompleted) done.complete();
      });
    }

    var wavesStarted = false;

    Future<void> runOne(PluginInfo p) async {
      pending++;
      final t = Stopwatch()..start();
      bool ok = false;
      try {
        final streams = await SourceEngine.instance.run(p, req, timeout: Duration(milliseconds: st.providerTimeoutMs));
        // Validate this source's links in order until one plays.
        for (final s in streams) {
          if (done.isCompleted) {
            backups.add(s);
            continue;
          }
          if (!ok && await validate(s, timeout: Duration(milliseconds: st.validateTimeoutMs))) {
            s.validated = true;
            validated.add(s);
            ok = true;
            finishSoon();
          } else {
            backups.add(s);
          }
        }
      } catch (_) {}
      await _record(p.id, ok, t.elapsedMilliseconds);
      pending--;
      if (pending == 0 && !done.isCompleted && (validated.isNotEmpty || wavesStarted)) done.complete();
    }

    final waves = <int, List<PluginInfo>>{};
    for (final p in plugins) {
      waves.putIfAbsent(p.wave, () => []).add(p);
    }
    final order = waves.keys.toList()..sort();
    final hard = Timer(Duration(milliseconds: st.hardDeadlineMs), () {
      if (!done.isCompleted) done.complete();
    });

    () async {
      for (var i = 0; i < order.length; i++) {
        for (final p in waves[order[i]]!) {
          runOne(p);
        }
        if (i == order.length - 1) break;
        // Next wave starts after 1.5 s, or straight away if this one found nothing.
        final sw2 = Stopwatch()..start();
        while (sw2.elapsedMilliseconds < 1500 && !done.isCompleted && validated.isEmpty) {
          await Future.delayed(const Duration(milliseconds: 100));
          if (pending == 0) break;
        }
        if (validated.isNotEmpty || done.isCompleted) break;
      }
      wavesStarted = true;
      if (pending == 0 && !done.isCompleted) done.complete();
    }();

    await done.future;
    hard.cancel();
    grace?.cancel();

    int rank(ResolvedStream s) => -(scores[s.source] ?? 0).round();
    int q(ResolvedStream s) => -(int.tryParse(RegExp(r'\d+').firstMatch(s.quality)?.group(0) ?? '') ?? 0);
    validated.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : q(a).compareTo(q(b));
    });
    backups.sort((a, b) => rank(a).compareTo(rank(b)));
    final seen = <String>{};
    final all = [...validated, ...backups].where((s) => seen.add(s.url)).toList();
    return RaceResult(all, sw.elapsed);
  }

  /// True only when the link actually serves video: playlists must parse and
  /// their first segment must download; files must be video and big enough to
  /// be a full title (rejects web pages and short placeholder clips).
  Future<bool> validate(ResolvedStream s, {Duration timeout = const Duration(seconds: 4)}) async {
    try {
      return await _validate(s).timeout(timeout);
    } catch (_) {
      return false;
    }
  }

  Future<(int, Map<String, String>, List<int>, Uri)> _get(Uri uri, Map<String, String> headers,
      {int? rangeEnd, int maxBytes = 512 * 1024}) async {
    int hops = 0;
    while (true) {
      final req = await _http.getUrl(uri);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.userAgentHeader,
          'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36');
      headers.forEach((k, v) => req.headers.set(k, v, preserveHeaderCase: true));
      if (rangeEnd != null) req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-$rangeEnd');
      final res = await req.close();
      if (res.isRedirect && hops < 6) {
        final loc = res.headers.value(HttpHeaders.locationHeader);
        await res.drain();
        if (loc == null) break;
        uri = uri.resolve(loc);
        hops++;
        continue;
      }
      final out = <int>[];
      await for (final chunk in res) {
        out.addAll(chunk);
        if (out.length >= maxBytes) break;
      }
      final h = <String, String>{};
      res.headers.forEach((k, v) => h[k.toLowerCase()] = v.join(', '));
      return (res.statusCode, h, out, uri);
    }
    throw Exception('bad redirect');
  }

  Future<bool> _validate(ResolvedStream s) async {
    final uri = Uri.parse(s.url);
    final looksHls = s.type == 'hls' || s.url.contains('.m3u8');
    if (!looksHls) {
      final (code, h, body, _) = await _get(uri, s.headers, rangeEnd: 4095, maxBytes: 4096);
      if (code != 200 && code != 206) return false;
      final ct = h['content-type'] ?? '';
      if (ct.contains('text/html') || ct.contains('json')) return false;
      if (body.length < 512) return false;
      final total = int.tryParse((h['content-range'] ?? '').split('/').last) ??
          int.tryParse(h['content-length'] ?? '') ??
          0;
      // A real episode/film is never under ~20 MB.
      if (total > 0 && total < 20 * 1024 * 1024) return false;
      return true;
    }
    var (code, _, body, finalUri) = await _get(uri, s.headers);
    if (code != 200) return false;
    var text = utf8.decode(body, allowMalformed: true).trimLeft();
    if (!text.startsWith('#EXTM3U')) return false;
    var lines = text.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty && !l.startsWith('#')).toList();
    if (lines.isEmpty) return false;
    if (text.contains('#EXT-X-STREAM-INF')) {
      // Master playlist: open the first variant.
      final v = finalUri.resolve(lines.first);
      (code, _, body, finalUri) = await _get(v, s.headers);
      if (code != 200) return false;
      text = utf8.decode(body, allowMalformed: true).trimLeft();
      if (!text.startsWith('#EXTM3U')) return false;
      lines = text.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty && !l.startsWith('#')).toList();
      if (lines.isEmpty) return false;
    }
    final seg = finalUri.resolve(lines.first);
    final (sc, sh, sb, _) = await _get(seg, s.headers, rangeEnd: 2047, maxBytes: 2048);
    if (sc != 200 && sc != 206) return false;
    if ((sh['content-type'] ?? '').contains('text/html')) return false;
    return sb.isNotEmpty;
  }
}
