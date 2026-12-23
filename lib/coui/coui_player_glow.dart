import 'package:flutter/foundation.dart';

/// COUI 凝光「播放页精细化」档位。
///
/// 上游 Apple Music 风格播放页是本 fork 的底子，这里按档位逐级叠加细节：
/// - [low]    —— 低：现在（rc.4 原样 AM 播放页，不加任何东西）
/// - [medium] —— 中：B + D + E（进度条主色胶囊 / 音质 pill 玻璃化 / 底部 tab 全量重做）
/// - [high]   —— 高：A–E（再加主控制行主色圆盘、caustic 背景光晕与封面轮廓反光）
/// - [ultra]  —— 极致：A–F（再把逐字歌词高亮与选中色改成主色）
enum CouiPlayerGlowLevel { low, medium, high, ultra }

/// 档位中文名（设置页文案用）。
const List<String> kCouiPlayerGlowNames = ['低', '中', '高', '极致'];

/// 档位一句话说明。
const List<String> kCouiPlayerGlowHints = [
  '现在：原样 Apple Music 播放页',
  'B + D + E：主色进度胶囊、玻璃音质胶囊、重做底部 tab',
  'A–E：再加主色播放圆盘、背景 caustic 光晕与封面轮廓反光',
  'A–F：高 + 歌词高亮随主色（极致）',
];

/// 当前是否启用 COUI 凝光主题（由 ThemeProvider 写入）。
final ValueNotifier<bool> kCouiStyleOn = ValueNotifier<bool>(true);

/// 当前播放页凝光档位（由 ThemeProvider 写入并持久化）。
final ValueNotifier<CouiPlayerGlowLevel> kCouiPlayerGlow =
    ValueNotifier<CouiPlayerGlowLevel>(CouiPlayerGlowLevel.high);

CouiPlayerGlowLevel couiGlowFromIndex(int i) =>
    (i >= 0 && i < CouiPlayerGlowLevel.values.length)
        ? CouiPlayerGlowLevel.values[i]
        : CouiPlayerGlowLevel.high;

/// 当前生效档位：未开 COUI 时一律按 [CouiPlayerGlowLevel.low] 处理。
CouiPlayerGlowLevel currentCouiGlowLevel() =>
    kCouiStyleOn.value ? kCouiPlayerGlow.value : CouiPlayerGlowLevel.low;

/// 当前档位是否达到 [level]（COUI 关闭时永远 false）。
bool couiGlowAtLeast(CouiPlayerGlowLevel level) =>
    currentCouiGlowLevel().index >= level.index;
