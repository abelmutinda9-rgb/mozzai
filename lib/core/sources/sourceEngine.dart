import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animestream/core/sources/sourceRepository.dart';
import 'package:animestream/core/sources/sourceTypes.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:hive/hive.dart';

/// Runs source plugins inside a hidden in-app browser (Android System WebView).
///
/// Plugins get a real browser engine (WebAssembly, WebCrypto, eval) while all
/// their network traffic goes through [_nativeFetch] here, so there is no CORS
/// and any header can be set. Nothing is shown on screen.
class SourceEngine {
  SourceEngine._();
  static final instance = SourceEngine._();

  HeadlessInAppWebView? _view;
  InAppWebViewController? _ctl;
  Completer<void>? _starting;
  final Set<String> _loaded = {};
  Box? _store;

  bool get isRunning => _ctl != null;

  static const _ua =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..autoUncompress = true
    ..userAgent = _ua;

  Future<void> start() async {
    if (_ctl != null) return;
    if (_starting != null) return _starting!.future;
    _starting = Completer<void>();
    try {
      _store ??= await Hive.openBox('mz_source_store');
      final repo = SourceRepository.instance;
      if (repo.prelude == null) await repo.loadLocal();
      final ready = Completer<void>();
      _view = HeadlessInAppWebView(
        // An https base URL makes this a secure context (WebCrypto, randomUUID).
        initialData: InAppWebViewInitialData(
          data: '<!doctype html><html><head><meta charset="utf-8"></head><body></body></html>',
          baseUrl: WebUri('https://app.mozzai.local/'),
          mimeType: 'text/html',
          encoding: 'utf-8',
        ),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          userAgent: _ua,
          cacheEnabled: false,
          isInspectable: false,
          mediaPlaybackRequiresUserGesture: true,
        ),
        onWebViewCreated: (c) {
          c.addJavaScriptHandler(handlerName: 'mzFetch', callback: (args) => _nativeFetch(args.first as Map));
          c.addJavaScriptHandler(handlerName: 'mzStorage', callback: (args) => _storage(args.first as Map));
          c.addJavaScriptHandler(handlerName: 'mzLog', callback: (args) {
            // ignore: avoid_print
            print('[sources] ${(args.first as Map)['msg']}');
            return {};
          });
        },
        onLoadStop: (c, _) {
          if (!ready.isCompleted) ready.complete();
        },
      );
      await _view!.run();
      await ready.future.timeout(const Duration(seconds: 15));
      _ctl = _view!.webViewController;
      await _ctl!.evaluateJavascript(source: repo.prelude ?? '');
      _loaded.clear();
      _starting!.complete();
    } catch (e) {
      _starting!.completeError(e);
      _starting = null;
      await stop();
      rethrow;
    }
    _starting = null;
  }

  Future<void> stop() async {
    try {
      await _view?.dispose();
    } catch (_) {}
    _view = null;
    _ctl = null;
    _loaded.clear();
  }

  /// Reloads the runtime after an over-the-air update.
  Future<void> reload() async {
    await stop();
    await start();
  }

  Future<void> _ensurePlugin(String id) async {
    if (_loaded.contains(id)) return;
    final code = SourceRepository.instance.codeFor(id);
    if (code == null) throw Exception('plugin $id not installed');
    await _ctl!.evaluateJavascript(source: code);
    _loaded.add(id);
  }

  /// Runs one plugin and returns its raw streams.
  Future<List<ResolvedStream>> run(PluginInfo p, MediaRequest req, {Duration? timeout}) async {
    await start();
    await _ensurePlugin(p.id);
    final res = await _ctl!
        .callAsyncJavaScript(
          functionBody: 'return await MZ.run(id, req);',
          arguments: {'id': p.id, 'req': req.toJson()},
        )
        .timeout(timeout ?? const Duration(seconds: 8));
    final v = res?.value;
    if (v is! Map || v['ok'] != true) return [];
    return ((v['streams'] as List?) ?? [])
        .whereType<Map>()
        .map((m) => ResolvedStream.fromPlugin(p.id, p.name, m))
        .toList();
  }

  /// Calls any method on a plugin (used by anime plugins: episodes / watch).
  Future<dynamic> callPlugin(String id, String method, List<dynamic> args, {Duration? timeout}) async {
    await start();
    await _ensurePlugin(id);
    final res = await _ctl!
        .callAsyncJavaScript(
          functionBody: 'return await MZ.call(id, method, args);',
          arguments: {'id': id, 'method': method, 'args': args},
        )
        .timeout(timeout ?? const Duration(seconds: 25));
    final v = res?.value;
    if (v is! Map) throw Exception('$id: no response');
    if (v['ok'] != true) throw Exception('$id: ${v['error']}');
    return v['value'];
  }

  Future<Map<String, dynamic>> _storage(Map p) async {
    final key = p['key'].toString();
    switch (p['op']) {
      case 'get':
        return {'value': _store?.get(key)};
      case 'set':
        await _store?.put(key, p['value']);
        return {};
      default:
        await _store?.delete(key);
        return {};
    }
  }

  Future<Map<String, dynamic>> _nativeFetch(Map p) async {
    final timeout = Duration(milliseconds: (p['timeoutMs'] as num?)?.toInt() ?? 15000);
    try {
      Uri uri = Uri.parse(p['url'].toString());
      final method = (p['method'] ?? 'GET').toString();
      final headers = Map<String, dynamic>.from(p['headers'] ?? {});
      final body = p['body'] != null ? base64Decode(p['body'].toString()) : null;
      final follow = p['redirect'] != 'manual';

      int hops = 0;
      while (true) {
        final req = await _http.openUrl(hops == 0 ? method : (method == 'HEAD' ? 'HEAD' : 'GET'), uri).timeout(timeout);
        req.followRedirects = false;
        headers.forEach((k, v) => req.headers.set(k, v.toString(), preserveHeaderCase: true));
        if (hops == 0 && body != null) {
          req.contentLength = body.length;
          req.add(body);
        }
        final res = await req.close().timeout(timeout);
        if (follow && res.isRedirect && hops < 8) {
          final loc = res.headers.value(HttpHeaders.locationHeader);
          await res.drain();
          if (loc == null) break;
          uri = uri.resolve(loc);
          hops++;
          continue;
        }
        final bytes = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b)).timeout(timeout);
        final h = <String, String>{};
        res.headers.forEach((k, v) => h[k.toLowerCase()] = v.join(', '));
        return {'status': res.statusCode, 'headers': h, 'body': base64Encode(bytes), 'url': uri.toString()};
      }
      return {'error': 'redirect without location'};
    } catch (e) {
      return {'error': e.toString()};
    }
  }
}
