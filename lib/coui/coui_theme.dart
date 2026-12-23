import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// COUI 凝光视效风格层（P0）。
///
/// 以独立 ThemeExtension 的形式挂到上游 ThemeData 上，
/// 不改上游任何原有样式实现；关闭开关时 [couiApply] 原样返回。
class CouiThemeExtension extends ThemeExtension<CouiThemeExtension> {
  const CouiThemeExtension({
    required this.enabled,
    required this.isDark,
    required this.cornerRadius,
    required this.cornerWeight,
    required this.blurSigma,
    required this.contourAlpha,
    required this.spotlightEnabled,
    required this.materialMixAlpha,
    required this.materialBlendAlpha,
    required this.motionDuration,
  });

  final bool enabled;
  final bool isDark;
  final double cornerRadius;
  final double cornerWeight;
  final double blurSigma;
  final double contourAlpha;
  final bool spotlightEnabled;
  final double materialMixAlpha;
  final double materialBlendAlpha;
  final Duration motionDuration;

  static CouiThemeExtension of(BuildContext context) =>
      Theme.of(context).extension<CouiThemeExtension>() ?? disabled;

  static const CouiThemeExtension disabled = CouiThemeExtension(
    enabled: false,
    isDark: false,
    cornerRadius: 20,
    cornerWeight: 2.2,
    blurSigma: 18,
    contourAlpha: 0,
    spotlightEnabled: false,
    materialMixAlpha: 0,
    materialBlendAlpha: 0,
    motionDuration: Duration(milliseconds: 220),
  );

  factory CouiThemeExtension.fromColorScheme(
    ColorScheme scheme, {
    required bool enabled,
    required bool isDark,
  }) {
    return CouiThemeExtension(
      enabled: enabled,
      isDark: isDark,
      cornerRadius: 20,
      cornerWeight: 2.2,
      blurSigma: isDark ? 22 : 18,
      contourAlpha: isDark ? 0.26 : 0.42,
      spotlightEnabled: true,
      materialMixAlpha: isDark ? 0.14 : 0.07,
      materialBlendAlpha: isDark ? 0.05 : 0.03,
      motionDuration: const Duration(milliseconds: 240),
    );
  }

  @override
  CouiThemeExtension copyWith({
    bool? enabled,
    bool? isDark,
    double? cornerRadius,
    double? cornerWeight,
    double? blurSigma,
    double? contourAlpha,
    bool? spotlightEnabled,
    double? materialMixAlpha,
    double? materialBlendAlpha,
    Duration? motionDuration,
  }) {
    return CouiThemeExtension(
      enabled: enabled ?? this.enabled,
      isDark: isDark ?? this.isDark,
      cornerRadius: cornerRadius ?? this.cornerRadius,
      cornerWeight: cornerWeight ?? this.cornerWeight,
      blurSigma: blurSigma ?? this.blurSigma,
      contourAlpha: contourAlpha ?? this.contourAlpha,
      spotlightEnabled: spotlightEnabled ?? this.spotlightEnabled,
      materialMixAlpha: materialMixAlpha ?? this.materialMixAlpha,
      materialBlendAlpha: materialBlendAlpha ?? this.materialBlendAlpha,
      motionDuration: motionDuration ?? this.motionDuration,
    );
  }

  @override
  CouiThemeExtension lerp(CouiThemeExtension? other, double t) {
    if (other == null) return this;
    return CouiThemeExtension(
      enabled: t < 0.5 ? enabled : other.enabled,
      isDark: t < 0.5 ? isDark : other.isDark,
      cornerRadius: ui.lerpDouble(cornerRadius, other.cornerRadius, t) ?? cornerRadius,
      cornerWeight: ui.lerpDouble(cornerWeight, other.cornerWeight, t) ?? cornerWeight,
      blurSigma: ui.lerpDouble(blurSigma, other.blurSigma, t) ?? blurSigma,
      contourAlpha: ui.lerpDouble(contourAlpha, other.contourAlpha, t) ?? contourAlpha,
      spotlightEnabled: t < 0.5 ? spotlightEnabled : other.spotlightEnabled,
      materialMixAlpha: ui.lerpDouble(materialMixAlpha, other.materialMixAlpha, t) ?? materialMixAlpha,
      materialBlendAlpha: ui.lerpDouble(materialBlendAlpha, other.materialBlendAlpha, t) ?? materialBlendAlpha,
      motionDuration: t < 0.5 ? motionDuration : other.motionDuration,
    );
  }

  /// 两层材质混色（近似 COUI luminosity(mix) + Overlay(blend)）。
  Color materialColor(ColorScheme scheme) {
    final mix = Color.alphaBlend(
      scheme.primary.withValues(alpha: materialMixAlpha),
      scheme.surface,
    );
    return Color.alphaBlend(
      scheme.secondary.withValues(alpha: materialBlendAlpha),
      mix,
    );
  }
}

/// 超椭圆（squircle）圆角矩形，近似 COUI CouiShape 的 cornerWeight >= 2。
class CouiSquircleBorder extends ShapeBorder {
  const CouiSquircleBorder({
    this.radius = 20,
    this.weight = 2.2,
    this.side = BorderSide.none,
    this.contourAlpha = 0.28,
    this.contourEnabled = true,
  });

  final double radius;
  final double weight;
  final BorderSide side;
  final double contourAlpha;
  final bool contourEnabled;

  double get _k => (0.5523 + (weight - 1.0).clamp(0.0, 1.5) * 0.09).clamp(0.52, 0.68);

  Path _path(Rect rect) {
    final r = radius.clamp(0.0, rect.shortestSide / 2);
    final k = r * _k;
    final p = Path()
      ..moveTo(rect.left + r, rect.top)
      ..lineTo(rect.right - r, rect.top)
      ..cubicTo(rect.right - r + k, rect.top, rect.right, rect.top + r - k, rect.right, rect.top + r)
      ..lineTo(rect.right, rect.bottom - r)
      ..cubicTo(rect.right, rect.bottom - r + k, rect.right - r + k, rect.bottom, rect.right - r, rect.bottom)
      ..lineTo(rect.left + r, rect.bottom)
      ..cubicTo(rect.left + r - k, rect.bottom, rect.left, rect.bottom - r + k, rect.left, rect.bottom - r)
      ..lineTo(rect.left, rect.top + r)
      ..cubicTo(rect.left, rect.top + r - k, rect.left + r - k, rect.top, rect.left + r, rect.top)
      ..close();
    return p;
  }

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => _path(rect);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      _path(rect.deflate(side.width));

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    final path = _path(rect);
    if (contourEnabled && contourAlpha > 0) {
      // 凝光白光轮廓 + 内晕（近似 CouiContour）
      canvas.save();
      canvas.clipPath(path);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6
          ..color = Colors.white.withValues(alpha: contourAlpha),
      );
      canvas.drawRect(
        rect,
        Paint()
          ..shader = LinearGradient(
            colors: [
              Colors.white.withValues(alpha: contourAlpha * 0.35),
              Colors.transparent,
              Colors.transparent,
              Colors.white.withValues(alpha: contourAlpha * 0.18),
            ],
            stops: const [0.0, 0.35, 0.7, 1.0],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ).createShader(rect),
      );
      canvas.restore();
    }
    if (side.style != BorderStyle.none) {
      canvas.drawPath(path, side.toPaint());
    }
  }

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.all(side.width);

  @override
  ShapeBorder scale(double t) => CouiSquircleBorder(
        radius: radius * t,
        weight: weight,
        side: side.scale(t),
        contourAlpha: contourAlpha,
        contourEnabled: contourEnabled,
      );
}

/// 把 COUI 凝光主题挂到上游 ThemeData 上；关闭时原样返回，零侵入。
ThemeData couiApply(ThemeData base, {required bool enabled, required bool isDark}) {
  if (!enabled) return base;
  final ext = CouiThemeExtension.fromColorScheme(
    base.colorScheme,
    enabled: true,
    isDark: isDark,
  );
  final shape = CouiSquircleBorder(
    radius: ext.cornerRadius,
    weight: ext.cornerWeight,
    contourAlpha: ext.contourAlpha,
  );
  final pilaster = CouiSquircleBorder(
    radius: 28,
    weight: 2.4,
    contourAlpha: ext.contourAlpha,
  );
  final surface = ext.materialColor(base.colorScheme);

  return base.copyWith(
    // 保留上游已有扩展（不要用 [ext] 单元素覆盖掉它们），仅替换同名旧项。
    extensions: <ThemeExtension<dynamic>>[
      ...base.extensions.values.where((e) => e is! CouiThemeExtension),
      ext,
    ],
    cardTheme: (base.cardTheme ?? const CardThemeData()).copyWith(
      color: surface.withValues(alpha: isDark ? 0.72 : 0.78),
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: shape,
    ),
    dialogTheme: (base.dialogTheme ?? const DialogThemeData()).copyWith(
      backgroundColor: surface.withValues(alpha: 0.92),
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: pilaster,
    ),
    bottomSheetTheme: (base.bottomSheetTheme ?? const BottomSheetThemeData()).copyWith(
      backgroundColor: surface.withValues(alpha: 0.90),
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: pilaster,
    ),
    navigationBarTheme: (base.navigationBarTheme ?? const NavigationBarThemeData()).copyWith(
      backgroundColor: surface.withValues(alpha: isDark ? 0.76 : 0.82),
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      indicatorShape: const StadiumBorder(),
    ),
    snackBarTheme: (base.snackBarTheme ?? const SnackBarThemeData()).copyWith(
      backgroundColor: surface.withValues(alpha: 0.94),
      shape: shape,
      elevation: 0,
      behavior: SnackBarBehavior.floating,
    ),
    dividerTheme: (base.dividerTheme ?? const DividerThemeData()).copyWith(
      color: Colors.white.withValues(alpha: isDark ? 0.08 : 0.14),
    ),
  );
}
