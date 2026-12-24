import 'dart:ui' show Color, Offset;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart' show HSLColor;

/// COUI 凝光「材质档位」：控制底栏胶囊 / 悬浮播放器胶囊（以及其它
/// `CouiGlassContainer(elevated: true)` 凝光玻璃）的**投影深度与轮廓光晕**。
///
/// 为什么单独做成档位：底栏与迷你播放器的投影画在**半透明玻璃体外侧**，
/// 投得深一点是立体感、多一点就变成两团发灰的脏影。不同用户/不同壁纸下
/// 合适的量差别很大，因此和「播放页凝光档位」一样给四档，默认 [medium]
/// （轻投影 + 淡光晕），旧版的「三层深投影」保留在 [ultra]。
enum CouiSurfaceGlowLevel { low, medium, high, ultra }

/// 档位中文名（设置页文案用）。
const List<String> kCouiSurfaceGlowNames = ['低', '中', '高', '极致'];

/// 档位一句话说明。
const List<String> kCouiSurfaceGlowHints = [
  '轻盈：几乎无投影，只留一圈轮廓光',
  '柔和：一层浅投影 + 淡光晕（默认）',
  '立体：两层投影 + 明显光晕',
  '厚重：三层深投影 + 强光晕（旧版观感）',
];

/// 当前底栏 / 胶囊材质档位（由 ThemeProvider 写入并持久化）。
final ValueNotifier<CouiSurfaceGlowLevel> kCouiSurfaceGlow =
    ValueNotifier<CouiSurfaceGlowLevel>(CouiSurfaceGlowLevel.medium);

/// 当前用于 COUI 底栏 / 迷你播放器**点缀**的封面主色（null = 跟随主题色）。
///
/// 仅在「底栏随封面点缀（实验）」开启时由 ThemeProvider 写入当前歌曲封面
/// 主色；玻璃本体始终用主题色渲染，只有外光晕 / 选中胶囊 / 进度条读它。
final ValueNotifier<Color?> kCouiCoverSeed = ValueNotifier<Color?>(null);

/// 把封面主色「净化」成只做点缀的强调色；不可用时返回 null（回落主题色）。
///
/// - **保留色相**，饱和度钳到 `0.34~0.68`：白/灰封面也能有一点气色，但不会
///   出现荧光色；灰到几乎无彩度的封面（saturation < 0.12，色相无意义，容易
///   变成莫名其妙的红/绿）直接丢弃，回落主题色；
/// - **亮度按主题钳制**：浅色主题 `0.38~0.50`（选中态图标/进度条落在浅玻璃
///   上仍可读、不刺眼），深色主题 `0.60~0.76`（够亮但不荧光）。
Color? couiCoverAccentFrom(Color? seed, {required bool isDark}) {
  if (seed == null) return null;
  final hsl = HSLColor.fromColor(seed);
  if (hsl.saturation < 0.12) return null;
  final s = hsl.saturation.clamp(0.34, 0.68).toDouble();
  final l = isDark
      ? hsl.lightness.clamp(0.60, 0.76).toDouble()
      : hsl.lightness.clamp(0.38, 0.50).toDouble();
  return hsl.withSaturation(s).withLightness(l).toColor();
}

/// 下标 → 档位（越界回落默认 [CouiSurfaceGlowLevel.medium]）。
CouiSurfaceGlowLevel couiSurfaceGlowFromIndex(int i) =>
    (i >= 0 && i < CouiSurfaceGlowLevel.values.length)
        ? CouiSurfaceGlowLevel.values[i]
        : CouiSurfaceGlowLevel.medium;

/// 投影的一层：向下偏移 [offset]、标准差 [blur] 的黑色柔影；
/// 浅色主题用 [lightAlpha]、深色主题用 [darkAlpha]。
class CouiShadowLayer {
  const CouiShadowLayer({
    required this.offset,
    required this.lightAlpha,
    required this.darkAlpha,
    required this.blur,
  });

  final Offset offset;
  final double lightAlpha;
  final double darkAlpha;
  final double blur;
}

/// 一档材质对应的完整投影 / 光晕参数。
class CouiElevationSpec {
  const CouiElevationSpec({
    required this.shadows,
    required this.causticLightAlpha,
    required this.causticDarkAlpha,
    required this.causticBlur,
    required this.causticStroke,
  });

  final List<CouiShadowLayer> shadows;

  /// 边缘外溢的主题色光晕（caustic）在浅 / 深色主题下的透明度。
  final double causticLightAlpha;
  final double causticDarkAlpha;

  /// 光晕模糊与描边宽度（dp）。
  final double causticBlur;
  final double causticStroke;

  static const CouiElevationSpec _low = CouiElevationSpec(
    shadows: [
      CouiShadowLayer(
        offset: Offset(0, 1),
        lightAlpha: 0.03,
        darkAlpha: 0.08,
        blur: 2.5,
      ),
    ],
    causticLightAlpha: 0.04,
    causticDarkAlpha: 0.07,
    causticBlur: 2.0,
    causticStroke: 1.2,
  );

  static const CouiElevationSpec _medium = CouiElevationSpec(
    shadows: [
      CouiShadowLayer(
        offset: Offset(0, 3),
        lightAlpha: 0.06,
        darkAlpha: 0.14,
        blur: 5.0,
      ),
      CouiShadowLayer(
        offset: Offset(0, 1),
        lightAlpha: 0.03,
        darkAlpha: 0.07,
        blur: 1.5,
      ),
    ],
    causticLightAlpha: 0.07,
    causticDarkAlpha: 0.10,
    causticBlur: 3.0,
    causticStroke: 1.8,
  );

  static const CouiElevationSpec _high = CouiElevationSpec(
    shadows: [
      CouiShadowLayer(
        offset: Offset(0, 5),
        lightAlpha: 0.10,
        darkAlpha: 0.22,
        blur: 10.0,
      ),
      CouiShadowLayer(
        offset: Offset(0, 2),
        lightAlpha: 0.06,
        darkAlpha: 0.12,
        blur: 4.0,
      ),
      CouiShadowLayer(
        offset: Offset(0, 0.5),
        lightAlpha: 0.03,
        darkAlpha: 0.07,
        blur: 1.2,
      ),
    ],
    causticLightAlpha: 0.11,
    causticDarkAlpha: 0.15,
    causticBlur: 4.5,
    causticStroke: 2.4,
  );

  /// v6.6.4 之前的旧参数（三层深影 + 强光晕）。
  static const CouiElevationSpec _ultra = CouiElevationSpec(
    shadows: [
      CouiShadowLayer(
        offset: Offset(0, 8),
        lightAlpha: 0.16,
        darkAlpha: 0.36,
        blur: 18.0,
      ),
      CouiShadowLayer(
        offset: Offset(0, 3),
        lightAlpha: 0.10,
        darkAlpha: 0.24,
        blur: 7.0,
      ),
      CouiShadowLayer(
        offset: Offset(0, 1),
        lightAlpha: 0.06,
        darkAlpha: 0.16,
        blur: 2.5,
      ),
    ],
    causticLightAlpha: 0.16,
    causticDarkAlpha: 0.22,
    causticBlur: 6.0,
    causticStroke: 3.2,
  );

  static CouiElevationSpec of(CouiSurfaceGlowLevel level) => switch (level) {
    CouiSurfaceGlowLevel.low => _low,
    CouiSurfaceGlowLevel.medium => _medium,
    CouiSurfaceGlowLevel.high => _high,
    CouiSurfaceGlowLevel.ultra => _ultra,
  };
}
