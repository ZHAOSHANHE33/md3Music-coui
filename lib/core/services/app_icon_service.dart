import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 一个可选的桌面图标变体。
@immutable
class AppIconVariant {
  const AppIconVariant({
    required this.mode,
    required this.label,
    required this.shortLabel,
    required this.previewAsset,
    required this.source,
  });

  /// 稳定键：同时是 SharedPreferences 存值、原生 `app_icon` 通道入参、
  /// Android 侧 `MainActivity.ICON_ALIASES` 的键。改名会让老用户的选择
  /// 回退到默认图标，不要动。
  final String mode;

  /// 完整名称（设置行副标题、切换成功 toast 用）。
  final String label;

  /// 短名（用于空间受限的预览或辅助展示）。
  final String shortLabel;

  /// 预览图：assets/images/app_icon*.webp，512×512 圆角方块。
  final String previewAsset;

  /// 图标素材来源的 GitHub 用户名；列表统一展示为 `GitHub@用户名`。
  final String source;
}

/// Android 桌面图标切换（activity-alias 方案）。
///
/// 桌面图标由系统按 `<activity-alias>` 解析，运行时可变的只有「启用哪个
/// alias」，所以可选项是**编译期**的固定集合：[variants] 必须与
/// AndroidManifest.xml 的 alias 列表、`MainActivity.ICON_ALIASES` 一一对应，
/// 任一处新增图标都要三处同步。
class AppIconService {
  AppIconService._();

  static final AppIconService instance = AppIconService._();

  static const MethodChannel _channel = MethodChannel(
    'com.md3music.md3music/app_icon',
  );

  /// 默认图标模式（清单里唯一 `android:enabled="true"` 的 alias）。
  /// v6.6.1 起为鲸鱼娘（与 application icon 统一）；v6.6.3 起该槽位图标内容换成
  /// 「白底淡蓝圈」版并作为默认（与 minimal_green_note 槽位互换外观，mode 名不变）。
  static const String defaultMode = 'whale_maid';

  /// 全部可选图标，顺序即设置页列表的顺序。
  static const List<AppIconVariant> variants = <AppIconVariant>[
    AppIconVariant(
      mode: 'modern',
      label: '渐变音符图标（原默认）',
      shortLabel: '音符',
      previewAsset: 'assets/images/app_icon.webp',
      source: 'zzyoxml',
    ),
    AppIconVariant(
      mode: 'legacy',
      label: '旧版图标（紫底音符）',
      shortLabel: '旧版',
      previewAsset: 'assets/images/app_icon_legacy.webp',
      source: 'zzyoxml',
    ),
    AppIconVariant(
      mode: 'minimal_red_note',
      label: '红底音符图标',
      shortLabel: '红底',
      previewAsset: 'assets/images/app_icon_minimal_red_note.webp',
      source: 'zzzhhe999',
    ),
    AppIconVariant(
      mode: 'ink_note',
      label: '深色图标（墨底音符）',
      shortLabel: '深色',
      previewAsset: 'assets/images/app_icon_ink_note.webp',
      source: 'liu66uil',
    ),
    // COUI 凝光（本 fork 自制）：沿用 minimal_green_note 槽位做鲸鱼娘「纯白底」款
    // （v6.6.3 与 whale_maid 槽位互换外观，蓝框成为默认）。
    // 保留原 mode 字符串，避免存量用户已保存的选择失效。
    AppIconVariant(
      mode: 'minimal_green_note',
      label: '鲸鱼娘图标（纯白底）',
      shortLabel: '纯白底',
      previewAsset: 'assets/images/app_icon_minimal_green_note.webp',
      source: 'COUI 凝光',
    ),
    // COUI 凝光（本 fork 自制）：大肥鱼 / 鲸鱼娘女仆，v6.6.3 起为「白底淡蓝圈」
    // 并保持默认图标（application icon 与默认桌面 alias 均指向本槽位）。
    AppIconVariant(
      mode: 'whale_maid',
      label: '鲸鱼娘图标（白底淡蓝圈 · 默认）',
      shortLabel: '白底蓝圈',
      previewAsset: 'assets/images/app_icon_whale_maid.webp',
      source: 'COUI 凝光',
    ),
    AppIconVariant(
      mode: 'bars_m_dark',
      label: '竖条 M 图标（深色）',
      shortLabel: 'M 深色',
      previewAsset: 'assets/images/app_icon_bars_m_dark.png',
      source: 'vzaoui',
    ),
    AppIconVariant(
      mode: 'bars_m_light',
      label: '竖条 M 图标（浅色）',
      shortLabel: 'M 浅色',
      previewAsset: 'assets/images/app_icon_bars_m_light.png',
      source: 'vzaoui',
    ),
  ];

  /// 按模式查变体；未收录返回 null（不抛异常，调用方按降级处理）。
  static AppIconVariant? variantOf(String mode) {
    for (final variant in variants) {
      if (variant.mode == mode) return variant;
    }
    return null;
  }

  /// 模式是否被本版本支持（存值校验用，避免把未知字符串写进偏好）。
  static bool isKnownMode(String mode) => variantOf(mode) != null;

  /// 模式对应的展示名；未知模式原样返回，便于在出问题时看出实际存值。
  static String labelOf(String mode) => variantOf(mode)?.label ?? mode;

  /// 切换桌面图标。
  ///
  /// 返回 false 表示当前平台不支持（非 Android，正常只有 Windows 桌面端
  /// 会走到）。原生侧失败会抛 [PlatformException]，未注册通道时抛
  /// [MissingPluginException]，由调用方提示。
  Future<bool> apply(String mode) async {
    if (!Platform.isAndroid) return false;
    if (!isKnownMode(mode)) {
      throw ArgumentError.value(mode, 'mode', '不是已收录的桌面图标模式');
    }
    await _channel.invokeMethod<void>('setIcon', mode);
    return true;
  }
}
