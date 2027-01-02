import 'dart:ui' as ui;
import 'dart:ui' show PathOperation;

import 'package:material_ui/material_ui.dart';

import 'coui_surface_glow.dart';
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
    this.elevated = false,
    this.glowTint,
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

  /// P2：Mesh 投影（三层柔和阴影）+ caustic 外光晕（玻璃边缘外溢的微光）。
  final bool elevated;

  /// 外光晕（caustic）的着色；缺省用 `scheme.primary`。底栏 / 迷你播放器在
  /// 「底栏随封面点缀」开启时传封面净化色 —— **只染外光晕，不动玻璃体**。
  final Color? glowTint;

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

    if (elevated) {
      // 投影 / 光晕强度跟随「凝光材质档位」实时变化（见 coui_surface_glow.dart）。
      content = ValueListenableBuilder<CouiSurfaceGlowLevel>(
        valueListenable: kCouiSurfaceGlow,
        builder: (context, level, child) => CustomPaint(
          painter: _CouiElevationPainter(
            radius: r,
            isDark: ext.isDark,
            tint: glowTint ?? scheme.primary,
            level: level,
          ),
          child: child,
        ),
        child: content,
      );
    }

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
  // 跟手位置用 ValueNotifier 推给 AnimatedBuilder 局部重绘：原先每次
  // onPointerMove 都 setState，会在滑动时反复重建整块子树。
  final ValueNotifier<Offset?> _local = ValueNotifier<Offset?>(null);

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
    _local.dispose();
    super.dispose();
  }

  void _update(Offset? pos) {
    if (!widget.enabled) return;
    _local.value = pos;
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
        animation: Listenable.merge(<Listenable>[_controller, _local]),
        builder: (context, child) {
          final pos = _local.value;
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
  // 指针位置走 ValueNotifier：全屏氛围层只重绘自己的 CustomPaint，
  // 不再每帧 setState 重建挂在 MaterialApp 顶上的整棵树。
  final ValueNotifier<Offset?> _globalPos = ValueNotifier<Offset?>(null);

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
    _globalPos.dispose();
    super.dispose();
  }

  void _update(Offset? pos) {
    _globalPos.value = pos;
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
              child: RepaintBoundary(
                child: AnimatedBuilder(
                  animation: Listenable.merge(<Listenable>[_controller, _globalPos]),
                  builder: (context, _) => CustomPaint(
                    painter: _CouiAmbientPainter(
                      spotlight: _globalPos.value,
                      intensity: 0.10 * _controller.value,
                      contourAlpha: ext.contourAlpha,
                    ),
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

/// P2 近似：Mesh 投影 + caustic 外光晕，按 [CouiSurfaceGlowLevel] 分档。
///
/// - Mesh 投影：按档位叠 1~3 层不同 blur 的柔和阴影（代替 COUI 原生多主体 mesh）；
/// - caustic 外光晕：玻璃边缘外溢的一圈主题色微光，随壁纸/封面色变化；
/// - **只画在胶囊外侧**：玻璃体是半透明的，投影若画在体下会整片透成发灰的
///   脏影（旧版底栏 / 迷你播放器「阴影很重、整颗发灰」的根因）。这里用
///   「外框 − 胶囊」的差集裁剪，阴影与光晕只在轮廓之外可见。
class _CouiElevationPainter extends CustomPainter {
  const _CouiElevationPainter({
    required this.radius,
    required this.isDark,
    required this.tint,
    required this.level,
  });

  final double radius;
  final bool isDark;
  final Color tint;
  final CouiSurfaceGlowLevel level;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final r = radius.clamp(0.0, size.shortestSide / 2);
    final rr = RRect.fromRectAndRadius(rect, Radius.circular(r));
    final pill = Path()..addRRect(rr);
    // 投影最远也就溢出 ~70dp（极致档 blur 18 + 下移 8），外框取 72dp 足够。
    final outer = Path()..addRect(rect.inflate(72));
    final outside = Path.combine(PathOperation.difference, outer, pill);

    final spec = CouiElevationSpec.of(level);
    const black = Color(0xFF000000);

    canvas.save();
    canvas.clipPath(outside);
    for (final CouiShadowLayer layer in spec.shadows) {
      final double alpha = isDark ? layer.darkAlpha : layer.lightAlpha;
      if (alpha <= 0) continue;
      canvas.drawRRect(
        rr.shift(layer.offset),
        Paint()
          ..color = black.withValues(alpha: alpha)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, layer.blur),
      );
    }
    // caustic 外光晕：边缘外溢的一圈柔光（内半圈被外侧裁剪吃掉，只留光晕）。
    final double caustic = isDark
        ? spec.causticDarkAlpha
        : spec.causticLightAlpha;
    if (caustic > 0) {
      canvas.drawRRect(
        rr.inflate(spec.causticStroke * 0.38),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = spec.causticStroke
          ..color = tint.withValues(alpha: caustic)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, spec.causticBlur),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _CouiElevationPainter old) =>
      old.radius != radius ||
      old.isDark != isDark ||
      old.tint != tint ||
      old.level != level;
}
