import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'auto_update_service.dart';
import 'coui_effects.dart';
import 'coui_theme.dart';

/// 软件更新页：样式对齐 PUIInstaller 的 OTA 页，逻辑复用 GhReleaseBoost。
class UpdatePage extends StatefulWidget {
  const UpdatePage({super.key});

  @override
  State<UpdatePage> createState() => _UpdatePageState();
}

class _UpdatePageState extends State<UpdatePage> {
  String _currentVersion = '…';
  int _currentBuild = 0;
  bool _loading = true;
  bool _checking = false;
  UpdateRelease? _release;
  String? _failureReason;
  bool _downloading = false;
  int _progress = 0;
  int _received = 0;
  int _total = 0;
  int _speed = 0;
  String _progressSource = '';
  bool _includePrerelease = false;

  bool get _hasUpdate => _release != null &&
      AutoUpdateService.isUpdateAvailable(
        _release!,
        currentVersion: _currentVersion,
        currentBuild: _currentBuild,
      );

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted) {
        setState(() {
          _currentVersion = info.version;
          _currentBuild = AutoUpdateService.installedBuildFrom(info.buildNumber);
        });
      }
    } catch (_) {}
    _includePrerelease = await AutoUpdateService.getIncludePrerelease();
    await _check();
  }

  Future<void> _check({bool force = false}) async {
    if (_checking || _downloading) return;
    setState(() {
      _checking = true;
      _loading = true;
      _failureReason = null;
    });
    try {
      final rel = await AutoUpdateService.checkLatest(
        force: force,
        includePrerelease: _includePrerelease,
      );
      if (!mounted) return;
      if (rel == null || rel.bestApk == null) {
        setState(() => _failureReason = '最新 Release 中没有 APK 资产');
      } else {
        setState(() => _release = rel);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _failureReason =
            e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() {
        _checking = false;
        _loading = false;
      });
    }
  }

  Future<void> _downloadAndInstall(UpdateAsset asset) async {
    if (_downloading) return;
    // Android 8+ 首次应用内更新需先授权「安装未知应用」；
    // 未授权时引导去系统设置，避免白下载一个装不了的 APK。
    if (!await AutoUpdateService.canInstall()) {
      if (mounted) _toast('请先开启「允许从此来源安装」，再点下载更新');
      await AutoUpdateService.openInstallPermission();
      return;
    }
    setState(() {
      _downloading = true;
      _progress = 0;
      _received = 0;
      _total = asset.size;
      _speed = 0;
      _progressSource = '';
    });
    try {
      final file = await AutoUpdateService.download(
        asset,
        versionTag: _release?.tag,
        onProgress: (received, total, speed, source) {
          if (!mounted) return;
          setState(() {
            _received = received;
            if (total > 0) _total = total;
            _speed = speed;
            _progressSource = source;
            _progress = _total > 0
                ? ((received * 100) ~/ _total).clamp(0, 100).toInt()
                : 0;
          });
        },
      );
      final ok = await AutoUpdateService.installApk(file);
      // 安装发起后绝对不能马上删 APK：installApk 只是 startActivity 拉起系统
      // 安装器后立即返回，安装器随后才异步读取该文件，提前删除会让安装静默失败，
      // 再次点击下载又重复被删（v6.6.0 的死循环）。
      // 遗留安装包统一由下次冷启动时的 cleanupDownloads() 清理。
      if (!ok && mounted) {
        _toast('已下载 APK，请手动打开安装：${file.path}');
      }
    } catch (e) {
      if (mounted) {
        _toast('下载失败：${e.toString().replaceFirst('Exception: ', '')}');
      }
    } finally {
      if (mounted) {
        setState(() {
          _downloading = false;
          _progress = 0;
          _received = 0;
          _speed = 0;
          _progressSource = '';
        });
      }
    }
  }

  static String _fmtBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '$bytes B';
  }

  static String _fmtSpeed(int bps) {
    if (bps >= 1024 * 1024) {
      return '${(bps / (1024 * 1024)).toStringAsFixed(1)} MB/s';
    }
    if (bps >= 1024) return '${(bps / 1024).toStringAsFixed(0)} KB/s';
    return '$bps B/s';
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _openGitHub() async {
    final uri = Uri.parse(AutoUpdateService.repoPageUrl);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  String get _statusText {
    if (_loading) return '检查中…';
    if (_failureReason != null) return '未联网';
    return _hasUpdate ? '发现新版本' : '已是最新';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ext = CouiThemeExtension.of(context);
    final canDownload = _release != null && _hasUpdate && !_downloading;

    return Scaffold(
      appBar: AppBar(title: const Text('软件更新')),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
              children: [
                _buildBanner(scheme, ext),
                const SizedBox(height: 14),
                _InfoCard(
                  current: _currentBuild > 0
                      ? '$_currentVersion ($_currentBuild)'
                      : _currentVersion,
                  latest: _release == null
                      ? null
                      : (_release!.build > 0
                          ? '${_release!.version} (${_release!.build})'
                          : _release!.version),
                  status: _statusText,
                  contourAlpha: ext.contourAlpha,
                ),
                const SizedBox(height: 14),
                _CleanCard(
                  radius: 24,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  child: SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('检查预发布版', style: TextStyle(fontSize: 14)),
                    subtitle: const Text('开启后可检测 Pre / RC 版本', style: TextStyle(fontSize: 12)),
                    value: _includePrerelease,
                    onChanged: (v) async {
                      setState(() => _includePrerelease = v);
                      await AutoUpdateService.setIncludePrerelease(v);
                      await _check(force: true);
                    },
                  ),
                ),
                if (_failureReason == null) ...[
                  const SizedBox(height: 14),
                  _buildNotesCard(scheme),
                ] else ...[
                  const SizedBox(height: 12),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      _failureReason!,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                    ),
                  ),
                ],
                if (_downloading && _progressSource.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '下载源：$_progressSource',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                            Text(
                              '$_progress%',
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            value: _received > 0 && _total > 0
                                ? (_received / _total).clamp(0.0, 1.0).toDouble()
                                : null,
                            minHeight: 4,
                          ),
                        ),
                        if (_received > 0 && _total > 0) ...[
                          const SizedBox(height: 4),
                          Text(
                            '${_fmtBytes(_received)} / ${_fmtBytes(_total)}'
                            '${_speed > 0 ? ' · ${_fmtSpeed(_speed)}' : ''}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 16),
              ],
            ),
          ),
          _buildActions(scheme, ext, canDownload),
        ],
      ),
    );
  }

  Widget _buildBanner(ColorScheme scheme, CouiThemeExtension ext) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: AspectRatio(
        aspectRatio: 2,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: ext.isDark
                  ? [
                      const Color(0xFF273B63),
                      const Color(0xFF35548A),
                      scheme.primary.withValues(alpha: 0.45),
                    ]
                  : [
                      const Color(0xFFEDF6E2),
                      const Color(0xFFD8EDCB),
                      const Color(0xFFC4E2B7),
                    ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: Stack(
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _BannerGlowPainter(
                    alpha: ext.contourAlpha,
                    dark: ext.isDark,
                  ),
                ),
              ),
              Align(
                alignment: Alignment.bottomLeft,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
                  child: Text(
                    'MD3Music COUI',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.2,
                      color: ext.isDark ? Colors.white : const Color(0xFF22262B),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNotesCard(ColorScheme scheme) {
    final notes = _release?.displayNotes ?? '';
    return _CleanCard(
      radius: 24,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _hasUpdate ? '更新日志' : '当前版本日志',
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
          ),
          const SizedBox(height: 10),
          Text(
            notes.isEmpty ? '该版本没有填写更新说明' : notes,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.55,
                ),
          ),
        ],
      ),
    );
  }

  Widget _buildActions(ColorScheme scheme, CouiThemeExtension ext, bool canDownload) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _CircleAction(
              label: _checking ? '检查中…' : '检查更新',
              icon: Icons.refresh_rounded,
              filled: true,
              enabled: !_checking && !_downloading,
              contourAlpha: ext.contourAlpha,
              onTap: () => _check(force: true),
            ),
            const SizedBox(width: 40),
            _CircleAction(
              label: _downloading
                  ? (_received > 0 ? '$_progress%' : '连接中')
                  : '下载更新',
              icon: Icons.download_rounded,
              filled: _downloading,
              enabled: canDownload,
              contourAlpha: ext.contourAlpha,
              onTap: () {
                final asset = _release?.bestApk;
                if (asset != null) _downloadAndInstall(asset);
              },
            ),
            const SizedBox(width: 40),
            _CircleAction(
              label: 'GitHub',
              icon: Icons.code_rounded,
              filled: false,
              enabled: true,
              contourAlpha: ext.contourAlpha,
              onTap: _openGitHub,
            ),
          ],
        ),
      ),
    );
  }
}

/// 干净的凝光玻璃卡片：明确内边距 + 浅色透白 / 深色半透，避免色偏发黄。
class _CleanCard extends StatelessWidget {
  const _CleanCard({
    required this.child,
    required this.padding,
    this.radius = 24,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final ext = CouiThemeExtension.of(context);
    final scheme = Theme.of(context).colorScheme;
    final bg = ext.isDark
        ? scheme.surfaceContainerLow.withValues(alpha: 0.80)
        : Colors.white.withValues(alpha: 0.82);
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: ext.blurSigma * 0.6, sigmaY: ext.blurSigma * 0.6),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
              color: Colors.white.withValues(alpha: ext.contourAlpha * 0.9),
              width: 1,
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({
    required this.current,
    required this.latest,
    required this.status,
    required this.contourAlpha,
  });

  final String current;
  final String? latest;
  final String status;
  final double contourAlpha;

  @override
  Widget build(BuildContext context) {
    return _CleanCard(
      radius: 24,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 2),
      child: Column(
        children: [
          _row(context, '当前版本', current),
          _divider(contourAlpha),
          if (latest != null) ...[
            _row(context, '最新版本', latest!),
            _divider(contourAlpha),
          ],
          _row(context, '状态', status),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodyMedium),
          Text(value, style: Theme.of(context).textTheme.bodyMedium),
        ],
      ),
    );
  }

  Widget _divider(double alpha) => Divider(
        height: 1,
        color: Colors.black.withValues(alpha: 0.06),
      );
}

class _CircleAction extends StatelessWidget {
  const _CircleAction({
    required this.label,
    required this.icon,
    required this.filled,
    required this.enabled,
    required this.contourAlpha,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool filled;
  final bool enabled;
  final double contourAlpha;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        CouiSpotlight(
          radius: 30,
          enabled: enabled,
          child: GestureDetector(
            onTap: enabled ? onTap : null,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: 60,
              height: 60,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: !enabled
                    ? scheme.surfaceContainerHighest.withValues(alpha: 0.55)
                    : filled
                        ? scheme.primary.withValues(alpha: 0.22)
                        : scheme.surfaceContainerLow.withValues(alpha: 0.75),
                border: Border.all(
                  color: enabled
                      ? Colors.white.withValues(alpha: contourAlpha + 0.15)
                      : Colors.transparent,
                  width: 1.2,
                ),
              ),
              child: Icon(
                icon,
                size: 25,
                color: enabled
                    ? (filled ? scheme.primary : scheme.onSurface)
                    : scheme.onSurfaceVariant.withValues(alpha: 0.45),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: enabled ? scheme.onSurface : scheme.onSurfaceVariant,
              ),
        ),
      ],
    );
  }
}

class _BannerGlowPainter extends CustomPainter {
  const _BannerGlowPainter({required this.alpha, required this.dark});

  final double alpha;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Path()
      ..moveTo(0, size.height * 0.18)
      ..quadraticBezierTo(size.width * 0.5, size.height * 0.56,
          size.width, size.height * 0.06)
      ..lineTo(size.width, 0)
      ..lineTo(0, 0)
      ..close();
    canvas.drawPath(
      p,
      Paint()
        ..shader = LinearGradient(
          colors: [
            Colors.white.withValues(alpha: alpha * (dark ? 0.25 : 0.40)),
            Colors.transparent,
          ],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      p,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = Colors.white.withValues(alpha: alpha * 0.55),
    );
  }

  @override
  bool shouldRepaint(covariant _BannerGlowPainter old) =>
      old.alpha != alpha || old.dark != dark;
}
