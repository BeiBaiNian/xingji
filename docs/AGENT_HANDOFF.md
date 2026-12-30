---
date: "2026-11-18"
updated: "2026-12-30"
---

# 星记开发交接

Windows 和 Android 共用 Flutter 业务层。编辑先写入本机 SQLite，启用同步后才向 PostgreSQL 发送业务密文。本文记录源码入口、影响数据兼容的规则和版本验收结果。安装与操作见[使用说明](USER_GUIDE.md)，复现测试和打包见[构建说明](BUILD.md)。

## 源码入口

| 修改什么 | 从哪里看 |
| --- | --- |
| 启动、设备资料目录、后台同步 | [正式入口](../lib/main.dart)、[设备服务](../lib/platform/device_services.dart)、[后台同步](../lib/platform/background_sync.dart)。Android 后台任务使用 `backgroundSync` VM 入口。 |
| 事项、时间与清单 | [数据模型](../lib/core/models.dart)、[控制器](../lib/core/app_controller.dart)、[今天清单](../lib/core/today_agenda.dart)、[按日期查看](../lib/core/dated_memos.dart)。 |
| 编辑、图片与平台布局 | [共用编辑器](../lib/ui/memo_editor.dart)、[图片组件](../lib/ui/memo_images.dart)、[桌面工作区](../lib/ui/workspace.dart)、[移动工作区](../lib/ui/mobile_workspace.dart)。 |
| 存储、密钥与同步 | [SQLite 与事务](../lib/core/local_store.dart)、[密钥包装与认证加密](../lib/core/vault_crypto.dart)、[同步引擎](../lib/core/sync_engine.dart)、[数据库结构与部署](../database/README.md)。 |
| 系统提醒与剪贴板 | [双端提醒排程](../lib/platform/desktop_service.dart)、[Windows 原生桥接](../windows/runner/desktop_bridge.cpp)、[Android 原生实现](../android/app/src/main/kotlin/app/xingji/memo/)。 |
| 构建、打包与路径解析 | [Windows 发布脚本](../tool/build.ps1)、[Android 发布脚本](../tool/build_android.ps1)、[路径解析](../tool/paths.ps1)、[发布流程](RELEASING.md)。 |

## 编辑、归档与历史

- 首页只列设备本地“今天”的未完成事项。未过时、已过时两组各按重要程度和时间排列。搜索和筛选作用于备忘录列表。日期页按设备自然日分组，未完成项看提醒时间，已完成项默认看实际完成时间。
- 提醒编辑按事项时区显示。`calendarOnly` 与 24 小时制的 `dialOnly` 分别处理日期与时间，确认后才由 `setDue` 转为 UTC。到点、跨天和回到前台时刷新投影。
- 编辑器有 650 毫秒防抖，并串行处理保存。自动保存更新当前内容，显式“保存并返回”才留下历史版本。每条最多 30 版，相邻内容相同会去重。恢复前校验预览所对应的版本，原内容、恢复结果和待同步修改在同一事务中保存，完成状态和回收站状态沿用当前值。
- 重复事项完成时，将本次归档和下一次安排一起写入。普通删除进入回收站。永久删除会清理本机记录、历史、待发修改和提醒，并保留带认证的删除标记，防止旧备份或离线副本复活。

## 存储与同步

- SQLite 结构为 v3。`records`、`history`、`outbox` 分别保存当前密文、历史和待上传操作。图片单独存入 `attachments` 和 `attachment_chunks`，`memo_images` 保存带认证的本机引用。归档和冲突副本可共享图片，最后一个引用移除后回收密文。
- 业务字段使用 XChaCha20-Poly1305 加密，身份信息纳入认证。主密码通过 Argon2id 包装资料库密钥。改密会重新包装，既有备份仍可用原密码打开。数据库中可见记录标识、游标、时间与密文长度等元数据。
- PostgreSQL API 为 v2。授权依据是 `session_user` 和 `vault_access`。先发送永久删除，再发送普通修改。操作 ID 用于幂等，基础版本用于检测冲突。拉取时先核对整页认证及游标连续性，再提交 SQLite 事务。通知仅提示有变化，断线后从持久游标续传。v1 服务端的永久删除保持排队，升级路径见[数据库部署](../database/README.md)。
- Android 的免密期从验证主密码或恢复码时开始计算，固定为 72 小时。手动锁定会暂停后台补同步，到期重新验证只影响前台解锁。设备密钥保护使用 Windows DPAPI 或 Android Keystore。平台解包返回可清理的字节副本。[免密规则](../lib/core/device_trust_policy.dart) · [设备服务](../lib/platform/device_services.dart)

## 本机图片

Windows 桌面端仅保留 `Ctrl+V` 粘贴图片，不设文件选择入口：原生层在启动和剪贴板变更时检查 PNG、DIB、DIBV5 格式，向 Dart 发送可用状态；标题或正文收到 `Ctrl+V` 后才读取图片字节。缓存为空或显示无图时会再查一次格式，覆盖快捷键先于系统通知到达的情况。纯文本走文本框原有粘贴动作。Android 提供相册选择和粘贴按钮。

图片在内存中校正方向、重新编码后分块加密。源图最多 32 MiB，处理后最多 8 MiB，长边最多 2048 像素，每条最多 9 张，每库最多 500 MiB。当前附件只在本机保存，未纳入同步、文字修改历史或加密备份。[处理流程](../lib/platform/image_processing.dart) · [附件约束](../lib/core/image_attachment.dart)

## 原生提醒

| Android 排程 | 到点行为 |
| --- | --- |
| 默认开启「到点自动响闹钟」 | 亮屏与息屏统一由 `AlarmManager.setAlarmClock` 唤醒并启动原生 `AlarmPlaybackService`（`USAGE_ALARM` 遵循系统静音与勿扰规则）；夜间勿扰（22:00—08:00）默认开启可手动关闭。 |
| 单条事项开启「不受夜间勿扰顺延」 | 即使处于夜间勿扰时段或全局关闭闹钟，仍按设定时间准时响闹钟。 |
| 关闭「到点自动响闹钟」 | 走普通通知，遵循夜间勿扰顺延。 |

`AlarmManager` 保存完整的触发日期和代次（Android 13+ 声明 `USE_EXACT_ALARM`，Android 12 使用 `SCHEDULE_EXACT_ALARM`）。改期、完成和取消撤销旧排程，接收端核对到点时间与早到重排上限。重启后恢复未来排程，错过的事项按防风暴策略（`<=2` 条且 `<5` 分钟逐条、否则单条汇总）补普通提示；设置页提供 4 项核心权限体检卡、电池无限制与主流厂商自启动直达，支持默认关闭的单进程防叠加常驻守护服务 `ReminderGuardService`（含持久化重启熔断器）以及零权限按需采样的「后台守护与资源监控」页。[排程与通知](../android/app/src/main/kotlin/app/xingji/memo/Reminders.kt) · [原生闹铃播放](../android/app/src/main/kotlin/app/xingji/memo/AlarmPlaybackService.kt) · [电池与厂商设置](../android/app/src/main/kotlin/app/xingji/memo/OemBackgroundSettings.kt) · [可选常驻守护](../android/app/src/main/kotlin/app/xingji/memo/ReminderGuardService.kt) · [资源监控采集](../android/app/src/main/kotlin/app/xingji/memo/AppResourceMonitor.kt)

Windows 采用主界面 `xingji.exe`（关闭即清密退进程）+ 独立极轻 Rust 原生守护 `xingji_reminder.exe`（任务管理器显示“星记后台提醒服务”，仅读 DPAPI 加密排程快照，零密钥接触）架构，由守护进程统一托管托盘、全局热键 `Ctrl+Shift+N`、内核定时器准时弹窗及休眠/开机逾期汇总；通知动作要匹配当前排程，锁定后操作需要先解锁。Android 后台补同步使用 JobScheduler，和前台同步共用互斥控制。

## 发布与验收记录

### 2026-12-29–30 体验与双端后台守护升级（0.5.2 后续迭代）

已完成 Phase 1–4 全部开发、回归测试、CI 验证与双端打包，不改变 SQLite v3 表结构、密文格式 v1 与 PostgreSQL v2 同步协议：

| 阶段与提交 | 已交付内容与核对结果 |
| --- | --- |
| Phase 1 · Markdown / 图片 / 保存提醒（`317a63c`） | 正文默认使用纯 Dart `package:markdown` 渲染（兼容中文标点紧贴 `**`、禁用远端图与原始 HTML、外链协议白名单）、编辑态轻量高亮与预览、卡片/历史摘要清理；精简图片区常驻小字，每条图片上限支持在设置页 `1–50` 自定义且下调上限只读兼容已有超限图；新建未设提醒保存前提供快捷预设/日期时间连选轻提示（含 `scrollable: true` 窄屏软键盘适配）。 |
| Phase 2 · Windows 一体化无边框顶栏（`9a5458c`） | 零第三方插件改造 Win32/DWM 非客户区（保留 Win11 圆角、阴影与贴靠），用单行 48px `DesktopTitleBar` 融合主工作区与解锁页，消除双顶栏与启动闪色。 |
| Phase 3 · Windows Rust 原生后台守护（`3be2804`） | 新增独立 `xingji_reminder.exe`（~281 KB，`FileDescription = 星记后台提醒服务`，零用户运行依赖）；DPAPI 加密快照 + `MsgWaitForMultipleObjects` 零轮询调度 + 逾期防风暴汇总 + 托盘/热键无缝移交 + Inno Setup 覆盖升级停服与卸载清理；修复停止服务自动复活与热键竞态。Win11 实机验收：30s 静置私有内存 1.39 MB、CPU 0.0%、定时 Toast 偏差 +31 ms、关窗热键移交 99 ms（竞争态恢复 26 ms、冷重启 37 ms）。 |
| Phase 4A/4B · Android 后台守护与体检（`1d4fa78`、`1743a26`） | 新增「设置 → 系统提醒」顶部后台守护体检卡（回前台自动刷新）、一键电池优化无限制与小米/华为/OPPO/vivo/三星厂商自启动直达、`RestoreReceiver` 开机逾期防风暴汇总与恢复回执；另提供默认关闭的可选纯 Kotlin `specialUse` 前台守护服务 `ReminderGuardService`（零 Flutter 引擎、零主密码、静默可折叠常驻状态通知，Android 12+/15+ 受限时安全降级）。 |
| 自动检查（2026-12-30） | `flutter analyze --no-pub` 0 问题；`flutter test --no-pub --concurrency=1` 95 通过 / 0 失败（5 项 PG 集成默认跳过）；`cargo test` 13 通过 / 0 失败；Windows Release（EXE/ZIP）与 Android Debug/Release APK 构建通过。 |

### 0.5.2 · 2026-12-17

围绕可靠性修复、存储与同步扩展、安全体验及工程化改进发布更新。

| 项目 | 已核对的结果 |
| --- | --- |
| 可靠性与安全体验 | 修复编辑器并发冲突连续分叉、单条损坏密文隔离加载及 Windows 自启托盘竞态；支持欢迎页以恢复码接入已有远程资料库，恢复码复制附加敏感剪贴板标记与 60 秒自动清理；Android 10 秒系统时钟测试面板收折入“高级排障与机型测试”。 |
| 存储与同步优化 | 本机 `outbox` 同一事项自动保存原地合并（至多保留 2 条）；本地写入改为增量刷新；补齐 SQLite 局部索引；新增可选服务端日志压缩脚本 [003_changes_compaction.sql](../database/003_changes_compaction.sql)。 |
| 构建与发布 | 收敛版本号至 `pubspec.yaml`（`0.5.2+10`）与 `tool/android_build_number.txt`（`17`）；CI 补齐 PostgreSQL 16 + TLS 集成测试与双端编译检查。 |

### 0.5.1 · 2026-11-20

本版的提醒日期与时间选择器、Windows 编辑框图片粘贴均已验收。

| 项目 | 已核对的结果 |
| --- | --- |
| 提醒日期与时间 | 双端工作流覆盖翻月选日、取消保留原值、小时切到分钟和事项时区跨 UTC 日期保存。Android API 26 模拟器完成触屏选日、拨盘确认与取消。 |
| Windows 图片粘贴 | 正文实测粘贴截图后显示缩略图，Chrome 复制图片可导入，普通文字可粘贴到标题和正文。快捷键回归另覆盖标题粘图、焦点范围、剪贴板通知晚到、处理中重复按键、损坏图片和配额。Android 编辑页保留两个导入按钮。[工作流回归](../test/workflow_test.dart) · [图片专项](../test/image_attachment_test.dart) |
| 自动检查 | 静态分析通过，默认 Flutter 回归通过 73 项，另有 5 项独立数据库用例按默认配置跳过。 |
| Windows 构建 | 安装器和程序文件版本均为 `0.5.1.9`。当时的 ZIP 中，安装器和安装说明逐字节核对通过。 |
| Android 构建 | 构建号 16，当时的 APK v2 签名通过原发布证书校验。含 ARMv7、ARM64、x86_64 三种架构，分发 APK 与该次构建输出一致。 |

### 早期版本

| 版本 | 已交付的改动与验证范围 |
| --- | --- |
| 0.5.0 | 双端加入本机图片、分块加密、配额与引用回收，SQLite 升为 v3。静态分析和 73 项 Flutter 测试通过，该轮包含 5 项隔离 PostgreSQL/TLS 用例。 |
| 0.3.6 | Android 全局闹铃增加亮屏通知、息屏交给时钟的分流。模拟器验证通知和时钟请求。修改历史加入显式保存、预览与事务恢复。 |
| 0.3.2–0.3.5 | Android 先修正到点重排和旧广播误触发，再引入前台 10 秒时钟测试，最后将正式事项接入系统时钟。API 26 模拟器观察到息屏后倒计时结束界面。实际扬声器声音和厂商后台策略属于真机验收项，需在真机上逐条确认。 |
| 0.3.0–0.3.1 | 已验证永久删除同步、旧备份防复活、数据库 v2 升级、双端密文互通和 Android 三天免密边界。 |
