import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../core/utils/app_haptics.dart';
import '../widgets/player_tab_strip.dart';

/// COUI 凝光 · Apple Music 播放页精细化部件。
///
/// 由 [currentCouiGlowLevel] 控制档位：
/// - 中：进度胶囊、玻璃音质胶囊、底部 tab 全量重做
/// - 高：再加主色播放圆盘、背景 caustic 光晕 / 封面轮廓反光
/// - 极致：再加歌词高亮随主色

/// 主色提亮（mix white）。
Color couiLighten(Color c, double t) => Color.lerp(c, Colors.white, t) ?? c;

Color _shiftHue(Color c, double degrees) {
  final hsl = HSLColor.fromColor(c);
  return hsl.withHue((hsl.hue + degrees) % 360).toColor();
}

/// 玻璃胶囊外壳：背景模糊 + 顶部高光描边 + 底部内晕。
/// 用于顶栏尾部（音质 / 睡眠 / 一起听）整颗胶囊的替换外壳。
class CouiGlassCapsule extends StatelessWidget {
  const CouiGlassCapsule({
    super.key,
    required this.child,
    this.radius = 999,
    this.blurSigma = 16,
  });

  final Widget child;
  final double radius;
  final double blurSigma;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    // 投影必须画在 ClipRRect 外面：放进裁剪内的 boxShadow 会被圆角裁掉，
    // 等于没有阴影（原先的问题）。外层 DecoratedBox 只负责投影，内层照旧
    // 模糊 + 渐变描边，观感与 CouiPlayerTabStrip 的选中胶囊保持一致。
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: r,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: r,
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: r,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Colors.white.withValues(alpha: 0.22),
                  Colors.white.withValues(alpha: 0.08),
                  Colors.white.withValues(alpha: 0.12),
                ],
                stops: const [0.0, 0.55, 1.0],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.26),
                width: 0.8,
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 顶部暖色高光小圆点（音质胶囊左侧的主色光点）。
class CouiGlowDot extends StatelessWidget {
  const CouiGlowDot({super.key, required this.color, this.size = 5});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.9),
            blurRadius: 8,
            spreadRadius: 0.5,
          ),
        ],
      ),
    );
  }
}

/// 背景 caustic 光晕 + 封面外圈轮廓反光（只在「高 / 极致」档位叠加）。
/// 叠在 AM 播放页背景总层最上方，不拦截手势。
class CouiAmBackdropGlow extends StatelessWidget {
  const CouiAmBackdropGlow({super.key, required this.primary});

  final Color primary;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _CouiAmBackdropPainter(primary: primary),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class _CouiAmBackdropPainter extends CustomPainter {
  const _CouiAmBackdropPainter({required this.primary});

  final Color primary;

  void _blob(Canvas canvas, Size size, Offset center, double radius,
      List<Color> colors) {
    final shader = ui.Gradient.radial(center, radius, colors,
        const [0.0, 0.55, 1.0]);
    final paint = Paint()
      ..shader = shader
      ..blendMode = BlendMode.plus;
    canvas.drawRect(Offset.zero & size, paint);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final light = couiLighten(primary, 0.42);
    final hueB = _shiftHue(primary, 38);

    // 1. 封面后方的两层暖色 caustic 柔光
    _blob(canvas, size, Offset(w * 0.50, h * 0.30), w * 0.78, [
      primary.withValues(alpha: 0.26),
      primary.withValues(alpha: 0.07),
      primary.withValues(alpha: 0.0),
    ]);
    _blob(canvas, size, Offset(w * 0.14, h * 0.60), w * 0.62, [
      hueB.withValues(alpha: 0.12),
      hueB.withValues(alpha: 0.04),
      hueB.withValues(alpha: 0.0),
    ]);
    _blob(canvas, size, Offset(w * 0.88, h * 0.66), w * 0.62, [
      light.withValues(alpha: 0.10),
      light.withValues(alpha: 0.03),
      light.withValues(alpha: 0.0),
    ]);

    // 2. 封面外沿一圈 conic 轮廓反光（破开暗底，形成凝光边缘）
    final ringCenter = Offset(w * 0.5, h * 0.30);
    final ringR = w * 0.40;
    final sweep = SweepGradient(
      startAngle: 3.4,
      endAngle: 3.4 + math.pi * 2,
      colors: [
        light.withValues(alpha: 0.0),
        light.withValues(alpha: 0.42),
        primary.withValues(alpha: 0.06),
        hueB.withValues(alpha: 0.34),
        hueB.withValues(alpha: 0.04),
        light.withValues(alpha: 0.36),
        light.withValues(alpha: 0.0),
      ],
      stops: const [0.0, 0.18, 0.34, 0.56, 0.70, 0.88, 1.0],
    );
    final ringPaint = Paint()
      ..shader = sweep.createShader(
          Rect.fromCircle(center: ringCenter, radius: ringR))
      ..style = PaintingStyle.stroke
      ..strokeWidth = 12
      ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, 16)
      ..blendMode = BlendMode.plus;
    canvas.drawCircle(ringCenter, ringR, ringPaint);
  }

  @override
  bool shouldRepaint(covariant _CouiAmBackdropPainter old) =>
      old.primary != primary;
}

/// COUI 播放页底栏（重做版）：整条玻璃胶囊 + 选中段主色渐变 pill + 光斑。
///
/// 交互与上游 [PlayerTabStrip] 一致：同一 [TabController]、点按切换、长按动作、
/// 横向拖拽透传给宿主（宿主负责换算拖动位移）。视觉上把整条 tab 栏装进一颗
/// 悬浮玻璃胶囊，选中段带主色渐变胶囊底与下方径向光斑，图标 + 文字一起显示。
class CouiPlayerTabStrip extends StatelessWidget {
  const CouiPlayerTabStrip({
    super.key,
    required this.controller,
    required this.items,
    required this.primary,
    this.height = 56,
    this.iconSize = 20,
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnd,
    this.onSegmentWidth,
    this.instantDesktopTap = false,
  });

  final TabController controller;
  final List<PlayerTabItem> items;
  final Color primary;
  final double height;
  final double iconSize;
  final ValueChanged<DragStartDetails>? onDragStart;
  final ValueChanged<DragUpdateDetails>? onDragUpdate;
  final VoidCallback? onDragEnd;
  final ValueChanged<double>? onSegmentWidth;
  final bool instantDesktopTap;

  static const double _hPad = 6;
  static const double _bottomGlowRoom = 4;

  String _shortLabel(String? label) {
    switch (label) {
      case '播放列表':
        return '列表';
      case null:
        return '';
      default:
        return label;
    }
  }

  @override
  Widget build(BuildContext context) {
    final light = couiLighten(primary, 0.45);
    final deep = Color.lerp(primary, Colors.black, 0.16) ?? primary;
    return SizedBox(
      height: height + _bottomGlowRoom,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final trackW = constraints.maxWidth - _hPad * 2;
          final segmentW = trackW / items.length;
          onSegmentWidth?.call(segmentW);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: onDragStart,
            onHorizontalDragUpdate: onDragUpdate,
            onHorizontalDragEnd: onDragEnd == null ? null : (_) => onDragEnd!(),
            onHorizontalDragCancel: onDragEnd,
            child: Padding(
              padding: const EdgeInsets.only(bottom: _bottomGlowRoom),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(height / 2),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.45),
                      blurRadius: 22,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(height / 2),
                  child: BackdropFilter(
                    filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(height / 2),
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            Colors.white.withValues(alpha: 0.14),
                            Colors.white.withValues(alpha: 0.05),
                            Colors.white.withValues(alpha: 0.08),
                          ],
                        ),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.15),
                          width: 0.8,
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: _hPad),
                        child: AnimatedBuilder(
                          animation: controller.animation ??
                              const AlwaysStoppedAnimation<double>(0),
                          builder: (context, _) {
                            final anim = (controller.animation?.value ??
                                    controller.index.toDouble())
                                .clamp(0.0, items.length - 1.0);
                            return Stack(
                              children: [
                                // 选中段胶囊：主色渐变 + 轮廓高光 + 主色柔光
                                Positioned(
                                  left: anim * segmentW + 1,
                                  top: 5,
                                  width: segmentW - 2,
                                  height: height - 12,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(
                                          (height - 12) / 2),
                                      gradient: LinearGradient(
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                        colors: [
                                          light.withValues(alpha: 0.42),
                                          primary.withValues(alpha: 0.30),
                                          deep.withValues(alpha: 0.26),
                                        ],
                                      ),
                                      border: Border.all(
                                        color: light.withValues(alpha: 0.42),
                                        width: 0.8,
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: primary.withValues(alpha: 0.36),
                                          blurRadius: 16,
                                          spreadRadius: -2,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                Row(
                                  children: [
                                    for (int i = 0; i < items.length; i++)
                                      Expanded(child: _segment(i, anim)),
                                  ],
                                ),
                                // 选中段下方的径向光斑（融球柔光）
                                Positioned(
                                  left: anim * segmentW +
                                      segmentW / 2 -
                                      26,
                                  bottom: -8,
                                  width: 52,
                                  height: 14,
                                  child: IgnorePointer(
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        borderRadius:
                                            BorderRadius.circular(26),
                                        gradient: RadialGradient(
                                          colors: [
                                            primary.withValues(alpha: 0.85),
                                            primary.withValues(alpha: 0.28),
                                            primary.withValues(alpha: 0.0),
                                          ],
                                          stops: const [0.0, 0.55, 1.0],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _segment(int index, double anim) {
    final item = items[index];
    final t = (1 - (anim - index).abs()).clamp(0.0, 1.0);
    final active = controller.index == index;
    final light = couiLighten(primary, 0.55);
    final iconColor = Color.lerp(
      Colors.white.withValues(alpha: 0.60),
      Colors.white,
      t,
    )!;
    final labelColor = Color.lerp(
      Colors.white.withValues(alpha: 0.52),
      light,
      t,
    )!;
    return Semantics(
      button: true,
      selected: active,
      label: item.label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (controller.index != index) {
            AppHaptics.tick(HapticCategory.navigation);
            if (instantDesktopTap) {
              controller.index = index;
            } else {
              controller.animateTo(index);
            }
          }
        },
        onLongPress: item.onLongPress,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(item.icon, size: iconSize, color: iconColor),
              const SizedBox(height: 2),
              Text(
                _shortLabel(item.label),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  height: 1.1,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: labelColor,
                  letterSpacing: 0.2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
