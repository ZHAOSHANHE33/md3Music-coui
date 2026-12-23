import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'coui_effects.dart';
import 'coui_theme.dart';

/// COUI 凝光 P1 核心组件（4 个）：顶栏、底栏、播放页控制条、分组卡片。
///
/// 与上游组件解耦：全部为独立可替换组件，开启 COUI 风格时才使用；
/// 未接入的页面仍走上游默认样式，不影响功能与覆盖升级。

/// 1. 顶栏：渐进模糊 + 凝光轮廓 + 超椭圆操作按钮
class CouiTopBar extends StatelessWidget {
  const CouiTopBar({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.actions = const [],
    this.height = 64,
    this.scrollProgress = 0,
  });

  final Widget title;
  final Widget? subtitle;
  final Widget? leading;
  final List<Widget> actions;
  final double height;
  final double scrollProgress;

  @override
  Widget build(BuildContext context) {
    final ext = CouiThemeExtension.of(context);
    if (!ext.enabled) {
      return SizedBox(height: height, child: Row(children: [leading ?? const SizedBox(), Expanded(child: title), ...actions]));
    }
    final progress = scrollProgress.clamp(0.0, 1.0);
    final sigma = ext.blurSigma * (0.5 + 0.5 * progress);
    return SizedBox(
      height: height,
      child: ClipRect(
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.16 + 0.66 * progress),
              border: Border(
                bottom: BorderSide(
                  color: Colors.white.withValues(alpha: ext.contourAlpha * progress),
                  width: 0.6,
                ),
              ),
            ),
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    if (leading != null)
                      CouiGlassContainer(
                        radius: 22,
                        padding: const EdgeInsets.all(10),
                        child: leading!,
                      )
                    else
                      const SizedBox(width: 44),
                    const SizedBox(width: 6),
                    Expanded(
                      child: DefaultTextStyle.merge(
                        style: Theme.of(context).textTheme.titleLarge ?? const TextStyle(fontSize: 20),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            title,
                            if (subtitle != null) DefaultTextStyle(
                              style: Theme.of(context).textTheme.bodySmall ?? const TextStyle(fontSize: 12),
                              child: subtitle!,
                            ),
                          ],
                        ),
                      ),
                    ),
                    ...actions.map((a) => Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: CouiGlassContainer(
                            radius: 22,
                            padding: const EdgeInsets.all(10),
                            child: a,
                          ),
                        )),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 2. 底栏：对齐 COUI-Kit 原生 NavigationBar（GhReleaseBoost 同款）
/// 悬浮玻璃胶囊 + 滑动选中胶囊 + 拖动预选触感 + 白光轮廓 + 跟手光。
class CouiNavigationBar extends StatefulWidget {
  const CouiNavigationBar({
    super.key,
    required this.selectedIndex,
    required this.destinations,
    required this.onDestinationSelected,
    this.margin = const EdgeInsets.fromLTRB(16, 0, 16, 12),
  });

  final int selectedIndex;
  final List<NavigationDestination> destinations;
  final ValueChanged<int> onDestinationSelected;
  final EdgeInsetsGeometry margin;

  @override
  State<CouiNavigationBar> createState() => _CouiNavigationBarState();
}

class _CouiNavigationBarState extends State<CouiNavigationBar> {
  int? _dragPreview;

  int get _activeIndex => _dragPreview ?? widget.selectedIndex;

  void _onDragAt(Offset globalPosition, double itemWidth) {
    if (itemWidth <= 0 || widget.destinations.isEmpty) return;
    // 以胶囊左缘为基准推算手指所在标签
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    final x = box.globalToLocal(globalPosition).dx;
    final idx = (x / itemWidth).floor().clamp(0, widget.destinations.length - 1);
    if (idx != _dragPreview) {
      setState(() => _dragPreview = idx);
      HapticFeedback.selectionClick();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ext = CouiThemeExtension.of(context);
    if (!ext.enabled) {
      return NavigationBar(
        selectedIndex: widget.selectedIndex,
        destinations: widget.destinations,
        onDestinationSelected: widget.onDestinationSelected,
      );
    }
    final scheme = Theme.of(context).colorScheme;
    final count = widget.destinations.length;
    if (count == 0) return const SizedBox.shrink();

    return Padding(
      padding: widget.margin,
      child: CouiGlassContainer(
        radius: 30,
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final itemWidth = constraints.maxWidth / count;
            final active = _activeIndex.clamp(0, count - 1);
            return GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragStart: (d) => _onDragAt(d.globalPosition, itemWidth),
              onHorizontalDragUpdate: (d) => _onDragAt(d.globalPosition, itemWidth),
              onHorizontalDragEnd: (_) {
                final idx = _dragPreview;
                setState(() => _dragPreview = null);
                if (idx != null && idx != widget.selectedIndex) {
                  widget.onDestinationSelected(idx);
                }
              },
              onHorizontalDragCancel: () => setState(() => _dragPreview = null),
              child: SizedBox(
                height: 60,
                child: Stack(
                  children: [
                    AnimatedPositioned(
                      duration: const Duration(milliseconds: 260),
                      curve: Curves.easeOutCubic,
                      left: active * itemWidth + 3,
                      top: 6,
                      width: itemWidth - 6,
                      height: 48,
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(24),
                          color: scheme.primary.withValues(alpha: 0.20),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: ext.contourAlpha),
                            width: 1.2,
                          ),
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        for (var i = 0; i < count; i++)
                          Expanded(
                            child: _CouiNavItem(
                              destination: widget.destinations[i],
                              selected: i == active,
                              onTap: () => widget.onDestinationSelected(i),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _CouiNavItem extends StatefulWidget {
  const _CouiNavItem({
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final NavigationDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_CouiNavItem> createState() => _CouiNavItemState();
}

class _CouiNavItemState extends State<_CouiNavItem> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = widget.selected ? scheme.primary : scheme.onSurfaceVariant;
    return CouiSpotlight(
      radius: 24,
      enabled: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: Center(
          child: AnimatedScale(
            scale: _pressed ? 0.92 : 1.0,
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOutBack,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                DefaultTextStyle.merge(
                  style: TextStyle(color: color),
                  child: widget.selected && widget.destination.selectedIcon != null
                      ? widget.destination.selectedIcon!
                      : widget.destination.icon,
                ),
                const SizedBox(height: 2),
                Text(
                  widget.destination.label,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: color,
                        fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w400,
                      ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 3. 播放页控制条：锥光进度条 + 凝光播放按钮 + 玻璃操作槽
class CouiPlayerControls extends StatelessWidget {
  const CouiPlayerControls({
    super.key,
    required this.progress,
    required this.isPlaying,
    required this.onPlayPause,
    required this.onPrevious,
    required this.onNext,
    this.onSeek,
  });

  final double progress;
  final bool isPlaying;
  final VoidCallback onPlayPause;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final ValueChanged<double>? onSeek;

  @override
  Widget build(BuildContext context) {
    final ext = CouiThemeExtension.of(context);
    final scheme = Theme.of(context).colorScheme;
    if (!ext.enabled) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(onPressed: onPrevious, icon: const Icon(Icons.skip_previous)),
          IconButton(onPressed: onPlayPause, icon: Icon(isPlaying ? Icons.pause : Icons.play_arrow)),
          IconButton(onPressed: onNext, icon: const Icon(Icons.skip_next)),
        ],
      );
    }
    final p = progress.clamp(0.0, 1.0);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            activeTrackColor: scheme.primary,
            inactiveTrackColor: Colors.white.withValues(alpha: 0.18),
          ),
          child: Slider(
            value: p,
            onChanged: onSeek,
          ),
        ),
        const SizedBox(height: 8),
        CouiGlassContainer(
          radius: 34,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(onPressed: onPrevious, icon: const Icon(Icons.skip_previous_rounded)),
              const SizedBox(width: 12),
              CouiSpotlight(
                radius: 32,
                enabled: true,
                child: GestureDetector(
                  onTap: onPlayPause,
                  child: Container(
                    width: 58,
                    height: 58,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: scheme.primary.withValues(alpha: 0.25),
                      border: Border.all(color: Colors.white.withValues(alpha: ext.contourAlpha)),
                    ),
                    child: Icon(
                      isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      size: 30,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              IconButton(onPressed: onNext, icon: const Icon(Icons.skip_next_rounded)),
            ],
          ),
        ),
      ],
    );
  }
}

/// 4. 分组卡片：超椭圆玻璃容器 + 组标题 + 分隔线
class CouiGroupCard extends StatelessWidget {
  const CouiGroupCard({
    super.key,
    this.title,
    this.trailing,
    required this.children,
    this.padding = const EdgeInsets.all(8),
  });

  final Widget? title;
  final Widget? trailing;
  final List<Widget> children;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final ext = CouiThemeExtension.of(context);
    if (!ext.enabled) {
      return Card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null || trailing != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Row(children: [if (title != null) Expanded(child: title!), if (trailing != null) trailing!]),
              ),
            ...children,
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: CouiGlassContainer(
        radius: ext.cornerRadius,
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null || trailing != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                child: Row(
                  children: [
                    if (title != null)
                      Expanded(
                        child: DefaultTextStyle(
                          style: Theme.of(context).textTheme.titleSmall ?? const TextStyle(fontSize: 14),
                          child: title!,
                        ),
                      ),
                    if (trailing != null) trailing!,
                  ],
                ),
              ),
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0)
                Divider(
                  height: 1,
                  indent: 14,
                  endIndent: 14,
                  color: Colors.white.withValues(alpha: ext.contourAlpha * 0.35),
                ),
              children[i],
            ],
          ],
        ),
      ),
    );
  }
}

/// COUI 凝光顶栏背景层：挂到 AppBar.flexibleSpace，与顶栏一同浮在内容之上。
/// 遵循 TopBarFrostLayer 的约束：SizedBox.expand 撑满 + 不可用 Opacity 包 BackdropFilter。
class CouiTopBarFrostLayer extends StatelessWidget {
  const CouiTopBarFrostLayer({super.key});

  @override
  Widget build(BuildContext context) {
    final ext = CouiThemeExtension.of(context);
    final scheme = Theme.of(context).colorScheme;
    final tint = ext.isDark
        ? scheme.surface.withValues(alpha: 0.74)
        : Colors.white.withValues(alpha: 0.76);
    return SizedBox.expand(
      child: IgnorePointer(
        child: ClipRect(
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(
              sigmaX: ext.blurSigma * 0.7,
              sigmaY: ext.blurSigma * 0.7,
            ),
            child: RepaintBoundary(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: tint,
                  border: Border(
                    bottom: BorderSide(
                      color: Colors.white.withValues(alpha: ext.contourAlpha + 0.20),
                      width: 1.2,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
