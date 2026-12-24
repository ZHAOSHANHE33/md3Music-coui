package com.md3music.md3music

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import androidx.annotation.DrawableRes

/**
 * 桌面图标模式与通知栏小图标（单色剪影）的联动状态。
 *
 * Android 的 `NotificationCompat.Builder.setSmallIcon()` 只接受单色 drawable，
 * 状态栏通知、锁屏媒体播放卡片都使用它；而桌面图标由 activity-alias 切换，
 * 两者不会自动同步。这里把当前模式记在原生 SharedPreferences（Dart 侧另存
 * 自己的偏好，互不干扰），让媒体通知 / 普通通知在构建时按当前模式取剪影，
 * 并在切换瞬间广播通知媒体会话重建通知。
 *
 * 新增图标时同步在 [smallIconRes] 里补一条映射，key 与
 * `MainActivity.ICON_ALIASES` / `AppIconService.variants` 保持一致。
 */
object AppIconState {
    const val ACTION_APP_ICON_CHANGED = "com.md3music.md3music.APP_ICON_CHANGED"

    private const val PREF_NAME = "coui_app_icon_native"
    private const val KEY_MODE = "mode"

    @JvmStatic
    fun currentMode(context: Context): String {
        val saved = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
            .getString(KEY_MODE, null)
        if (!saved.isNullOrEmpty() && MainActivity.ICON_ALIASES.containsKey(saved)) return saved
        // 存量升级兜底：此前已在设置页选过新图标，但原生侧尚未记录模式；
        // 直接从当前启用的 launcher alias 反推，避免让用户再手动切一次。
        val pm = context.packageManager
        val prefix = MainActivity::class.java.name.substringBeforeLast('.')
        for ((mode, alias) in MainActivity.ICON_ALIASES) {
            // ComponentName 的 class 参数必须是全限定类名；只传 alias 会查到不存在的组件，
            // 导致所有 alias 都返回 DEFAULT，进而永远命中第一项 modern。
            val state = pm.getComponentEnabledSetting(ComponentName(prefix, "$prefix.$alias"))
            if (state == PackageManager.COMPONENT_ENABLED_STATE_ENABLED ||
                (mode == "modern" && state == PackageManager.COMPONENT_ENABLED_STATE_DEFAULT)
            ) {
                return mode
            }
        }
        return "modern"
    }

    @JvmStatic
    fun saveMode(context: Context, mode: String) {
        context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
            .edit().putString(KEY_MODE, mode).apply()
    }

    @JvmStatic
    @DrawableRes
    fun smallIconRes(context: Context): Int = when (currentMode(context)) {
        "legacy" -> R.drawable.ic_launcher_monochrome_classic
        "minimal_red_note" -> R.drawable.ic_launcher_minimal_red_note_monochrome
        "ink_note" -> R.drawable.ic_launcher_ink_note_monochrome
        "minimal_green_note" -> R.drawable.ic_launcher_minimal_green_note_monochrome
        "whale_maid" -> R.drawable.ic_launcher_whale_maid_monochrome
        else -> R.drawable.ic_launcher_monochrome
    }

    /**
     * 仅鲸鱼娘图标提供彩色大图标：ColorOS 的下拉通知栏与锁屏播放卡片在应用图标位置
     * 显示彩色图案（来自 application icon），而不是单色 smallIcon。媒体通知在没有
     * 专辑封面时把 largeIcon 设为所选彩色图标，覆盖系统默认猫娘图案；其他图标保持原样。
     */
    @JvmStatic
    fun largeIconBitmap(context: Context): android.graphics.Bitmap? {
        if (currentMode(context) != "whale_maid") return null
        return runCatching {
            android.graphics.BitmapFactory.decodeResource(
                context.resources, R.drawable.ic_notify_icon_whale_maid
            )
        }.getOrNull()
    }
}
