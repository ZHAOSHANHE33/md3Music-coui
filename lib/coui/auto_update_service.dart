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
    // API 与 Atom 并行竞速：API 被限流/超时的时候不必干等它，Atom 先回来就用 Atom。
    final apiFuture = _fetchFromApi();
    final atomFuture = _fetchFromAtom();
    List<UpdateRelease>? apiList;
    List<UpdateRelease>? atomList;
    final completer = Completer<List<UpdateRelease>?>();
    var settled = 0;
    void settle() {
      settled++;
      final List<UpdateRelease>? pick =
          (apiList != null && apiList!.isNotEmpty)
              ? apiList
              : (atomList != null && atomList!.isNotEmpty ? atomList : null);
      if (pick != null && !completer.isCompleted) {
        completer.complete(pick);
      } else if (settled == 2 && !completer.isCompleted) {
        completer.complete(null);
      }
    }

    apiFuture.then((v) {
      apiList = v;
      settle();
    }, onError: (_) => settle());
    atomFuture.then((v) {
      atomList = v;
      settle();
    }, onError: (_) => settle());
    final List<UpdateRelease>? raced = await completer.future
        .timeout(const Duration(seconds: 14), onTimeout: () => null);
    final bool usedApi = raced != null && identical(raced, apiList);
    final list = raced ?? <UpdateRelease>[];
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

  /// CI 构建时通过 `--dart-define=COUI_BUILD=…` 注入的精确 build 号（0 = 未注入）。
  static const int ciBuildOverride = int.fromEnvironment('COUI_BUILD');

  /// 把 `PackageInfo.buildNumber`（即 APK 的 versionCode）还原成 CI build 号。
  ///
  /// 坑：Flutter `--split-per-abi` 会给每个 ABI 的 APK 重写 versionCode：
  /// `ABI 序号 * 1000 + 原始 versionCode`（arm64-v8a = 2，所以 CI build 62
  /// 的包装到手机上 versionCode 是 2062；上游 6.5.0+57 是 2057，可互相印证）。
  /// 直接拿 versionCode 和 Release 说明里的 build 号（62、64…）比，2062 > 64
  /// 永不成立，界面就卡在「已是最新」、「下载更新」置灰。
  /// 这里剥掉 ABI 偏移；旧版 Flutter 的 `versionCode * 1000 + ABI 序号`
  /// （≥ 10000）也一并兼容。新构建优先用编译期注入的 COUI_BUILD，连偏移都不用猜。
  static int installedBuildFrom(String buildNumber) {
    if (ciBuildOverride > 0) return ciBuildOverride;
    final raw = int.tryParse(buildNumber.trim()) ?? 0;
    if (raw <= 0) return 0;
    if (raw < 1000) return raw;
    if (raw < 10000) return raw % 1000;
    return raw ~/ 1000;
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

  /// 清理 updates 目录下遗留的 APK / .part 安装包。
  ///
  /// 只能在安全时机调用（如应用冷启动）：`installApk` 只是 startActivity 拉起
  /// 系统安装器后立刻返回，安装器随后才异步读取 FileProvider 指向的 APK。
  /// v6.6.0 在安装发起后立即删除，安装器读不到文件导致安装静默失败，下次再点
  /// 下载又重复被删——死循环。这里保留 [minAge]：跳过太新的文件，确保即便
  /// 冷启动时系统安装器正打开着，也不会把刚拉起的那一份误删。
  static Future<void> cleanupDownloads({
    Duration minAge = const Duration(minutes: 30),
  }) async {
    try {
      final dir = await downloadDir();
      final now = DateTime.now();
      for (final entity in dir.listSync()) {
        if (entity is! File) continue;
        final path = entity.path;
        if (!path.endsWith(preferredAsset) &&
            !path.endsWith('$preferredAsset.part')) {
          continue;
        }
        try {
          if (now.difference(entity.lastModifiedSync()) < minAge) continue;
          entity.deleteSync();
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// 多源测速 → 换源 → Range 断点续传 → SHA-256 校验。
  ///
  /// [versionTag] 用于区分不同版本的同名 APK：旧版本下到一半的文件不会被
  /// 新版本误当「已下载完成」直接拿去安装（例如 rc.3 → rc.5 同名同大小）。
  static Future<File> download(
    UpdateAsset asset, {
    void Function(int received, int total, int speedBps, String source)?
        onProgress,
    String? versionTag,
  }) async {
    final dir = await downloadDir();
    final prefix = (versionTag == null || versionTag.trim().isEmpty)
        ? ''
        : '${versionTag.trim()}-';
    final dest = File('${dir.path}/$prefix$preferredAsset');
    final part = File('${dest.path}.part');
    final expectedSize = asset.size;
    final bool sizeExact = asset.sizeExact && expectedSize > 0;
    String? digest = asset.digest;

    if (_isComplete(dest, expectedSize, digest, sizeExact: sizeExact)) {
      final n = dest.lengthSync();
      onProgress?.call(n, n, 0, '本地已有安装包');
      return dest;
    }
    if (_isComplete(part, expectedSize, digest, sizeExact: sizeExact)) {
      _finishPart(part, dest);
      final n = dest.lengthSync();
      onProgress?.call(n, n, 0, '已下载完成');
      return dest;
    }

    final sources = <_DownloadSource>[
      _DownloadSource('官方直连', asset.downloadUrl),
      for (final mirror in mirrors)
        _DownloadSource(
            mirror.replaceFirst('https://', '').replaceFirst('/', ''),
            '$mirror${asset.downloadUrl.replaceFirst(RegExp(r'^https?://'), '')}'),
    ];
    onProgress?.call(
      part.existsSync() ? part.lengthSync() : 0,
      expectedSize,
      0,
      '正在测试下载线路…',
    );
    final ranked = await _rankSources(sources);
    String lastError = '没有可用的下载源';

    for (var i = 0; i < ranked.length; i++) {
      final source = ranked[i];
      try {
        await _downloadFrom(
            source, part, expectedSize, sizeExact, onProgress);
        final got = part.existsSync() ? part.lengthSync() : 0;
        if (sizeExact && got != expectedSize) {
          part.deleteSync();
          lastError = '${source.label} 下载不完整（$got / $expectedSize 字节）';
          continue;
        }
        digest ??= await _fetchDigest(asset);
        if (digest != null &&
            digest!.isNotEmpty &&
            !_sha256Matches(part, digest!)) {
          part.deleteSync();
          lastError = '${source.label} 校验失败，已切换线路重试';
          continue;
        }
        _finishPart(part, dest);
        onProgress?.call(got, got, 0, source.label);
        return dest;
      } catch (e) {
        lastError =
            '${source.label} 失败：${e.toString().replaceFirst('Exception: ', '')}';
        if (i + 1 < ranked.length) {
          onProgress?.call(0, expectedSize, 0, '切换下载线路…');
        }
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
      final resp = await req.close().timeout(const Duration(seconds: 8));
      final body = await utf8.decoder
          .bind(resp)
          .join()
          .timeout(const Duration(seconds: 8));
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
              sizeExact: (a['size_exact'] as bool?) ?? true,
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
      // 只解析最近 6 条（一个页面看得到的最新版本都在里面），资产页并行拉取。
      final entries = RegExp(r'<entry>([\s\S]*?)</entry>')
          .allMatches(xml)
          .take(6)
          .toList();
      final parsed = <({String tag, String title, String notes, bool pre})>[];
      for (final m in entries) {
        final body = m.group(1) ?? '';
        final title = _xmlText(body, 'title');
        final link = RegExp(r'<link[^>]*href="([^"]+)"[^>]*rel="alternate"')
                .firstMatch(body)?.group(1) ??
            '';
        final tag =
            link.split('/').lastWhere((s) => s.isNotEmpty, orElse: () => '');
        if (tag.isEmpty) continue;
        final content = _xmlText(body, 'content');
        final notes = content
            .replaceAll('&lt;', '<')
            .replaceAll('&gt;', '>')
            .replaceAll('&quot;', '"')
            .replaceAll('&#39;', "'")
            .replaceAll('&amp;', '&');
        parsed.add((
          tag: tag,
          title: title,
          notes: notes,
          pre: RegExp(r'-(rc|beta|alpha|pre)', caseSensitive: false)
              .hasMatch(tag),
        ));
      }
      final assetLists = await Future.wait(
        parsed.map((e) => _fetchExpandedAssets(e.tag)),
      );
      final out = <UpdateRelease>[];
      for (var i = 0; i < parsed.length; i++) {
        final e = parsed[i];
        out.add(UpdateRelease(
          tag: e.tag,
          version: _stripV(e.tag),
          title: e.title,
          notes: e.notes,
          pageUrl: 'https://github.com/$owner/$repo/releases/tag/${e.tag}',
          prerelease: e.pre,
          assets: assetLists[i],
          build: parseBuild(e.notes),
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
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 4);
    try {
      final url =
          'https://github.com/$owner/$repo/releases/expanded_assets/${Uri.encodeComponent(tag)}';
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'MD3Music-COUI-Updater');
      final resp = await req.close().timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) return const [];
      final html = await utf8.decoder
          .bind(resp)
          .join()
          .timeout(const Duration(seconds: 8));
      final out = <UpdateAsset>[];
      for (final m in RegExp(r'href="([^"]+\.apk)"').allMatches(html)) {
        final raw = m.group(1) ?? '';
        final name = raw.split('/').last.split('?').first;
        if (name.isEmpty) continue;
        // 文件大小不在 <a> 内，而在紧随其后的兄弟节点（<span>23.1 MB</span>）。
        final tailEnd =
            m.end + 900 < html.length ? m.end + 900 : html.length;
        final tail = html.substring(m.end, tailEnd);
        final sizeMatch =
            RegExp(r'>\s*([\d.]+)\s*([KMGT]?B)\s*<').firstMatch(tail);
        out.add(UpdateAsset(
          name: name,
          size: _parseSize(sizeMatch == null
              ? null
              : '${sizeMatch.group(1)}${sizeMatch.group(2)}'),
          downloadUrl:
              raw.startsWith('http') ? raw : 'https://github.com$raw',
          digest: '',
          sizeExact: false,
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
    final mul = {
      '': 1,
      'K': 1024,
      'M': 1024 * 1024,
      'G': 1024 * 1024 * 1024,
      'T': 1024 * 1024 * 1024 * 1024,
    };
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
                    'size_exact': a.sizeExact,
                  })
              .toList(),
        },
      }));
    } catch (_) {}
  }

  // ───────────────────────── 下载引擎 ─────────────────────────

  /// 并行探测各线路首包速度：总预算 1.6s，超时未回的线路排到最后兜底。
  ///
  /// 与 GhReleaseBoost（OkHttp 6s connect/read，等全部完成才排序）相比：
  /// 这里单源 1.2s 连接 + 900ms 读超时，整体最多等 [_probeBudget] 就开下，
  /// 不会因为某条死镜像把「正在测试下载线路…」拖到十几秒。
  static const Duration _probeBudget = Duration(milliseconds: 1600);

  static Future<List<_DownloadSource>> _rankSources(
      List<_DownloadSource> sources) async {
    final results = <(_DownloadSource, int)>[];
    final done = Completer<void>();
    var pending = sources.length;
    void onOne((_DownloadSource, int)? r) {
      if (r != null) results.add(r);
      pending--;
      if (pending <= 0 && !done.isCompleted) done.complete();
    }

    for (final s in sources) {
      _probeSource(s).then(onOne, onError: (_) => onOne(null));
    }
    await Future.any([
      done.future,
      Future<void>.delayed(_probeBudget),
    ]);
    if (results.isEmpty) return sources;
    results.sort((a, b) => b.$2.compareTo(a.$2));
    final ranked = results.map((e) => e.$1).toList();
    for (final s in sources) {
      if (!ranked.contains(s)) ranked.add(s);
    }
    return ranked;
  }

  static Future<(_DownloadSource, int)?> _probeSource(_DownloadSource s) {
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 1200);
    final sw = Stopwatch()..start();
    Future<(_DownloadSource, int)?> run() async {
      try {
        final req = await client.getUrl(Uri.parse(s.url));
        req.headers.set('Range', 'bytes=0-${_probeBytes - 1}');
        req.headers.set('User-Agent', 'MD3Music-COUI-Updater');
        final resp =
            await req.close().timeout(const Duration(milliseconds: 1300));
        if (resp.statusCode != 200 && resp.statusCode != 206) return null;
        final buf = BytesBuilder();
        await for (final chunk
            in resp.timeout(const Duration(milliseconds: 900))) {
          buf.add(chunk);
          if (buf.length >= _probeBytes) break;
        }
        final data = buf.takeBytes();
        if (data.length < 1024) return null;
        return (s, (data.length * 1000) ~/ (sw.elapsedMilliseconds + 1));
      } catch (_) {
        return null;
      } finally {
        sw.stop();
        client.close(force: true);
      }
    }

    return run().timeout(_probeBudget, onTimeout: () {
      client.close(force: true);
      return null;
    });
  }

  static Future<void> _downloadFrom(
    _DownloadSource source,
    File part,
    int expectedSize,
    bool sizeExact,
    void Function(int received, int total, int speedBps, String source)?
        onProgress,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      var start = 0;
      if (part.existsSync()) {
        start = part.lengthSync();
        if (sizeExact && expectedSize > 0 && start >= expectedSize) {
          part.deleteSync();
          start = 0;
        }
      }
      final req = await client.getUrl(Uri.parse(source.url));
      req.headers.set('User-Agent', 'MD3Music-COUI-Updater');
      if (start > 0) req.headers.set('Range', 'bytes=$start-');
      final resp = await req.close().timeout(const Duration(seconds: 9));
      if (resp.statusCode != 200 && resp.statusCode != 206) {
        throw UpdateException('HTTP ${resp.statusCode}');
      }
      // 200 = 服务端忽略了 Range、给的是完整文件，必须从头写。
      if (resp.statusCode == 200 && start > 0) {
        part.deleteSync();
        start = 0;
      }
      // 总大小优先级：API 精确大小 → Content-Range 里的精确总长
      // → Content-Length → Atom 页面估算值（仅用于画进度，不参与校验）。
      var total = sizeExact ? expectedSize : 0;
      if (total <= 0) {
        final cr = resp.headers.value('content-range');
        if (cr != null) {
          final slash = cr.lastIndexOf('/');
          if (slash >= 0) {
            total = int.tryParse(cr.substring(slash + 1).trim()) ?? 0;
          }
        }
      }
      if (total <= 0 && resp.contentLength > 0) total = resp.contentLength;
      final bool totalIsEstimate = total <= 0;
      if (total <= 0) total = expectedSize;

      final raf =
          part.openSync(mode: start > 0 ? FileMode.append : FileMode.write);
      try {
        if (start > 0) raf.truncateSync(start);
        var written = start;
        // 进度按「上次上报值」节流：百分比变化或每 350ms 至少回调一次（刷新速度/已下载量）。
        var lastEmitAt = DateTime.now().millisecondsSinceEpoch;
        var lastPct = -1;
        var windowAt = lastEmitAt;
        var windowBytes = 0;
        var speed = 0;
        onProgress?.call(written, total, 0, source.label);
        await for (final chunk in resp) {
          raf.writeFromSync(chunk);
          written += chunk.length;
          windowBytes += chunk.length;
          final now = DateTime.now().millisecondsSinceEpoch;
          final elapsed = now - windowAt;
          if (elapsed >= 500) {
            speed = (windowBytes * 1000) ~/ elapsed;
            windowAt = now;
            windowBytes = 0;
          }
          final int pct;
          if (total > 0) {
            pct = ((written * 100) ~/ total)
                .clamp(0, totalIsEstimate ? 99 : 100)
                .toInt();
          } else {
            pct = 0;
          }
          if (pct != lastPct || now - lastEmitAt >= 350) {
            lastPct = pct;
            lastEmitAt = now;
            onProgress?.call(written, total, speed, source.label);
          }
        }
        onProgress?.call(written, total, speed, source.label);
      } finally {
        raf.closeSync();
      }
    } finally {
      client.close(force: true);
    }
  }

  static bool _isComplete(
    File file,
    int expectedSize,
    String? digest, {
    bool sizeExact = true,
  }) {
    if (!file.existsSync()) return false;
    final hasDigest = digest != null && digest.isNotEmpty;
    if (sizeExact && expectedSize > 0) {
      if (file.lengthSync() != expectedSize) return false;
      if (hasDigest && !_sha256Matches(file, digest)) return false;
      return true;
    }
    // 估算大小（Atom 兜底）不可靠：只有摘要匹配才认，否则重新下载。
    if (!hasDigest) return false;
    return file.lengthSync() > 0 && _sha256Matches(file, digest);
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
    this.sizeExact = true,
  });

  final String name;
  final int size;
  final String downloadUrl;
  final String digest;

  /// [size] 是否为精确字节数。GitHub API 给的是精确值；Atom 兜底从页面
  /// HTML 抓的「23.1 MB」只是估算，只能拿来画进度，不能当完整性校验依据。
  final bool sizeExact;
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
