import 'dart:convert';
import 'dart:io';

import 'package:animestream/core/sources/sourceTypes.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Over-the-air source updates.
///
/// On launch the app reads `manifest.json` from the mozzai-sources repo,
/// downloads only the files whose version changed, verifies each file's
/// SHA-256 against the manifest, and swaps the new set in. If anything fails
/// it keeps the last working set; with no network it uses what is on disk;
/// on a fresh install with no network it uses the copy bundled in the APK.
class SourceRepository {
  SourceRepository._();
  static final instance = SourceRepository._();

  /// Raw base of the source repo. Change here to point at a fork.
  static const String repoBase = 'https://raw.githubusercontent.com/abelmutinda9-rgb/mozzai-sources/main/dist';

  /// App build number of the source engine; the manifest's `minAppBuild`
  /// gates plugins that need a newer APK.
  static const int engineBuild = 5;

  Directory? _dir;
  Map<String, dynamic>? _manifest;
  final Map<String, String> _code = {};
  String? _prelude;

  Map<String, dynamic>? get manifest => _manifest;
  String? get prelude => _prelude;
  String? codeFor(String id) => _code[id];

  List<PluginInfo> get plugins => ((_manifest?['plugins'] as List?) ?? [])
      .map((e) => PluginInfo.fromJson(e as Map))
      .where((p) => p.enabled && _code.containsKey(p.id))
      .toList();

  RaceSettings get raceSettings => RaceSettings.fromJson(_manifest?['race'] as Map?);

  Future<Directory> _root() async {
    if (_dir != null) return _dir!;
    final base = await getApplicationSupportDirectory();
    _dir = Directory('${base.path}/mz_sources');
    await _dir!.create(recursive: true);
    return _dir!;
  }

  static String _sha(String s) => sha256.convert(utf8.encode(s)).toString();

  /// Loads whatever is available locally (disk, then bundled asset). Fast, no network.
  Future<void> loadLocal() async {
    final dir = await _root();
    final mf = File('${dir.path}/manifest.json');
    if (await mf.exists()) {
      try {
        final m = jsonDecode(await mf.readAsString()) as Map<String, dynamic>;
        if (await _loadFromDisk(m, dir)) return;
      } catch (_) {}
    }
    await _loadBundled();
  }

  Future<bool> _loadFromDisk(Map<String, dynamic> m, Directory dir) async {
    final pre = File('${dir.path}/prelude.js');
    if (!await pre.exists()) return false;
    final preCode = await pre.readAsString();
    if (_sha(preCode) != m['prelude']['sha256']) return false;
    final code = <String, String>{};
    for (final p in (m['plugins'] as List)) {
      final f = File('${dir.path}/${p['file']}');
      if (!await f.exists()) continue;
      final c = await f.readAsString();
      if (_sha(c) == p['sha256']) code[p['id']] = c;
    }
    _manifest = m;
    _prelude = preCode;
    _code
      ..clear()
      ..addAll(code);
    return true;
  }

  Future<void> _loadBundled() async {
    try {
      final m = jsonDecode(await rootBundle.loadString('assets/sources/manifest.json')) as Map<String, dynamic>;
      _prelude = await rootBundle.loadString('assets/sources/prelude.js');
      _code.clear();
      for (final p in (m['plugins'] as List)) {
        try {
          _code[p['id']] = await rootBundle.loadString('assets/sources/${p['file']}');
        } catch (_) {}
      }
      _manifest = m;
    } catch (_) {}
  }

  /// Checks the repo for changes. Returns true when a new set was installed.
  Future<bool> update() async {
    try {
      final res = await http
          .get(Uri.parse('$repoBase/manifest.json?t=${DateTime.now().millisecondsSinceEpoch ~/ 60000}'))
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return false;
      final remote = jsonDecode(res.body) as Map<String, dynamic>;
      if ((remote['schema'] ?? 1) != 1) return false;
      if (_manifest != null && remote['updated'] == _manifest!['updated']) return false;

      final dir = await _root();
      final staging = Directory('${dir.path}/.staging');
      if (await staging.exists()) await staging.delete(recursive: true);
      await Directory('${staging.path}/plugins').create(recursive: true);

      Future<String?> fetchVerified(String file, String hash, String? have) async {
        if (have != null && _sha(have) == hash) return have; // unchanged, reuse
        final r = await http.get(Uri.parse('$repoBase/$file')).timeout(const Duration(seconds: 20));
        if (r.statusCode != 200) return null;
        final body = utf8.decode(r.bodyBytes);
        return _sha(body) == hash ? body : null;
      }

      final pre = await fetchVerified(remote['prelude']['file'], remote['prelude']['sha256'], _prelude);
      if (pre == null) return false;
      await File('${staging.path}/prelude.js').writeAsString(pre);

      final minBuild = (remote['minAppBuild'] as num?)?.toInt() ?? 0;
      final newCode = <String, String>{};
      for (final p in (remote['plugins'] as List)) {
        if ((p['minAppBuild'] as num?) != null && engineBuild < (p['minAppBuild'] as num)) continue;
        final c = await fetchVerified(p['file'], p['sha256'], _code[p['id']]);
        if (c == null) {
          // Keep the old copy of this plugin if the download failed.
          if (_code[p['id']] != null) newCode[p['id']] = _code[p['id']]!;
          continue;
        }
        newCode[p['id']] = c;
      }
      if (minBuild > engineBuild && newCode.isEmpty) return false;

      for (final e in newCode.entries) {
        await File('${staging.path}/plugins/${e.key}.js').writeAsString(e.value);
      }
      // Keep last-good copy for rollback, then swap in the new set.
      final backup = Directory('${dir.path}/.previous');
      if (await backup.exists()) await backup.delete(recursive: true);
      await backup.create();
      for (final name in ['manifest.json', 'prelude.js']) {
        final f = File('${dir.path}/$name');
        if (await f.exists()) await f.copy('${backup.path}/$name');
      }
      final oldPlugins = Directory('${dir.path}/plugins');
      if (await oldPlugins.exists()) await oldPlugins.rename('${backup.path}/plugins');
      await Directory('${staging.path}/plugins').rename('${dir.path}/plugins');
      await File('${staging.path}/prelude.js').copy('${dir.path}/prelude.js');
      await File('${dir.path}/manifest.json').writeAsString(jsonEncode(remote));

      _manifest = remote;
      _prelude = pre;
      _code
        ..clear()
        ..addAll(newCode);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Restores the previous source set (used when a new set fails health checks).
  Future<bool> rollback() async {
    final dir = await _root();
    final backup = Directory('${dir.path}/.previous');
    if (!await backup.exists()) return false;
    try {
      final cur = Directory('${dir.path}/plugins');
      if (await cur.exists()) await cur.delete(recursive: true);
      await Directory('${backup.path}/plugins').rename('${dir.path}/plugins');
      await File('${backup.path}/prelude.js').copy('${dir.path}/prelude.js');
      await File('${backup.path}/manifest.json').copy('${dir.path}/manifest.json');
      await backup.delete(recursive: true);
      await loadLocal();
      return true;
    } catch (_) {
      return false;
    }
  }
}
