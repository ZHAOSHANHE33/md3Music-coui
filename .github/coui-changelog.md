# MD3Music COUI 凝光 · v6.6.8-rc.1 预览版

> Android 16+（minSdk 36）· arm64-v8a · 固定签名，可直接覆盖安装 v6.6.7 / v6.6.6-rc.1。

## 同步上游 zzyoxml/md3Music（48 个提交）

本次同步并**真实合并上游提交历史**，GitHub 上的 95 commits behind 提示归零。合入的主要内容：

- 播放与音频：离线播放停滞检测与回退软解、车机投屏断连自动暂停与重连续播、添加到歌单后台同步失败定时重试、会话元数据代次修复等。
- 界面与动效：iOS 动效曲线与玻璃档门控、底栏滚动阈值收缩与玻璃水珠形变、MD3E 二轮优化（Vibrant 悬浮工具栏、爱心弹簧 pop、装饰形状）、发现页编辑态与卡片形变、首页左右侧边距 16dp、一级页左右滑动切页。
- 新图标：新增 Bars M 深/浅色桌面图标变体（默认未启用，咱们的鲸鱼娘蓝框图标仍为默认）。
- 新组件与测试：GlassSinkMorphLayer、M3eDecor、M3eFloatingToolbar、M3eHeartPop、AppTypography 等及其单元测试。

## 本分支保留的定制

- COUI 凝光第 4 套主题（凝光材质档位、底栏随封面点缀、平板底部胶囊与横竖屏布局、Apple Music 传输控件与三段式胶囊）。
- 鲸鱼娘女仆图标（application icon + 桌面默认 alias + 通知栏 / 锁屏统一，含纯白底与白底淡蓝圈两槽）。
- 自更新修复与固定签名、minSdk 36。

> 本版为 Pre-release，与正式版通道隔离；部分深度耦合的上游 UI 重构将在后续版本继续适配。
