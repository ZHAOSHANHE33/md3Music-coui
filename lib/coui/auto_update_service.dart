import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 自更新服务：逻辑完整复用本地 GhReleaseBoost 项目。
///
/// - 查 Release：GitHub API 优先，失败/限流退回 releases.atom + expanded_assets（不占 API 额度）
/// - 结果缓存 10 分钟
/// - 下载：多源测速排序 → 慢速自动换源 → Range 断点续传 → 大小 + SHA-256 校验
/// - 安装：检查未知来源权限 → 跳转授权 → FileProvider content:// 安装
class AutoUpdateService {
  AutoUpdateService._();

  static const String owner = 'ZHAOSHANHE33';
  static const String repo = 'md3Music-coui';
  static const String preferredAsset = 'MD3Music-standard-arm64-v8a.apk';
  static const String cacheKey = 'coui_update_cache_v1';
  static const String includePrereleaseKey = 'coui_update_include_prerelease';
  static const Duration cacheTtl = Duration(minutes: 10);
  static const MethodChannel _channel =
      MethodChannel('com.md3music.md3music/coui_updater');

  /// 与 GhReleaseBoost DownloadEngine.DEFAULT_MIRRORS 一致，官方直连始终兜底。
  static const List<String> mirrors = [
    'https://ghfast.top/',
    'https://ghproxy.net/',
    'https://gh-proxy.com/',
    'https://github.moeyy.xyz/',
  ];

  static const int _probeBytes = 48 * 1024;
  static const int _probeTimeoutMs = 6000;

  static String get releasesUrl =>
      'https://api.github.com/repos/$owner/$repo/releases?per_page=30';
  static String get repoPageUrl => 'https://github.com/$owner/$repo';

  /// 是否检查预发布版（开关持久化）。
  static Future<bool> getIncludePrerelease() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(includePrereleaseKey) ?? false;
  }

  static Future<void> setIncludePrerelease(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(includePrereleaseKey, value);
  }

  /// 查最新 Release 及其 APK 资产；includePrerelease 控制是否纳入预发布版。
  static Future<UpdateRelease?> checkLatest({
    bool force = false,
    bool? includePrerelease,
  }) async {
    final pre = includePrerelease ?? await getIncludePrerelease();
    if (!force) {
      final cached = await _readCache();
      if (cached != null && (pre || !cached.prerelease)) return cached;
    }
    final releases = await _fetchFromApi();
    final usedApi = releases != null;
    final list = releases ?? await _fetchFromAtom();
    if (list.isEmpty) {
      final stale = await _readCache(ignoreTtl: true);
      if (stale != null && (pre || !stale.prerelease)) return stale;
      throw const UpdateException('无法获取更新信息，请检查网络');
    }
    final latest = pre
        ? list.first
        : list.firstWhere(
            (r) => !r.prerelease,
            orElse: () => list.first,
          );
    await _writeCache(latest, usedApi: usedApi);
    return latest;
  }

  static String _stripV(String s) {
    var r = s.trim();
    if (r.startsWith('v') || r.startsWith('V')) r = r.substring(1);
    return r;
  }

  /// 与 GhReleaseBoost SelfUpdater.compareVersions 完全一致。
  static int compareVersions(String lhs, String rhs) {
    List<int> parts(String s) {
      final buf = StringBuffer();
      for (final c in _stripV(s).codeUnits) {
        if ((c >= 48 && c <= 57) || c == 46) {
          buf.writeCharCode(c);
        } else {
          break;
        }
      }
      return buf.toString().split('.').map((e) => int.tryParse(e) ?? 0).toList();
    }
    final a = parts(lhs);
    final b = parts(rhs);
    final maxLen = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < maxLen; i++) {
      final x = i < a.length ? a[i] : 0;
      final y = i < b.length ? b[i] : 0;
      if (x != y) return x.compareTo(y);
    }
    return 0;
  }

  static bool isNewer(String remote, String current) =>
      compareVersions(remote, current) > 0;

  /// 从 Release 说明里的隐藏标记读取 build 号：`<!-- coui:build=61 -->`。
  /// 读不到返回 0（走纯版本号兜底判断）。
  static int parseBuild(String? notes) {
    if (notes == null || notes.isEmpty) return 0;
    final m = RegExp(r'<!--\s*coui:build=(\d+)\s*-->').firstMatch(notes);
    return int.tryParse(m?.group(1) ?? '') ?? 0;
  }

  /// 是否提示有可用更新。修复「6.5.2 正式版号 > 6.5.2-rc.4」导致 pre 永远判「已是最新」：
  ///
  /// 1. 主版本号（数字部分）远端更高 → 有更新；更低 → 没有；
  /// 2. 主版本号相同且两端都有 build 号 → 比 build 号（逐 RC 递增，最准确）；
  /// 3. 主版本号相同、缺 build 号 → 远端是预发布版就视为可更新
  ///    （我们的 RC 构建 versionName 不带 -rc 后缀，不能靠语义比较 `<`）。
  static bool isUpdateAvailable(
    UpdateRelease remote, {
    required String currentVersion,
    int currentBuild = 0,
  }) {
    final cmp = compareVersions(remote.version, currentVersion);
    if (cmp > 0) return true;
    if (cmp < 0) return false;
    if (remote.build > 0 && currentBuild > 0) return remote.build > currentBuild;
    return remote.prerelease;
  }

  static Future<Directory> downloadDir() async {
    final dir = Directory('${(await getApplicationSupportDirectory()).path}/updates');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// 多源测速 → 换源 → Range 断点续传 → SHA-256 校验。
  ///
  /// [versionTag] 用于区分不同版本的同名 APK：旧版本下到一半的文件不会被
  /// 新版本误当「已下载完成」直接拿去安装（例如 rc.3 → rc.5 同名同大小）。
  static Future<File> download(
    UpdateAsset asset, {
    void Function(int percent, int speedBps, String source)? onProgress,
    String? versionTag,
  }) async {
    final dir = await downloadDir();
    final prefix = (versionTag == null || versionTag.trim().isEmpty)
        ? ''
        : '${versionTag.trim()}-';
    final dest = File('${dir.path}/$prefix$preferredAsset');
    final part = File('${dest.path}.part');
    final expectedSize = asset.size;
    String? digest = asset.digest;

    if (_isComplete(dest, expectedSize, digest)) {
      onProgress?.call(100, 0, '本地已有文件');
      return dest;
    }
    if (_isComplete(part, expectedSize, digest)) {
      _finishPart(part, dest);
      onProgress?.call(100, 0, '已下载完成');
      return dest;
    }

    final sources = <_DownloadSource>[
      _DownloadSource('官方直连', asset.downloadUrl),
      for (final mirror in mirrors)
        _DownloadSource(mirror.replaceFirst('https://', '').replaceFirst('/', ''),
            '$mirror${asset.downloadUrl.replaceFirst(RegExp(r'^https?://'), '')}'),
    ];
    final ranked = await _rankSources(sources);
    String lastError = '没有可用的下载源';

    for (var i = 0; i < ranked.length; i++) {
      final source = ranked[i];
      try {
        await _downloadFrom(source, part, expectedSize, onProgress);
        if (expectedSize > 0 && part.lengthSync() != expectedSize) {
          lastError = '下载不完整（${part.lengthSync()} / $expectedSize 字节）';
          continue;
        }
        digest ??= await _fetchDigest(asset);
        if (digest != null && digest!.isNotEmpty && !_sha256Matches(part, digest!)) {
          part.deleteSync();
          throw const UpdateException('SHA-256 校验失败，文件可能被篡改');
        }
        _finishPart(part, dest);
        onProgress?.call(100, 0, source.label);
        return dest;
      } on UpdateException {
        rethrow;
      } catch (e) {
        lastError = '${source.label} 失败：${e.toString().replaceFirst('Exception: ', '')}';
        continue;
      }
    }
    throw UpdateException(lastError);
  }

  static Future<bool> canInstall() async {
    try {
      final res = await _channel.invokeMethod<bool>('canInstall');
      return res ?? false;
    } on PlatformException {
      return false;
    }
  }

  static Future<void> openInstallPermission() async {
    try {
      await _channel.invokeMethod<void>('openInstallPermission');
    } on PlatformException {
      // 忽略：某些 ROM 没有该设置页
    }
  }

  static Future<bool> installApk(File file) async {
    try {
      final res = await _channel.invokeMethod<bool>('install', {
        'path': file.absolute.path,
      });
      return res ?? false;
    } on PlatformException {
      return false;
    }
  }

  // ───────────────────────── GitHub API / Atom ─────────────────────────

  static Future<List<UpdateRelease>?> _fetchFromApi() async {
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(Uri.parse(releasesUrl));
      req.headers.set('Accept', 'application/vnd.github+json');
      req.headers.set('X-GitHub-Api-Version', '2022-11-28');
      req.headers.set('User-Agent', 'MD3Music-COUI-Updater');
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final body = await utf8.decoder.bind(resp).join();
      if (resp.statusCode != 200) return null;
      final arr = jsonDecode(body) as List<dynamic>;
      return arr
          .whereType<Map<String, dynamic>>()
          .map(_parseApiRelease)
          .where((r) => r != null)
          .cast<UpdateRelease>()
          .toList();
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static UpdateRelease? _parseApiRelease(Map<String, dynamic> o) {
    final tag = o['tag_name']?.toString().trim();
    if (tag == null || tag.isEmpty) return null;
    final assets = (o['assets'] as List<dynamic>? ?? [])
        .whereType<Map<String, dynamic>>()
        .map((a) => UpdateAsset(
              name: a['name']?.toString() ?? '',
              size: (a['size'] as num?)?.toInt() ?? 0,
              downloadUrl: a['browser_download_url']?.toString() ?? '',
              digest: a['digest']?.toString() ?? '',
            ))
        .where((a) => a.name.isNotEmpty && a.downloadUrl.isNotEmpty)
        .toList();
    final name = o['name']?.toString();
    final body = o['body']?.toString() ?? '';
    return UpdateRelease(
      tag: tag,
      version: _stripV(tag),
      title: (name == null || name.isEmpty) ? tag : name,
      notes: body,
      pageUrl: o['html_url']?.toString() ?? '',
      prerelease: o['prerelease'] as bool? ?? false,
      assets: assets,
      build: parseBuild(body),
    );
  }

  /// Atom 兜底：不消耗 GitHub API 额度。
  static Future<List<UpdateRelease>> _fetchFromAtom() async {
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(
          Uri.parse('https://github.com/$owner/$repo/releases.atom'));
      req.headers.set('User-Agent', 'MD3Music-COUI-Updater');
      final resp = await req.close().timeout(const Duration(seconds: 20));
      if (resp.statusCode != 200) return const [];
      final xml = await utf8.decoder.bind(resp).join();
      final entries = RegExp(r'<entry>([\s\S]*?)</entry>').allMatches(xml).toList();
      final out = <UpdateRelease>[];
      for (final m in entries) {
        final body = m.group(1) ?? '';
        final title = _xmlText(body, 'title');
        final updated = _xmlText(body, 'updated');
        final link = RegExp(r'<link[^>]*href="([^"]+)"[^>]*rel="alternate"')
            .firstMatch(body)?.group(1) ?? '';
        final tag = link.split('/').lastWhere((s) => s.isNotEmpty, orElse: () => '');
        if (tag.isEmpty) continue;
        final content = _xmlText(body, 'content');
        final notes = content
            .replaceAll('&lt;', '<').replaceAll('&gt;', '>')
            .replaceAll('&quot;', '"').replaceAll('&#39;', "'")
            .replaceAll('&amp;', '&');
        final assets = await _fetchExpandedAssets(tag);
        out.add(UpdateRelease(
          tag: tag,
          version: _stripV(tag),
          title: title,
          notes: notes,
          pageUrl: 'https://github.com/$owner/$repo/releases/tag/$tag',
          prerelease: RegExp(r'-(rc|beta|alpha|pre)', caseSensitive: false)
              .hasMatch(tag),
          assets: assets,
          build: parseBuild(notes),
        ));
      }
      return out;
    } catch (_) {
      return const [];
    } finally {
      client.close(force: true);
    }
  }

  static Future<List<UpdateAsset>> _fetchExpandedAssets(String tag) async {
    final client = HttpClient();
    try {
      final url =
          'https://github.com/$owner/$repo/releases/expanded_assets/${Uri.encodeComponent(tag)}';
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'MD3Music-COUI-Updater');
      final resp = await req.close().timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) return const [];
      final html = await utf8.decoder.bind(resp).join();
      final out = <UpdateAsset>[];
      for (final m in RegExp(
              r'href="([^"]+\.apk)"[^>]*>(?:[\s\S]{0,400}?)</a>')
          .allMatches(html)) {
        final raw = m.group(1) ?? '';
        final name = raw.split('/').last.split('?').first;
        final sizeMatch = RegExp(r'([\d.]+\s*[KMG]?B)').firstMatch(m.group(0) ?? '');
        out.add(UpdateAsset(
          name: name,
          size: _parseSize(sizeMatch?.group(1)),
          downloadUrl: raw.startsWith('http')
              ? raw
              : 'https://github.com$raw',
          digest: '',
        ));
      }
      return out;
    } catch (_) {
      return const [];
    } finally {
      client.close(force: true);
    }
  }

  static String _xmlText(String xml, String tag) {
    final m = RegExp('<$tag[^>]*>([\\s\\S]*?)</$tag>').firstMatch(xml);
    return m?.group(1)?.trim() ?? '';
  }

  static int _parseSize(String? s) {
    if (s == null) return 0;
    final m = RegExp(r'([\d.]+)\s*([KMG]?)B', caseSensitive: false).firstMatch(s);
    if (m == null) return 0;
    final n = double.tryParse(m.group(1) ?? '0') ?? 0;
    final mul = {'': 1, 'K': 1024, 'M': 1024 * 1024, 'G': 1024 * 1024 * 1024};
    return (n * (mul[m.group(2)?.toUpperCase()] ?? 1)).toInt();
  }

  /// 与 GhReleaseBoost AssetRanker.pickBestApk 同口径：优先标准 arm64 包。
  static UpdateAsset? pickBestApk(List<UpdateAsset> assets) {
    final apks = assets.where((a) => a.name.toLowerCase().endsWith('.apk')).toList();
    if (apks.isEmpty) return null;
    for (final a in apks) {
      if (a.name == preferredAsset) return a;
    }
    for (final a in apks) {
      final n = a.name.toLowerCase();
      if (n.contains('arm64') && !n.contains('tv') && !n.contains('apple')) return a;
    }
    return apks.first;
  }

  // ───────────────────────── 缓存 ─────────────────────────

  static Future<UpdateRelease?> _readCache({bool ignoreTtl = false}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(cacheKey);
      if (raw == null) return null;
      final obj = jsonDecode(raw) as Map<String, dynamic>;
      final ts = (obj['fetchedAt'] as num?)?.toInt() ?? 0;
      if (!ignoreTtl &&
          DateTime.now().millisecondsSinceEpoch - ts > cacheTtl.inMilliseconds) {
        return null;
      }
      final rel = _parseApiRelease((obj['release'] as Map<String, dynamic>));
      return rel;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _writeCache(UpdateRelease rel, {required bool usedApi}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(cacheKey, jsonEncode({
        'fetchedAt': DateTime.now().millisecondsSinceEpoch,
        'usedApi': usedApi,
        'release': {
          'tag_name': rel.tag,
          'name': rel.title,
          'body': rel.notes,
          'html_url': rel.pageUrl,
          'prerelease': rel.prerelease,
          'assets': rel.assets
              .map((a) => {
                    'name': a.name,
                    'size': a.size,
                    'browser_download_url': a.downloadUrl,
                    'digest': a.digest,
                  })
              .toList(),
        },
      }));
    } catch (_) {}
  }

  // ───────────────────────── 下载引擎 ─────────────────────────

  static Future<List<_DownloadSource>> _rankSources(
      List<_DownloadSource> sources) async {
    final results = <(_DownloadSource, int)>[];
    for (final s in sources) {
      final sw = Stopwatch()..start();
      int received = 0;
      try {
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: _probeTimeoutMs);
        final req = await client.getUrl(Uri.parse(s.url));
        req.headers.set('Range', 'bytes=0-${_probeBytes - 1}');
        req.headers.set('User-Agent', 'MD3Music-COUI-Updater');
        final resp = await req.close().timeout(const Duration(seconds: _probeTimeoutMs));
        final data = await resp
            .timeout(const Duration(seconds: _probeTimeoutMs))
            .fold<BytesBuilder>(BytesBuilder(), (b, chunk) => b..add(chunk))
            .then((b) => b.takeBytes());
        received = data.length;
        client.close(force: true);
        if (received < 1024) continue;
      } catch (_) {
        continue;
      } finally {
        sw.stop();
      }
      if (received > 0) {
        results.add((s, (received * 1000) ~/ (sw.elapsedMilliseconds + 1)));
      }
    }
    if (results.isEmpty) return sources;
    results.sort((a, b) => b.$2.compareTo(a.$2));
    return results.map((e) => e.$1).toList();
  }

  static Future<void> _downloadFrom(
    _DownloadSource source,
    File part,
    int expectedSize,
    void Function(int percent, int speedBps, String source)? onProgress,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      var start = 0;
      if (part.existsSync()) {
        start = part.lengthSync();
        if (expectedSize > 0 && start >= expectedSize) {
          part.deleteSync();
          start = 0;
        }
      }
      final req = await client.getUrl(Uri.parse(source.url));
      req.headers.set('User-Agent', 'MD3Music-COUI-Updater');
      if (start > 0) req.headers.set('Range', 'bytes=$start-');
      final resp = await req.close().timeout(const Duration(seconds: 30));
      final acceptRanges = resp.headers.value('accept-ranges');
      if (start > 0 && resp.statusCode != 206 && acceptRanges != 'bytes') {
        start = 0;
      }
      if (resp.statusCode != 200 && resp.statusCode != 206) {
        throw UpdateException('HTTP ${resp.statusCode}');
      }
      final raf = part.openSync(mode: FileMode.write);
      try {
        if (start == 0) {
          raf.truncateSync(0);
        } else {
          raf.setPositionSync(start);
        }
        var written = start;
        final total = expectedSize > 0
            ? expectedSize
            : (resp.contentLength > 0 ? resp.contentLength : -1);
        var lastPercent = -1;
        var windowAt = DateTime.now().millisecondsSinceEpoch;
        var windowBytes = 0;
        var speed = 0;
        await for (final chunk in resp) {
          raf.writeFromSync(chunk);
          written += chunk.length;
          windowBytes += chunk.length;
          final now = DateTime.now().millisecondsSinceEpoch;
          if (now - windowAt >= 8000) {
            speed = (windowBytes * 1000) ~/ (now - windowAt);
            windowAt = now;
            windowBytes = 0;
          }
          if (total > 0) {
            final pct = ((written * 100) ~/ total).clamp(0, 100).toInt();
            if (pct != lastPercent) {
              lastPercent = pct;
              onProgress?.call(pct, speed, source.label);
            }
          }
        }
      } finally {
        raf.closeSync();
      }
    } finally {
      client.close(force: true);
    }
  }

  static bool _isComplete(File file, int expectedSize, String? digest) {
    if (!file.existsSync()) return false;
    if (expectedSize > 0 && file.lengthSync() != expectedSize) return false;
    if (digest != null && digest.isNotEmpty && !_sha256Matches(file, digest)) {
      return false;
    }
    return expectedSize > 0;
  }

  static void _finishPart(File part, File dest) {
    if (dest.existsSync()) dest.deleteSync();
    try {
      part.renameSync(dest.path);
    } catch (_) {
      part.copySync(dest.path);
      part.deleteSync();
    }
  }

  static bool _sha256Matches(File file, String hex) {
    final expected = (hex.startsWith('sha256:') ? hex.substring(7) : hex).trim().toLowerCase();
    if (expected.length != 64) return true;
    final actual = sha256.convert(file.readAsBytesSync()).toString();
    return actual == expected;
  }

  /// 从 asset.digest 或同名 .sha256 文件推导摘要。
  static Future<String?> _fetchDigest(UpdateAsset asset) async {
    if (asset.digest.toLowerCase().startsWith('sha256:')) return asset.digest;
    final base = asset.downloadUrl.substring(0, asset.downloadUrl.length - asset.name.length);
    final url = '${base}${asset.name}.sha256';
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse(url));
      final resp = await req.close().timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return null;
      final text = (await utf8.decoder.bind(resp).join()).trim().split(' ').first;
      return text.length == 64 ? 'sha256:$text' : null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }
}

class UpdateException implements Exception {
  const UpdateException(this.message);
  final String message;

  @override
  String toString() => message;
}

class _DownloadSource {
  const _DownloadSource(this.label, this.url);
  final String label;
  final String url;
}

class UpdateAsset {
  const UpdateAsset({
    required this.name,
    required this.size,
    required this.downloadUrl,
    this.digest = '',
  });

  final String name;
  final int size;
  final String downloadUrl;
  final String digest;
}

class UpdateRelease {
  const UpdateRelease({
    required this.tag,
    required this.version,
    required this.title,
    required this.notes,
    required this.pageUrl,
    required this.prerelease,
    required this.assets,
    this.build = 0,
  });

  final String tag;
  final String version;
  final String title;
  final String notes;
  final String pageUrl;
  final bool prerelease;
  final List<UpdateAsset> assets;

  /// 由 CI 写入 Release 说明的递增 build 号（解析不到为 0）。
  final int build;

  UpdateAsset? get bestApk => AutoUpdateService.pickBestApk(assets);

  /// 展示给用户的更新说明：去掉 CI 用的隐藏 build 标记。
  String get displayNotes =>
      notes.replaceAll(RegExp(r'<!--\s*coui:build=\d+\s*-->'), '').trim();
}
