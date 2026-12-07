# Standalone Material 3 UI 更新

## 范围

在 `codex/standalone-phone-sms` 独立工作树中，沿用原 `com.airsim.phonecontrol.standalone` 应用，没有创建新的远程客户端。此次只调整界面和本机列表搜索；通话、音频、配对、Relay、短信执行器与持久化策略不变。没有修改 develop 或发布工作树。

## 官方设计依据

- Google Android Skills：https://github.com/android/skills 。检查官方目录后，未发现名为 Android 16 Design 的手机视觉技能。
- 阅读官方 [edge-to-edge 技能](https://github.com/android/skills/blob/main/system/edge-to-edge/SKILL.md)。它要求 Jetpack Compose；当前工程是 Java Views，不套用其 Compose 实现、不宣称技能完整适用。安全区实现参考[官方 Views 文档](https://developer.android.com/develop/ui/views/layout/edge-to-edge)。
- [Material 3 / Expressive](https://developer.android.com/develop/ui/compose/designsystems/material3)：采用其色彩角色、字阶、形状与导航层级，通过现有原生 View 实现；未引入 Compose 或 Material 3 官方组件库。
- [动态配色](https://developer.android.com/design/ui/mobile/guides/styles/color)与[可访问性](https://developer.android.com/design/ui/mobile/guides/foundations/accessibility)。

## 视觉与交互

- Standalone 状态、设置、调试、电话和短信共用随系统切换的浅/深色角色；Android 12+ 采用系统动态色，旧系统使用固定绿系回退色。
- 底部导航使用 Material 图标、64×32dp 选中底色、标签与 selected 语义；移除原外层圆角框。图标来源和 Apache 2.0 许可见 docs/third-party。
- 电话页使用拨号盘/最近通话分段选择，独立 SIM 入口、64dp 最小拨号键、主拨打按钮和删除按钮。长按0输入+、长按删除清空保持。
- 短信页采用头像、号码、时间、两行摘要和未读信息；搜索仅过滤已读取的本机列表。写短信使用悬浮按钮，列表留出底部空间。
- 会话页统一返回按钮与头像标题、收件人输入、低强调 SIM 行、可避让键盘的编辑区。收发气泡使用不同色彩角色。
- 输入、按钮按至少48dp触控目标处理，字体使用sp，非固定高度文字可随字体设置增长；状态不只靠颜色表达。
- Insets 在单一层处理并消费，防止重复底部留白，处理系统栏、刘海与输入法。

## 验证

- Standalone 148 dev 构建与签名验证通过，以原包名、签名覆盖安装 Redmi，保留数据。
- LocalPhoneTests：21项通过。
- 对比 UI 修改前快照：MainActivity 的 placeSystemCall、chooseDefaultCallAccount，LocalSMSActivity 的 chooseSIM、send、refresh、recoverPending 方法保持一致。
- 真机 Redmi 9（SDK 31）检查浅/深色、状态页、拨号盘、短信页、新建短信、键盘避让与返回。拨打主按钮在默认字体屏幕中无需滚动即可触达。测试后恢复手机原来的浅色设置。
- 未拨打真实电话、未发送短信；Android 16 真机和完整 TalkBack/大字体回归仍未完成。
