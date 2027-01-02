import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 自更新服务：逻辑对齐 Mei 的 UpdateRepository（GhReleaseBoost 系）。
///
/// - 镜像配置：远程拉取 `ZHAOSHANHE33/GhReleaseBoost` 的 mirrors.json（raw → jsDelivr
///   → 已有镜像代理），6 小时刷新、版本不倒退、失败保留旧缓存，再失败用内置兜底列表
/// - 查 Release：GitHub API 优先（ETag / 304、10 分钟缓存、手动强刷至少间隔 30 秒、
///   403/429 解析额度重置时间给出提示）→ 网页 releases/latest 的 302 Location 取
///   tag（不占 API 额度）→ Atom 兜底（支持预发布）→ 旧缓存兜底
/// - 下载：多源并发测速按实测速率排序 → 8 秒窗口测速低于 12 KB/s 且有后备源时换源
///   （保留已下字节）→ Range 断点续传 → 大小 + SHA-256 校验
/// - 安装：检查未知来源权限 → 跳转授权 → FileProvider content:// 安装
class AutoUpdateService {
  AutoUpdateService._();

  static const String owner = 'ZHAOSHANHE33';
  static const String repo = 'md3Music-coui';
  static const String preferredAsset = 'MD3Music-standard-arm64-v8a.apk';
  static const String cacheKey = 'coui_update_cache_v1';
  static const String includePrereleaseKey = 'coui_update_include_prerelease';
  static const Duration cacheTtl = Duration(minutes: 10);
  static const Duration forceMinInterval = Duration(seconds: 30);
  static const MethodChannel _channel =
      MethodChannel('com.md3music.md3music/coui_updater');

  // ───────────────────────── 远程镜像配置 ─────────────────────────
  static const String mirrorConfigRawUrl =
      'https://raw.githubusercontent.com/ZHAOSHANHE33/GhReleaseBoost/main/mirrors.json';
  static const String mirrorConfigJsDelivrUrl =
      'https://cdn.jsdelivr.net/gh/ZHAOSHANHE33/GhReleaseBoost@main/mirrors.json';
  static const Duration mirrorRefreshTtl = Duration(hours: 6);
  static const String _mirrorConfigKey = 'coui_mirror_config_v1';
  static const String _mirrorFetchedAtKey = 'coui_mirror_fetched_at';
  static const String _mirrorVersionKey = 'coui_mirror_version';

  /// 内置兜底镜像（与 Mei BUILTIN_MIRRORS 一致）：远程配置没拉到过时使用。
  static const List<List<String>> _builtinMirrors = [
    ['gh-proxy.com', 'https://gh-proxy.com/'],
    ['ghproxy.net', 'https://ghproxy.net/'],
    ['gh.catmak.name', 'https://gh.catmak.name/'],
    ['ghproxy.xzhouqd.com', 'https://ghproxy.xzhouqd.com/'],
    ['hub.ddayh.com', 'https://hub.ddayh.com/'],
    ['gh.idayer.com', 'https://gh.idayer.com/'],
  ];

  static Future<void>? _mirrorRefreshFuture;

  static const int _probeBytes = 48 * 1024;
  static const int _minProbeBytes = 8 * 1024;
  static const Duration _probeTimeout = Duration(seconds: 6);
  static const Duration _probeOverallTimeout = Duration(seconds: 8);
  static const Duration _speedWindow = Duration(seconds: 8);
  static const int _minSpeedBps = 12 * 1024;
  static const Duration _downloadConnectTimeout = Duration(seconds: 20);
  static const Duration _downloadResponseTimeout = Duration(seconds: 15);
  static const Duration _downloadIdleTimeout = Duration(seconds: 20);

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

  // ───────────────────────── 镜像配置读取/刷新 ─────────────────────────

  static List<_Mirror> _parseMirrorConfig(String raw) {
    try {
      final obj = jsonDecode(raw);
      if (obj is! Map) return const [];
      final list = obj['mirrors'];
      if (list is! List) return const [];
      final out = <_Mirror>[];
      for (final item in list) {
        if (item is! Map) continue;
        var prefix = item['prefix']?.toString().trim() ?? '';
        final label = item['label']?.toString().trim() ?? '';
        if (prefix.length <= 8 ||
            !(prefix.startsWith('https://') || prefix.startsWith('http://'))) {
          continue;
        }
        if (!prefix.endsWith('/')) prefix = '$prefix/';
        var host = prefix;
        if (host.startsWith('https://')) host = host.substring(8);
        if (host.startsWith('http://')) host = host.substring(7);
        final slash = host.indexOf('/');
        if (slash >= 0) host = host.substring(0, slash);
        out.add(_Mirror(label.isEmpty ? host : label, prefix));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  static int _mirrorVersionOf(String raw) {
    try {
      final obj = jsonDecode(raw);
      if (obj is Map) return (obj['version'] as num?)?.toInt() ?? 0;
    } catch (_) {}
    return 0;
  }

  /// 当前生效的镜像列表：优先用远程 mirrors.json 的本地缓存，没有缓存/解析失败时用内置兜底。
  static Future<List<_Mirror>> _loadMirrors() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_mirrorConfigKey);
      if (raw != null && raw.isNotEmpty) {
        final parsed = _parseMirrorConfig(raw);
        if (parsed.isNotEmpty) return parsed;
      }
    } catch (_) {}
    return [for (final m in _builtinMirrors) _Mirror(m[0], m[1])];
  }

  /// 异步刷新远程镜像列表：6 小时内不重复请求；全部源失败也记下时间，
  /// 避免每次检查更新都白等几个超时。顺序同 GhReleaseBoost：raw → jsDelivr → 已有镜像代理 raw。
  static Future<void> refreshMirrorsIfStale({bool force = false}) {
    final running = _mirrorRefreshFuture;
    if (running != null) return running;
    final task = _doRefreshMirrors(force: force);
    _mirrorRefreshFuture = task;
    unawaited(task.whenComplete(() {
      if (identical(_mirrorRefreshFuture, task)) _mirrorRefreshFuture = null;
    }));
    return task;
  }

  static Future<void> _doRefreshMirrors({required bool force}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now().millisecondsSinceEpoch;
      final last = prefs.getInt(_mirrorFetchedAtKey) ?? 0;
      if (!force &&
          last > 0 &&
          now - last < mirrorRefreshTtl.inMilliseconds) {
        return;
      }
      final cachedVersion = prefs.getInt(_mirrorVersionKey) ?? 0;
      final current = await _loadMirrors();
      final urls = <String>[
        mirrorConfigRawUrl,
        mirrorConfigJsDelivrUrl,
        for (final m in current.take(2)) '${m.prefix}$mirrorConfigRawUrl',
      ];
      for (final url in urls) {
        final raw = await _httpGetText(url, timeout: const Duration(seconds: 5));
        if (raw == null || raw.trim().isEmpty) continue;
        final parsed = _parseMirrorConfig(raw);
        if (parsed.isEmpty) continue;
        final version = _mirrorVersionOf(raw);
        if (version > 0 && version < cachedVersion) break;
        await prefs.setString(
          _mirrorConfigKey,
          jsonEncode({
            'version': version,
            'fetchedAt': DateTime.now().toUtc().toIso8601String(),
            'mirrors': [
              for (final m in parsed) {'label': m.label, 'prefix': m.prefix},
            ],
          }),
        );
        if (version > cachedVersion) {
          await prefs.setInt(_mirrorVersionKey, version);
        }
        break;
      }
      await prefs.setInt(_mirrorFetchedAtKey, DateTime.now().millisecondsSinceEpoch);
    } catch (_) {}
  }

  static Future<String?> _httpGetText(
    String url, {
    required Duration timeout,
    Map<String, String>? headers,
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'MD3Music-COUI-Updater');
      headers?.forEach((k, v) => req.headers.set(k, v));
      final resp = await req.close().timeout(timeout);
      if (resp.statusCode != 200) return null;
      final buf = BytesBuilder();
      await for (final chunk in resp.timeout(timeout)) {
        buf.add(chunk);
        if (buf.length > 512 * 1024) break;
      }
      return utf8.decode(buf.takeBytes(), allowMalformed: true);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  // ───────────────────────── 查询最新版本 ─────────────────────────

  /// 查最新 Release 及其 APK 资产；includePrerelease 控制是否纳入预发布版。
  static Future<UpdateRelease?> checkLatest({
    bool force = false,
    bool? includePrerelease,
  }) async {
    final pre = includePrerelease ?? await getIncludePrerelease();
    // 后台刷新镜像配置，不阻塞检查更新（下一次请求就用新列表）。
    unawaited(refreshMirrorsIfStale());
    final now = DateTime.now().millisecondsSinceEpoch;
    final cache = await _readCacheEntry();
    final bool cacheCompatible = cache != null && (pre || !cache.release.prerelease);
    if (cacheCompatible && cache != null) {
      final age = now - cache.fetchedAt;
      // 10 分钟内一律用缓存；点「重新检查」也至少间隔 30 秒，避免连点耗光额度。
      if (age >= 0 &&
          (force
              ? age < forceMinInterval.inMilliseconds
              : age < cacheTtl.inMilliseconds)) {
        return cache.release;
      }
    }

    String? apiError;
    final api = await _fetchFromApi(
      pre: pre,
      etag: (cacheCompatible && cache != null) ? cache.etag : '',
    );
    switch (api.kind) {
      case _ApiKind.ok:
        final release = api.release!;
        await _writeCache(release, etag: api.etag, usedApi: true);
        return release;
      case _ApiKind.notModified:
        if (cacheCompatible && cache != null) {
          await _writeCache(cache.release, etag: cache.etag, usedApi: cache.usedApi);
          return cache.release;
        }
        break;
      case _ApiKind.failed:
        apiError = api.message;
        break;
    }

    // 接口不可用（额度用完、超时、被墙）时改走网页跳转：读 releases/latest 的 302
    // Location 拿 tag，这条请求打的是 github.com 页面而不是 API，不占那 60 次额度。
    // 预发布版只在 API / Atom 里能区分出来，所以该模式下跳过这条兜底。
    if (!pre) {
      final fromTag = await _fetchLatestTag();
      if (fromTag != null) return fromTag;
    }

    // Atom 兜底（不占 API 额度，且支持预发布）。
    final atomList = await _fetchFromAtom();
    if (atomList.isNotEmpty) {
      final latest = pre
          ? atomList.first
          : atomList.firstWhere(
              (r) => !r.prerelease,
              orElse: () => atomList.first,
            );
      if (latest.bestApk != null) {
        await _writeCache(latest, etag: '', usedApi: false);
        return latest;
      }
    }

    // 查询失败但有缓存时退回缓存，至少让用户看到上次的结果。
    if (cache != null && (pre || !cache.release.prerelease)) return cache.release;
    throw UpdateException(
      (apiError != null && apiError.isNotEmpty)
          ? apiError
          : '检查更新失败，请检查网络',
    );
  }

  static Future<_ApiResult> _fetchFromApi({
    required bool pre,
    required String etag,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = Uri.parse(pre
          ? 'https://api.github.com/repos/$owner/$repo/releases?per_page=30'
          : 'https://api.github.com/repos/$owner/$repo/releases/latest');
      final req = await client.getUrl(uri);
      req.headers.set('Accept', 'application/vnd.github+json');
      req.headers.set('X-GitHub-Api-Version', '2022-11-28');
      req.headers.set('User-Agent', 'MD3Music-COUI-Updater');
      if (etag.isNotEmpty) req.headers.set(HttpHeaders.ifNoneMatchHeader, etag);
      final resp = await req.close().timeout(const Duration(seconds: 10));
      final status = resp.statusCode;
      final body = await utf8.decoder
          .bind(resp)
          .join()
          .timeout(const Duration(seconds: 10));
      if (status == 304) return const _ApiResult.notModified();
      if (status == 200) {
        final dynamic decoded = jsonDecode(body);
        final List<dynamic> list = decoded is List ? decoded : [decoded];
        final releases = list
            .whereType<Map<String, dynamic>>()
            .map(_parseApiRelease)
            .whereType<UpdateRelease>()
            .toList();
        if (releases.isEmpty) {
          return const _ApiResult.failed('还没有发布可用的版本');
        }
        final latest = pre
            ? releases.first
            : releases.firstWhere(
                (r) => !r.prerelease,
                orElse: () => releases.first,
              );
        if (latest.bestApk == null) {
          return const _ApiResult.failed('最新版本里没有可安装的 APK');
        }
        return _ApiResult.ok(latest, resp.headers.value('etag') ?? etag);
      }
      if (status == 403 || status == 429) {
        return _ApiResult.failed(_describeRateLimit(resp, status));
      }
      if (status == 404) return const _ApiResult.failed('还没有发布可用的版本');
      return _ApiResult.failed('检查更新失败（HTTP $status）');
    } on TimeoutException {
      return const _ApiResult.failed('连接 GitHub 超时，请检查网络后重试');
    } catch (_) {
      return const _ApiResult.failed('无法获取更新信息，请检查网络');
    } finally {
      client.close(force: true);
    }
  }

  /// 把 HTTP 403/429 翻译成用户能照着做的提示（额度按出口 IP 算）。
  static String _describeRateLimit(HttpClientResponse resp, int status) {
    final resetSeconds =
        int.tryParse(resp.headers.value('x-ratelimit-reset') ?? '');
    final remaining = resp.headers.value('x-ratelimit-remaining');
    if (resetSeconds != null || remaining == '0') {
      final resetMs = (resetSeconds ?? 0) * 1000;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (resetMs > nowMs) {
        final local = DateTime.fromMillisecondsSinceEpoch(resetMs);
        final hh = local.hour.toString().padLeft(2, '0');
        final mm = local.minute.toString().padLeft(2, '0');
        return 'GitHub 接口额度已用完（未登录 60 次/小时，同一网络下的设备共用），'
            '$hh:$mm 后可重试，也可以直接打开下载页';
      }
      return 'GitHub 接口额度刚刚恢复，请再试一次';
    }
    return 'GitHub 暂时拒绝了请求（HTTP $status），换网络或稍后再试';
  }

  static Future<String?> _resolveLatestTag(String url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'MD3Music-COUI-Updater');
      // 不跟随重定向：只读 302 的 Location 里的 tag。
      req.followRedirects = false;
      final resp = await req.close().timeout(const Duration(seconds: 6));
      final loc = resp.headers.value(HttpHeaders.locationHeader) ?? '';
      final m = RegExp(r'''/releases/tag/([^/?#\s"']+)''').firstMatch(loc);
      if (m == null) return null;
      final rawTag = m.group(1) ?? '';
      if (rawTag.isEmpty) return null;
      try {
        return Uri.decodeComponent(rawTag);
      } catch (_) {
        return rawTag;
      }
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// 网页跳转兜底：`releases/latest` 会 302 到 `/releases/tag/<tag>`，从 Location 抓 tag。
  /// 镜像会返回相对路径（`/https://github.com/.../releases/tag/v1.2.3`），所以只用正则
  /// 匹配 `/releases/tag/` 之后的一段，不依赖完整 URL 形状。
  static Future<UpdateRelease?> _fetchLatestTag() async {
    final webUrl = 'https://github.com/$owner/$repo/releases/latest';
    List<_Mirror> mirrors = const [];
    try {
      mirrors = await _loadMirrors();
    } catch (_) {}
    final candidates = <String>[
      webUrl,
      for (final m in mirrors.take(6)) '${m.prefix}$webUrl',
    ];
    for (final url in candidates) {
      final tag = await _resolveLatestTag(url);
      if (tag == null || tag.isEmpty) continue;
      final pre = RegExp(r'-(rc|beta|alpha|pre)', caseSensitive: false).hasMatch(tag);
      if (pre) continue;
      final cached = await _readCacheEntry(ignoreTtl: true);
      final _CachedRelease? matched =
          (cached != null && cached.release.tag == tag) ? cached : null;
      final version = _stripV(tag);
      if (version.isEmpty) continue;
      return UpdateRelease(
        tag: tag,
        version: version,
        title: matched != null ? matched.release.title : 'MD3Music $version',
        notes: matched != null ? matched.release.notes : '',
        pageUrl: 'https://github.com/$owner/$repo/releases/tag/${Uri.encodeComponent(tag)}',
        prerelease: false,
        assets: [
          UpdateAsset(
            name: preferredAsset,
            size: 0,
            downloadUrl:
                'https://github.com/$owner/$repo/releases/download/${Uri.encodeComponent(tag)}/$preferredAsset',
            digest: '',
            sizeExact: false,
          ),
        ],
        build: matched != null ? matched.release.build : 0,
      );
    }
    return null;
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
    String? digest =
        asset.digest.trim().isEmpty ? null : asset.digest.trim();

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

    try {
      await refreshMirrorsIfStale().timeout(const Duration(seconds: 8));
    } catch (_) {}
    final mirrors = await _loadMirrors();
    final path = asset.downloadUrl.replaceFirst(RegExp(r'^https?://'), '');
    final sources = <_DownloadSource>[
      for (final m in mirrors) _DownloadSource(m.label, '${m.prefix}$path'),
      _DownloadSource('直连 GitHub', asset.downloadUrl),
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
      final hasFallback = i + 1 < ranked.length;
      final result = await _trySource(
        source,
        part,
        expectedSize: sizeExact ? expectedSize : 0,
        hasFallback: hasFallback,
        onProgress: onProgress,
      );
      if (result.ok) {
        final got = part.existsSync() ? part.lengthSync() : 0;
        if (sizeExact && got != expectedSize) {
          part.deleteSync();
          lastError = '${source.label} 下载不完整（$got / $expectedSize 字节）';
          if (hasFallback) {
            onProgress?.call(0, expectedSize, 0, '切换下载线路…');
          }
          continue;
        }
        try {
          digest ??= await _fetchDigest(asset);
        } catch (_) {}
        if (digest != null && digest.isNotEmpty && !_sha256Matches(part, digest)) {
          part.deleteSync();
          lastError = '${source.label} 校验失败，已切换线路重试';
          if (hasFallback) {
            onProgress?.call(0, expectedSize, 0, '切换下载线路…');
          }
          continue;
        }
        _finishPart(part, dest);
        onProgress?.call(got, got, 0, source.label);
        return dest;
      }
      lastError = '${source.label}：${result.reason ?? '下载失败'}';
      if (hasFallback) {
        onProgress?.call(
          part.existsSync() ? part.lengthSync() : 0,
          expectedSize,
          0,
          '切换下载线路…',
        );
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

  static Future<_CachedRelease?> _readCacheEntry({bool ignoreTtl = false}) async {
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
      if (rel == null) return null;
      return _CachedRelease(
        release: rel,
        fetchedAt: ts,
        etag: obj['etag']?.toString() ?? '',
        usedApi: obj['usedApi'] as bool? ?? false,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> _writeCache(
    UpdateRelease rel, {
    required String etag,
    required bool usedApi,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(cacheKey, jsonEncode({
        'fetchedAt': DateTime.now().millisecondsSinceEpoch,
        'usedApi': usedApi,
        'etag': etag,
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

  /// 并发探测各源实际吞吐，按实测速率从高到低排序；探测失败的排到最后
  /// （仍会尝试，可能只是瞬时抖动）。单源最多等 [_probeTimeout]，读满
  /// [_probeBytes] 或读到流结束为止，读到的不足 [_minProbeBytes] 视为死源。
  static Future<List<_DownloadSource>> _rankSources(
      List<_DownloadSource> sources) async {
    final bpsList = await Future.wait(sources.map((s) => _probeSource(s)
        .timeout(_probeOverallTimeout, onTimeout: () => 0)));
    final probed = <_ProbedSource>[];
    for (var i = 0; i < sources.length; i++) {
      probed.add(_ProbedSource(sources[i], bpsList[i]));
    }
    probed.sort((a, b) => b.bps.compareTo(a.bps));
    return [for (final e in probed) e.source];
  }

  static Future<int> _probeSource(_DownloadSource s) async {
    final client = HttpClient()..connectionTimeout = _probeTimeout;
    try {
      final req = await client.getUrl(Uri.parse(s.url));
      req.headers.set('User-Agent', 'MD3Music-COUI-Updater');
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-${_probeBytes - 1}');
      final resp = await req.close().timeout(_probeTimeout);
      if (resp.statusCode != 200 && resp.statusCode != 206) return 0;
      final sw = Stopwatch()..start();
      final buf = BytesBuilder();
      await for (final chunk in resp.timeout(_probeTimeout)) {
        buf.add(chunk);
        if (buf.length >= _probeBytes) break;
      }
      sw.stop();
      final got = buf.length;
      if (got < _minProbeBytes) return 0;
      final ms = sw.elapsedMilliseconds < 1 ? 1 : sw.elapsedMilliseconds;
      return (got * 1000) ~/ ms;
    } catch (_) {
      return 0;
    } finally {
      client.close(force: true);
    }
  }

  /// 用单个源写 `.part`。已有内容时带 `Range` 续传；每 [_speedWindow] 统计一次速度，
  /// 低于阈值且还有后备源时返回 Switch 让上层换源（已下字节保留）。
  static Future<_TryResult> _trySource(
    _DownloadSource source,
    File part, {
    required int expectedSize,
    required bool hasFallback,
    void Function(int received, int total, int speedBps, String source)?
        onProgress,
  }) async {
    final client = HttpClient()..connectionTimeout = _downloadConnectTimeout;
    try {
      var existing = part.existsSync() ? part.lengthSync() : 0;
      if (expectedSize > 0 && existing > expectedSize) {
        part.deleteSync();
        existing = 0;
      }
      final req = await client.getUrl(Uri.parse(source.url));
      req.headers.set('User-Agent', 'MD3Music-COUI-Updater');
      if (existing > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$existing-');
      final resp = await req.close().timeout(_downloadResponseTimeout);
      final status = resp.statusCode;
      if (status != 200 && status != 206) {
        return _TryResult.switchSource('HTTP $status');
      }
      final append = status == 206 && existing > 0;
      final remaining = resp.contentLength;
      var total = expectedSize > 0 ? expectedSize : 0;
      if (total <= 0) {
        final cr = resp.headers.value(HttpHeaders.contentRangeHeader);
        if (cr != null) {
          final slash = cr.lastIndexOf('/');
          if (slash >= 0) {
            total = int.tryParse(cr.substring(slash + 1).trim()) ?? 0;
          }
        }
      }
      if (total <= 0 && remaining > 0) {
        total = append ? existing + remaining : remaining;
      }
      var written = append ? existing : 0;
      final raf = part.openSync(mode: append ? FileMode.append : FileMode.write);
      var windowAt = DateTime.now().millisecondsSinceEpoch;
      var windowBytes = 0;
      var speed = 0;
      var lastPct = -1;
      var lastEmitAt = windowAt;
      String? switchReason;
      try {
        if (append && raf.lengthSync() != existing) {
          raf.truncateSync(existing);
          raf.setPositionSync(existing);
        }
        onProgress?.call(written, total, 0, source.label);
        await for (final chunk in resp.timeout(_downloadIdleTimeout)) {
          raf.writeFromSync(chunk);
          written += chunk.length;
          windowBytes += chunk.length;
          final now = DateTime.now().millisecondsSinceEpoch;
          final elapsed = now - windowAt;
          if (elapsed >= 500) {
            speed = (windowBytes * 1000) ~/ elapsed;
          }
          final pct = total > 0
              ? ((written * 100) ~/ total).clamp(0, 100).toInt()
              : 0;
          if (pct != lastPct || now - lastEmitAt >= 350) {
            lastPct = pct;
            lastEmitAt = now;
            onProgress?.call(written, total, speed, source.label);
          }
          if (elapsed >= _speedWindow.inMilliseconds) {
            final winSpeed = (windowBytes * 1000) ~/ elapsed;
            speed = winSpeed;
            windowAt = now;
            windowBytes = 0;
            final unfinished = total <= 0 || written < total;
            if (hasFallback && unfinished && winSpeed < _minSpeedBps) {
              onProgress?.call(written, total, winSpeed, source.label);
              switchReason = '当前源过慢（${winSpeed ~/ 1024} KB/s）';
              break;
            }
          }
        }
      } finally {
        raf.closeSync();
      }
      if (switchReason != null) return _TryResult.switchSource(switchReason);
      if (total > 0 && written < total) {
        return _TryResult.switchSource('连接中断（$written / $total 字节）');
      }
      onProgress?.call(written, total, speed, source.label);
      return const _TryResult.done();
    } catch (e) {
      return _TryResult.switchSource(
        '网络中断：${e.toString().replaceFirst('Exception: ', '')}',
      );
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
    // 估算大小（Atom / 网页兜底）不可靠：只有摘要匹配才认，否则重新下载。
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
    final expected =
        (hex.startsWith('sha256:') ? hex.substring(7) : hex).trim().toLowerCase();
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
      req.headers.set('User-Agent', 'MD3Music-COUI-Updater');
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

class _Mirror {
  const _Mirror(this.label, this.prefix);
  final String label;
  final String prefix;
}

enum _ApiKind { ok, notModified, failed }

class _ApiResult {
  const _ApiResult.ok(UpdateRelease this.release, this.etag)
      : kind = _ApiKind.ok,
        message = null;
  const _ApiResult.notModified()
      : kind = _ApiKind.notModified,
        release = null,
        etag = '',
        message = null;
  const _ApiResult.failed(String this.message)
      : kind = _ApiKind.failed,
        release = null,
        etag = '';

  final _ApiKind kind;
  final UpdateRelease? release;
  final String etag;
  final String? message;
}

class _CachedRelease {
  const _CachedRelease({
    required this.release,
    required this.fetchedAt,
    required this.etag,
    required this.usedApi,
  });

  final UpdateRelease release;
  final int fetchedAt;
  final String etag;
  final bool usedApi;
}

class _DownloadSource {
  const _DownloadSource(this.label, this.url);
  final String label;
  final String url;
}

class _ProbedSource {
  const _ProbedSource(this.source, this.bps);
  final _DownloadSource source;
  final int bps;
}

class _TryResult {
  const _TryResult.done()
      : ok = true,
        reason = null;
  const _TryResult.switchSource(String this.reason) : ok = false;

  final bool ok;
  final String? reason;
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

  /// [size] 是否为精确字节数。GitHub API 给的是精确值；Atom / 网页兜底从页面
  /// HTML 抓的「23.1 MB」或拿不到体积时只是估算，只能拿来画进度，不能当完整性校验依据。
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
