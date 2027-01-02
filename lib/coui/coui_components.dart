import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/utils/app_haptics.dart';
import '../modules/player/full_player_route.dart';
import '../providers/player_provider.dart';
import '../widgets/smart_artwork_image.dart';
import 'coui_effects.dart';
import 'coui_surface_glow.dart';
import 'coui_theme.dart';

/// COUI 凝光 P1 核心组件（4 个）：顶栏、底栏、播放页控制条、分组卡片。
///
/// 与上游组件解耦：全部为独立可替换组件，开启 COUI 风格时才使用；
/// 未接入的页面仍走上游默认样式，不影响功能与覆盖升级。

/// COUI 底部悬浮胶囊（导航栏 / 常驻迷你播放器）在宽屏下的可见最大宽度。
///
/// 手机竖屏可用宽（< 600dp）扣掉左右各 16dp 后本就小于该值，走原全宽不受影响；
/// 平板竖屏 / 横屏（宽 ≥ 600dp）时长胶囊会横跨整屏显得很怪，故两个胶囊统一
/// 限宽并居中。**两者必须共用这一个常量**，上下叠放时左右边缘才会严格对齐
/// （否则就是「底栏与播放条错位」）。宽屏下不再使用左侧 NavigationRail。
const double kCouiWideBarMaxWidth = 480.0;

/// 壳层对 COUI 底部胶囊**外边距**的临时接管（只给宽屏并排用）。
///
/// 竖屏叠放时 [CouiMiniPlayer] 自带 `16 / 0 / 16 / 8` 外边距（两侧留白 + 与
/// 导航胶囊之间的呼吸位）；但平板横屏并排时，两侧留白与两枚胶囊之间的间距由
/// 壳层统一按行几何给出，若胶囊再自带一份 16dp，就会出现「可见胶囊比槽位窄
/// 一圈、中间缝变宽、视觉左右不齐」。壳层在并排槽位外裹一层本标记，
/// [CouiMiniPlayer] 读到后改用标记里的外边距（`horizontal` / `bottom`）。
class CouiBarInset extends InheritedWidget {
  const CouiBarInset({
    super.key,
    required this.horizontal,
    required this.bottom,
    required super.child,
  });

  /// 左右外边距（dp）。
  final double horizontal;

  /// 底部外边距（dp）。
  final double bottom;

  static CouiBarInset? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CouiBarInset>();

  @override
  bool updateShouldNotify(CouiBarInset oldWidget) =>
      oldWidget.horizontal != horizontal || oldWidget.bottom != bottom;
}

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
                      _CouiTopBarChip(child: leading!)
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
                          child: _CouiTopBarChip(child: a),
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

/// 顶栏里的小胶囊外壳：顶栏本身已有一层全宽 BackdropFilter，里面的按钮再套
/// `CouiGlassContainer` 只是多一层嵌套模糊（不可见、却每帧多一次离屏渲染）。
/// 这里只保留与原玻璃外壳一致的填充混色 + 白光描边。
class _CouiTopBarChip extends StatelessWidget {
  const _CouiTopBarChip({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ext = CouiThemeExtension.of(context);
    final scheme = Theme.of(context).colorScheme;
    final mix = scheme.primary.withValues(alpha: ext.materialMixAlpha);
    final blend = scheme.secondary.withValues(alpha: ext.materialBlendAlpha);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Color.alphaBlend(blend, mix),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: Colors.white.withValues(alpha: ext.contourAlpha),
          width: 1,
        ),
      ),
      child: Padding(padding: const EdgeInsets.all(10), child: child),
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
  /// 胶囊本体（限宽后的内部 SizedBox）：拖拽定位必须相对它量，不能相对
  /// 外层全宽 / 居中留白后的框，否则宽屏限宽后 itemWidth 与 x 的基准不同。
  final GlobalKey _barKey = GlobalKey();
  int? _dragPreview;

  int get _activeIndex => _dragPreview ?? widget.selectedIndex;

  void _onDragAt(Offset globalPosition, double itemWidth) {
    if (itemWidth <= 0 || widget.destinations.isEmpty) return;
    // 以胶囊左缘为基准推算手指所在标签
    final box = _barKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final x = box.globalToLocal(globalPosition).dx;
    final idx = (x / itemWidth).floor().clamp(0, widget.destinations.length - 1);
    if (idx != _dragPreview) {
      setState(() => _dragPreview = idx);
      AppHaptics.tick(HapticCategory.navigation);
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

    // 底栏点缀色：开启「底栏随封面点缀」且有可用封面色时，外光晕 / 选中胶囊 /
    // 选中图标随封面变色（玻璃本体不动）；否则回落主题色。颜色切换用 420ms
    // 补间，切歌时不会「啪」地跳色。
    return ValueListenableBuilder<Color?>(
      valueListenable: kCouiCoverSeed,
      builder: (context, coverSeed, _) {
        final Color accentTarget =
            couiCoverAccentFrom(coverSeed, isDark: ext.isDark) ??
                scheme.primary;
        return TweenAnimationBuilder<Color?>(
          tween: ColorTween(end: accentTarget),
          duration: const Duration(milliseconds: 420),
          curve: Curves.easeOutCubic,
          builder: (context, animated, _) {
            final Color accent = animated ?? accentTarget;
            return Padding(
      padding: widget.margin,
      // 宽屏限宽居中：平板上不拉成横跨整屏的一条；与 CouiMiniPlayer 共用
      // kCouiWideBarMaxWidth，上下排列时左右边缘严格对齐。
      // heightFactor: 1.0 —— Center 在有限高度约束（Scaffold 底栏槽位）下否则
      // 会撑满可用高度，把底栏槽位变成整屏高；这里只横向居中、高度贴内容。
      child: Center(
        heightFactor: 1.0,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: kCouiWideBarMaxWidth),
          child: CouiGlassContainer(
            radius: 30,
            elevated: true,
            glowTint: accent,
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final itemWidth = constraints.maxWidth / count;
                final active = _activeIndex.clamp(0, count - 1);
                return GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragStart: (d) =>
                      _onDragAt(d.globalPosition, itemWidth),
                  onHorizontalDragUpdate: (d) =>
                      _onDragAt(d.globalPosition, itemWidth),
                  onHorizontalDragEnd: (_) {
                    final idx = _dragPreview;
                    setState(() => _dragPreview = null);
                    if (idx != null && idx != widget.selectedIndex) {
                      widget.onDestinationSelected(idx);
                    }
                  },
                  onHorizontalDragCancel: () =>
                      setState(() => _dragPreview = null),
                  child: SizedBox(
                    key: _barKey,
                    height: 60,
                    child: Stack(
                      children: [
                        // P2 近似融球：选中胶囊身后跟一颗柔光滴，随选中项滑动
                        AnimatedPositioned(
                          duration: const Duration(milliseconds: 300),
                          curve: Curves.easeOutBack,
                          left: active * itemWidth + itemWidth / 2 - 28,
                          top: 4,
                          width: 56,
                          height: 44,
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: RadialGradient(
                                  colors: [
                                    accent.withValues(alpha: 0.34),
                                    accent.withValues(alpha: 0.0),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        AnimatedPositioned(
                          duration: const Duration(milliseconds: 320),
                          curve: Curves.easeOutBack,
                          left: active * itemWidth + 3,
                          top: 6,
                          width: itemWidth - 6,
                          height: 48,
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(24),
                              color: accent.withValues(alpha: 0.20),
                              border: Border.all(
                                color: Colors.white.withValues(
                                  alpha: ext.contourAlpha,
                                ),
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
                                  accent: accent,
                                  selected: i == active,
                                  onTap: () =>
                                      widget.onDestinationSelected(i),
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
        ),
      ),
    );
          },
        );
      },
    );
  }
}

class _CouiNavItem extends StatefulWidget {
  const _CouiNavItem({
    required this.destination,
    required this.selected,
    required this.onTap,
    required this.accent,
  });

  final NavigationDestination destination;
  final bool selected;
  final VoidCallback onTap;

  /// 选中态强调色（封面点缀开启时为封面净化色，否则为主题色）。
  final Color accent;

  @override
  State<_CouiNavItem> createState() => _CouiNavItemState();
}

class _CouiNavItemState extends State<_CouiNavItem> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = widget.selected ? widget.accent : scheme.onSurfaceVariant;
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
          elevated: true,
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


/// 5. 迷你播放器（COUI 版）：仿上游液态玻璃的悬浮胶囊形态 ——
/// 64dp 高玻璃药丸、圆形封面、歌名/歌手、播放暂停 + 下一首、底部细进度线，
/// 点击展开完整播放页。挂在底栏槽位里（迷你胶囊在上、导航胶囊在下）。
class CouiMiniPlayer extends StatelessWidget {
  const CouiMiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    final ext = CouiThemeExtension.of(context);
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final player = context.watch<PlayerProvider>();
    final song = player.currentSong;
    if (song == null || !ext.enabled) return const SizedBox.shrink();

    final titleStyle = textTheme.bodyMedium?.copyWith(
      color: scheme.onSurface,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.1,
    );
    final subtitleStyle = textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final contour = (ext.contourAlpha + 0.08).clamp(0.0, 1.0).toDouble();
    // 宽屏并排时壳层接管外边距（见 [CouiBarInset]）；竖屏叠放用自带值。
    final CouiBarInset? inset = CouiBarInset.maybeOf(context);

    // 迷你播放器的封面点缀色（见 CouiNavigationBar 同名逻辑）：只染外光晕 +
    // 底部进度线，玻璃体、文字、封面保持原样。
    return ValueListenableBuilder<Color?>(
      valueListenable: kCouiCoverSeed,
      builder: (context, coverSeed, _) {
        final Color accentTarget =
            couiCoverAccentFrom(coverSeed, isDark: ext.isDark) ??
                scheme.primary;
        return TweenAnimationBuilder<Color?>(
          tween: ColorTween(end: accentTarget),
          duration: const Duration(milliseconds: 420),
          curve: Curves.easeOutCubic,
          builder: (context, animated, _) {
            final Color accent = animated ?? accentTarget;
            return Padding(
      padding: inset == null
          ? const EdgeInsets.fromLTRB(16, 0, 16, 8)
          : EdgeInsets.fromLTRB(inset.horizontal, 0, inset.horizontal, inset.bottom),
      // 宽屏限宽居中：与 CouiNavigationBar 共用 kCouiWideBarMaxWidth，平板上下
      // 叠放时两者等宽同中心，不会出现「底栏与播放条错位」。
      child: Center(
        heightFactor: 1.0,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: kCouiWideBarMaxWidth),
          child: CouiGlassContainer(
            radius: 32,
        elevated: true,
        glowTint: accent,
        blurSigma: ext.blurSigma + 6,
        contourAlpha: contour,
        padding: EdgeInsets.zero,
        child: SizedBox(
          height: 64,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(32),
              onTap: () => openFullPlayer(context),
              child: Stack(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(24),
                          child: SizedBox(
                            width: 48,
                            height: 48,
                            child: SmartArtworkImage(
                              artworkUri: song.artworkUri,
                              fallbackFilePath: song.localPath,
                              songId: song.id,
                              size: 48,
                              borderRadius: 24,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                song.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: titleStyle,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                song.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: subtitleStyle,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 4),
                        _CouiMiniIconButton(
                          icon: player.isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          iconSize: 30,
                          onTap: () {
                            if (player.isPlaying) {
                              player.pause();
                            } else {
                              player.resume();
                            }
                          },
                        ),
                        _CouiMiniIconButton(
                          icon: Icons.skip_next_rounded,
                          iconSize: 26,
                          onTap: () => player.next(),
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    left: 22,
                    right: 22,
                    bottom: 6,
                    height: 2.5,
                    child: ValueListenableBuilder<Duration>(
                      valueListenable: player.positionNotifier,
                      builder: (context, position, _) {
                        final duration = player.duration ?? Duration.zero;
                        final double progress = duration.inMilliseconds > 0
                            ? (position.inMilliseconds / duration.inMilliseconds)
                                .clamp(0.0, 1.0)
                                .toDouble()
                            : 0.0;
                        return ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LayoutBuilder(
                            builder: (context, constraints) => Stack(
                              children: [
                                Container(
                                  color: scheme.onSurface.withValues(alpha: 0.12),
                                ),
                                Container(
                                  width: constraints.maxWidth * progress,
                                  color: accent,
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
        ),
      ),
    );
          },
        );
      },
    );
  }
}


/// 5. 播放页传输胶囊（Apple Music 风格）：上一曲 / 播放暂停 / 下一曲 合成一枚
/// 主色着色的三连圆角胶囊，段与段之间留细缝；每段自带按压回弹、顶部玻璃高光、
/// 同色柔光投影；中央播放键用缩放淡入在 play/pause 间切换。
/// 左右两端（播放模式 / 收藏）保持上游裸图标，不套玻璃底。
class CouiAmTransportBar extends StatelessWidget {
  const CouiAmTransportBar({
    super.key,
    required this.isPlaying,
    this.onPrevious,
    this.onPlayPause,
    this.onNext,
    this.isExpanded = false,
  });

  final bool isPlaying;
  final VoidCallback? onPrevious;
  final VoidCallback? onPlayPause;
  final VoidCallback? onNext;

  /// 紧凑档（小屏 / 横屏常驻）：胶囊略矮略窄。
  final bool isExpanded;

  @override
  Widget build(BuildContext context) {
    final ext = CouiThemeExtension.of(context);
    final scheme = Theme.of(context).colorScheme;
    if (!ext.enabled) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            onPressed: onPrevious,
            icon: const Icon(Icons.skip_previous_rounded),
          ),
          IconButton(
            onPressed: onPlayPause,
            icon: Icon(isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded),
          ),
          IconButton(
            onPressed: onNext,
            icon: const Icon(Icons.skip_next_rounded),
          ),
        ],
      );
    }

    final double h = isExpanded ? 56 : 64;
    final double sideW = isExpanded ? 74 : 88;
    final double playW = isExpanded ? 82 : 96;
    const double gap = 3;
    final double radius = h * 0.44;
    final Color accent = scheme.primary;
    final Color iconColor = scheme.onPrimary;
    final double skipIcon = isExpanded ? 26 : 30;
    final double playIcon = isExpanded ? 32 : 38;

    return RepaintBoundary(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _CouiTransportSegment(
            width: sideW,
            height: h,
            radius: radius,
            color: accent,
            onTap: onPrevious,
            semanticLabel: '上一首',
            child: Icon(Icons.skip_previous_rounded, size: skipIcon, color: iconColor),
          ),
          const SizedBox(width: gap),
          _CouiTransportSegment(
            width: playW,
            height: h,
            radius: radius,
            color: accent,
            onTap: onPlayPause,
            semanticLabel: isPlaying ? '暂停' : '播放',
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 190),
              switchInCurve: Curves.easeOut,
              switchOutCurve: Curves.easeIn,
              transitionBuilder: (child, animation) => ScaleTransition(
                scale: animation,
                child: FadeTransition(opacity: animation, child: child),
              ),
              child: Icon(
                isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                key: ValueKey<bool>(isPlaying),
                size: playIcon,
                color: iconColor,
              ),
            ),
          ),
          const SizedBox(width: gap),
          _CouiTransportSegment(
            width: sideW,
            height: h,
            radius: radius,
            color: accent,
            onTap: onNext,
            semanticLabel: '下一首',
            child: Icon(Icons.skip_next_rounded, size: skipIcon, color: iconColor),
          ),
        ],
      ),
    );
  }
}

class _CouiTransportSegment extends StatefulWidget {
  const _CouiTransportSegment({
    required this.width,
    required this.height,
    required this.radius,
    required this.color,
    required this.onTap,
    required this.semanticLabel,
    required this.child,
  });

  final double width;
  final double height;
  final double radius;
  final Color color;
  final VoidCallback? onTap;
  final String semanticLabel;
  final Widget child;

  @override
  State<_CouiTransportSegment> createState() => _CouiTransportSegmentState();
}

class _CouiTransportSegmentState extends State<_CouiTransportSegment> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final Color c = widget.color;
    final BorderRadius radius = BorderRadius.circular(widget.radius);
    final Color top = Color.lerp(c, Colors.white, 0.14)!;
    final Color bottom = Color.lerp(c, Colors.black, 0.10)!;
    return AnimatedScale(
      scale: _pressed ? 0.93 : 1.0,
      duration: const Duration(milliseconds: 110),
      curve: Curves.easeOut,
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            boxShadow: [
              // 同色柔光 + 轻贴地影，模拟凝光材质的透光边。
              BoxShadow(
                color: c.withValues(alpha: 0.30),
                blurRadius: widget.height * 0.28,
                offset: Offset(0, widget.height * 0.09),
              ),
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.12),
                blurRadius: 3,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: radius,
            child: Stack(
              fit: StackFit.expand,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [top, c, bottom],
                      stops: const [0.0, 0.55, 1.0],
                    ),
                  ),
                ),
                // 顶部玻璃高光
                Positioned(
                  left: 6,
                  right: 6,
                  top: 1.5,
                  height: widget.height * 0.42,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.vertical(
                          top: Radius.circular(widget.radius),
                        ),
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.white.withValues(alpha: 0.22),
                            Colors.white.withValues(alpha: 0.0),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Material(
                  color: Colors.transparent,
                  child: Semantics(
                    button: true,
                    label: widget.semanticLabel,
                    child: InkWell(
                      onTap: widget.onTap == null
                          ? null
                          : () {
                              _setPressed(false);
                              widget.onTap!();
                            },
                      onHighlightChanged: _setPressed,
                      splashFactory: NoSplash.splashFactory,
                      highlightColor: Colors.white.withValues(alpha: 0.10),
                      hoverColor: Colors.white.withValues(alpha: 0.06),
                      child: Center(child: widget.child),
                    ),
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

class _CouiMiniIconButton extends StatelessWidget {
  const _CouiMiniIconButton({
    required this.icon,
    required this.onTap,
    this.iconSize = 26,
  });

  final IconData icon;
  final VoidCallback onTap;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: 40,
        height: 40,
        child: Icon(icon, size: iconSize, color: scheme.onSurface),
      ),
    );
  }
}
