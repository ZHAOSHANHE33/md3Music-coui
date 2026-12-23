import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'coui_theme.dart';

/// COUI 凝光 P0 效果层：均匀模糊 + 两层材质混色 + 白光轮廓 + 跟手光。
///
/// 只依赖 Flutter 公开 API，Android / Windows 行为一致；
/// 不采样当前节点（调用方需把 [child] 放在独立背景层之上）。
class CouiGlassContainer extends StatelessWidget {
  const CouiGlassContainer({
    super.key,
    required this.child,
    this.blurSigma,
    this.radius,
    this.contourAlpha,
    this.spotlightEnabled,
    this.materialMix,
    this.materialBlend,
    this.padding,
    this.margin,
    this.onTap,
  });

  final Widget child;
  final double? blurSigma;
  final double? radius;
  final double? contourAlpha;
  final bool? spotlightEnabled;
  final Color? materialMix;
  final Color? materialBlend;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ext = CouiThemeExtension.of(context);
    if (!ext.enabled) {
      return Container(margin: margin, padding: padding, child: child);
    }
    final scheme = Theme.of(context).colorScheme;
    final sigma = blurSigma ?? ext.blurSigma;
    final r = radius ?? ext.cornerRadius;
    final contour = contourAlpha ?? ext.contourAlpha;
    final mix = materialMix ?? scheme.primary.withValues(alpha: ext.materialMixAlpha);
    final blend = materialBlend ?? scheme.secondary.withValues(alpha: ext.materialBlendAlpha);

    Widget content = ClipRRect(
      borderRadius: BorderRadius.circular(r),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Color.alphaBlend(blend, mix),
            borderRadius: BorderRadius.circular(r),
          ),
          child: child,
        ),
      ),
    );

    content = CustomPaint(
      painter: _CouiContourPainter(radius: r, alpha: contour),
      child: content,
    );

    if ((spotlightEnabled ?? ext.spotlightEnabled) && onTap != null) {
      content = CouiSpotlight(
        radius: r,
        enabled: true,
        child: content,
      );
    }

    if (padding != null) content = Padding(padding: padding!, child: content);
    if (margin != null) content = Padding(padding: margin!, child: content);
    if (onTap != null) {
      content = InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(r),
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.white.withValues(alpha: 0.08),
        hoverColor: Colors.white.withValues(alpha: 0.05),
        child: content,
      );
    }
    return content;
  }
}

class _CouiContourPainter extends CustomPainter {
  const _CouiContourPainter({required this.radius, required this.alpha});

  final double radius;
  final double alpha;

  @override
  void paint(Canvas canvas, Size size) {
    if (alpha <= 0) return;
    final rect = Offset.zero & size;
    final r = radius.clamp(0.0, size.shortestSide / 2);
    final path = Path()..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(r)));
    canvas.save();
    canvas.clipPath(path);
    // 白光轮廓内晕：上沿亮、下沿微亮，近似 COUI CouiContour
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..color = Colors.white.withValues(alpha: alpha),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: [
            Colors.white.withValues(alpha: alpha * 0.22),
            Colors.transparent,
            Colors.transparent,
            Colors.white.withValues(alpha: alpha * 0.10),
          ],
          stops: const [0.0, 0.3, 0.75, 1.0],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ).createShader(rect),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _CouiContourPainter oldDelegate) =>
      oldDelegate.radius != radius || oldDelegate.alpha != alpha;
}

/// 跟手光（近似 COUI rememberCouiSpotlight）：触点处柔光，抬手后衰减。
class CouiSpotlight extends StatefulWidget {
  const CouiSpotlight({
    super.key,
    required this.child,
    this.enabled = true,
    this.radius = 20,
    this.intensity = 0.16,
  });

  final Widget child;
  final bool enabled;
  final double radius;
  final double intensity;

  @override
  State<CouiSpotlight> createState() => _CouiSpotlightState();
}

class _CouiSpotlightState extends State<CouiSpotlight>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  Offset? _local;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _update(Offset? pos) {
    if (!widget.enabled) return;
    setState(() => _local = pos);
    if (pos != null) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return Listener(
      onPointerDown: (e) => _update(e.localPosition),
      onPointerMove: (e) => _update(e.localPosition),
      onPointerUp: (_) => _update(null),
      onPointerCancel: (_) => _update(null),
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final pos = _local;
          final alpha = widget.intensity * _controller.value;
          return CustomPaint(
            foregroundPainter: (pos == null || alpha <= 0.001)
                ? null
                : _CouiSpotlightPainter(
                    center: pos,
                    radius: widget.radius,
                    alpha: alpha,
                  ),
            child: child,
          );
        },
        child: widget.child,
      ),
    );
  }
}

class _CouiSpotlightPainter extends CustomPainter {
  const _CouiSpotlightPainter({
    required this.center,
    required this.radius,
    required this.alpha,
  });

  final Offset center;
  final double radius;
  final double alpha;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final r = radius.clamp(0.0, size.shortestSide / 2);
    final path = Path()..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(r)));
    canvas.save();
    canvas.clipPath(path);
    final spotRadius = (size.shortestSide * 0.55).clamp(60.0, 220.0);
    canvas.drawCircle(
      center,
      spotRadius,
      Paint()
        ..blendMode = BlendMode.softLight
        ..shader = RadialGradient(
          colors: [
            Colors.white.withValues(alpha: alpha),
            Colors.white.withValues(alpha: alpha * 0.35),
            Colors.transparent,
          ],
        ).createShader(Rect.fromCircle(center: center, radius: spotRadius)),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _CouiSpotlightPainter oldDelegate) =>
      oldDelegate.center != center ||
      oldDelegate.alpha != alpha ||
      oldDelegate.radius != radius;
}

/// 全局凝光氛围层：顶部/底部轮廓反光 + 跟手柔光。
/// 直接叠在 MaterialApp 之上，IgnorePointer 不消费任何手势；
/// 关闭 COUI 主题时原样返回 child，零副作用。
class CouiAmbientOverlay extends StatefulWidget {
  const CouiAmbientOverlay({super.key, required this.child});

  final Widget child;

  @override
  State<CouiAmbientOverlay> createState() => _CouiAmbientOverlayState();
}

class _CouiAmbientOverlayState extends State<CouiAmbientOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  Offset? _globalPos;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 320),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _update(Offset? pos) {
    setState(() => _globalPos = pos);
    if (pos != null) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ext = CouiThemeExtension.of(context);
    if (!ext.enabled) return widget.child;
    return Listener(
      onPointerDown: (e) => _update(e.position),
      onPointerMove: (e) => _update(e.position),
      onPointerUp: (_) => _update(null),
      onPointerCancel: (_) => _update(null),
      child: Stack(
        children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _controller,
                builder: (context, _) => CustomPaint(
                  painter: _CouiAmbientPainter(
                    spotlight: _globalPos,
                    intensity: 0.10 * _controller.value,
                    contourAlpha: ext.contourAlpha,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CouiAmbientPainter extends CustomPainter {
  const _CouiAmbientPainter({
    required this.spotlight,
    required this.intensity,
    required this.contourAlpha,
  });

  final Offset? spotlight;
  final double intensity;
  final double contourAlpha;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    // 顶部凝光轮廓反光（极淡，不遮挡内容）
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, 42),
      Paint()
        ..shader = LinearGradient(
          colors: [
            Colors.white.withValues(alpha: contourAlpha * 0.28),
            Colors.transparent,
          ],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ).createShader(Rect.fromLTWH(0, 0, size.width, 42)),
    );
    // 底部轮廓反光
    canvas.drawRect(
      Rect.fromLTWH(0, size.height - 28, size.width, 28),
      Paint()
        ..shader = LinearGradient(
          colors: [
            Colors.transparent,
            Colors.white.withValues(alpha: contourAlpha * 0.16),
          ],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ).createShader(Rect.fromLTWH(0, size.height - 28, size.width, 28)),
    );
    final pos = spotlight;
    if (pos == null || intensity <= 0.001) return;
    final local = Offset(pos.dx - rect.left, pos.dy - rect.top);
    const r = 190.0;
    canvas.drawCircle(
      local,
      r,
      Paint()
        ..blendMode = BlendMode.softLight
        ..shader = RadialGradient(
          colors: [
            Colors.white.withValues(alpha: intensity),
            Colors.transparent,
          ],
        ).createShader(Rect.fromCircle(center: local, radius: r)),
    );
  }

  @override
  bool shouldRepaint(covariant _CouiAmbientPainter old) =>
      old.spotlight != spotlight ||
      old.intensity != intensity ||
      old.contourAlpha != contourAlpha;
}
