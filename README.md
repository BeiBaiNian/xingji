<div align="center">
  <img src="assets/xingji.png" width="84" alt="星记 XingJi" />
  <h1>星记 XingJi</h1>
  <p><strong>离线优先的个人端到端加密备忘录 · 支持 Windows 11 与 Android 双端自托管密文同步</strong></p>
  <p>
    <a href="https://github.com/BeiBaiNian/xingji/actions/workflows/ci.yml"><img src="https://github.com/BeiBaiNian/xingji/actions/workflows/ci.yml/badge.svg" alt="CI Status" /></a>
    <a href="https://github.com/BeiBaiNian/xingji/releases/latest"><img src="https://img.shields.io/github/v/release/BeiBaiNian/xingji?label=Release" alt="Latest Release" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT License" /></a>
    <img src="https://img.shields.io/badge/Platform-Windows%2011%20%7C%20Android%208.0%2B-0891b2" alt="Platforms" />
  </p>
  <p>
    <a href="#下载与安装">下载安装</a> ·
    <a href="#界面预览">界面预览</a> ·
    <a href="#加密与同步架构">加密架构</a> ·
    <a href="docs/USER_GUIDE.md">使用说明</a> ·
    <a href="database/README.md">PostgreSQL 部署</a> ·
    <a href="SECURITY.md">安全策略</a>
  </p>
</div>

---

**星记（XingJi）** 是一款专注于隐私保护与可靠提醒的跨平台加密备忘录。所有备忘录业务内容在本机经 `libsodium`（**XChaCha20-Poly1305** + **Argon2id**）认证加密后写入本地 SQLite，无网络也可完整使用；需要跨电脑与手机协同工作时，可连接你自己部署的 **PostgreSQL** 实例实现端到端密文同步。

## 核心特性

| 维度 | 能力说明 |
| --- | --- |
| **端到端认证加密** | 标题、正文、标签、清单、提醒时间等业务字段均使用 **XChaCha20-Poly1305** 加密，记录身份与删除状态纳入 AAD 防篡改；主密码经 **Argon2id**（64 MiB / 3 轮）包装 256 位资料库密钥，并配发一次性离线恢复码 `XJ1.…`。 |
| **系统级设备凭据保护** | 可信设备密钥与已保存的数据库连接口令由 **Windows DPAPI** 或 **Android Keystore** 硬件/系统级封装；Android 支持固定 72 小时免密窗口与手动即刻锁定；恢复码复制自动附加系统敏感剪贴板保护并在 60 秒后自动清空。 |
| **今日待办与按日回看** | 首页聚焦本地自然日“今天”的未完成事项（按紧急程度与时间排序，过时自动置灰不丢数据）；支持每日/每周/工作日重复规则、完成后归档、按安排日期或实际完成日期回看，以及最多 30 版显式编辑历史预览与事务恢复。 |
| **双端原生提醒与闹钟** | Windows 原生桥接系统 Toast 通知、极轻 Rust 后台提醒守护、托盘驻留与 `Ctrl+Shift+N` 全局速记；Android 默认开启**亮屏/息屏统一系统级闹钟**（`setAlarmClock` + `USAGE_ALARM` 遵循系统静音与勿扰规则）、默认开启可手动关闭的**夜间勿扰（22:00—08:00）**与单条强提醒突破，并提供单实例可选常驻守护与资源监控页。 |
| **自托管密文同步** | 客户端直连自建 PostgreSQL（默认强制 TLS `verifyFull` 证书与主机名校验）；服务端通过 `SECURITY DEFINER` 存储过程执行最小权限隔离，日常同步账号无底层表直接读写权限；支持并发冲突副本保护与防复活认证永久删除。 |
| **本机分块加密图片** | Windows 在标题或正文按 `Ctrl+V` 直接粘贴截图/网页图片，Android 支持相册选图与剪贴板粘图；自动剥离 EXIF/GPS 隐私信息后经 **HKDF-SHA256** 派生子密钥分块加密存储，引用归零自动回收密文。 |

---

## 界面预览

### Windows 桌面端（浅色 / 深色主题）

| 今日待办工作区（浅色） | 今日待办工作区（深色） |
| :---: | :---: |
| <img src="docs/images/windows-today-light.png" alt="Windows 浅色工作区" width="100%" /> | <img src="docs/images/windows-today-dark.png" alt="Windows 深色工作区" width="100%" /> |

<details>
<summary>展开查看桌面端编辑器与原生提醒设置</summary>
<br />

| 备忘录编辑、Ctrl+V 本机图片与时区提醒 | Windows 系统提醒与开机后台驻留设置 |
| :---: | :---: |
| <img src="docs/images/windows-editor.png" alt="Windows 备忘录编辑器" width="100%" /> | <img src="docs/images/windows-settings-reminders.png" alt="Windows 提醒与启动设置" width="100%" /> |

</details>

### Android 移动端

| 资料库解锁与三天免密 | 今日待办（浅色） | 今日待办（深色） | 提醒与闹钟守护设置 |
| :---: | :---: | :---: | :---: |
| <img src="docs/images/android-unlock-dark.jpg" alt="Android 解锁页" width="100%" /> | <img src="docs/images/android-today-light.jpg" alt="Android 今日待办浅色" width="100%" /> | <img src="docs/images/android-today-dark.jpg" alt="Android 今日待办深色" width="100%" /> | <img src="docs/images/android-settings-reminders.jpg" alt="Android 提醒设置" width="100%" /> |

---

## 加密与同步架构

```mermaid
flowchart LR
  subgraph KeyLayer["密钥保护层"]
    PW["主密码<br/>Argon2id (64 MiB, 3 ops)"]
    RC["离线恢复码<br/>256-bit (XJ1.…)"]
    DK["设备信任密钥<br/>Windows DPAPI / Android Keystore"]
    VK["256-bit 资料库主密钥<br/>(libsodium SecureKey)"]
    PW -->|"解包 / 重包装"| VK
    RC -->|"应急解包"| VK
    DK -->|"本机免密期解包"| VK
  end

  subgraph ClientLayer["客户端业务与本地存储 (Flutter + FFI)"]
    MEMO["事项 / 清单 / 标签 / 历史 / 删除标记"]
    IMG["本机图片 (剥离 EXIF & GPS)"]
    AEAD["XChaCha20-Poly1305<br/>(绑定 vault/record/op AAD)"]
    HKDF["HKDF-SHA256 分块加密"]
    SQLITE[("本机 SQLite v3<br/>records · history · outbox<br/>purges · attachment_chunks")]

    VK --> AEAD
    VK --> HKDF
    MEMO --> AEAD --> SQLITE
    IMG --> HKDF --> SQLITE
  end

  subgraph SyncLayer["可选自托管同步层 (PostgreSQL 16)"]
    PG_RPC["SECURITY DEFINER 受控接口<br/>api_bootstrap · api_put<br/>api_purge · api_changes"]
    PG_DB[("xingji Schema<br/>仅存密文包与游标元数据")]
    SQLITE <-->|"TLS verifyFull + LISTEN/NOTIFY"| PG_RPC <--> PG_DB
  end
```

### 数据隐私边界一览

| 数据类别 | 存储与传输形态 | 服务器 / 数据库管理员能否读取明文？ |
| --- | --- | :---: |
| 事项标题、正文、标签、清单、提醒属性 | 客户端 `XChaCha20-Poly1305` 密文 | **不能** |
| 修改历史快照与 `.xingji` 导出备份 | 客户端认证密文包 | **不能** |
| 本机图片附件 | 去 EXIF 后分块密文（仅保存在添加该图的设备本机） | **不上传服务器** |
| 主密码与 256 位恢复码 | 永不落盘、永不发送；仅保存包装后的密钥信封 `envelope` | **不能** |
| 同步与运行元数据 | `vault_id`、`record_id`、`device_id`、同步游标、写入时间与密文长度 | 可见（用于增量同步、冲突检测与权限隔离） |

> 完整威胁模型、已知边界（如系统通知显示标题开关、改密前旧备份有效性说明）及私密漏洞上报渠道见 **[SECURITY.md](SECURITY.md)**。

---

## 下载与安装

前往本仓库 **[Releases 最新发行版页面](https://github.com/BeiBaiNian/xingji/releases/latest)** 下载对应平台安装包（顶部 Release 徽章会自动显示当前最新版本号），并使用同页的 `SHA256SUMS.txt` 校验文件完整性：

| 平台 | 系统要求 | 发布文件格式 | 安装说明 |
| --- | --- | --- | --- |
| **Windows** | Windows 11 x64 | `XingJi-<版本>-Windows-x64.zip` | **推荐**：解压到普通用户“下载”文件夹后运行其中的安装器（含安装说明与许可证） |
| **Windows** | Windows 11 x64 | `XingJi-<版本>-Windows-x64-Setup.exe` | 独立安装程序，普通用户权限默认安装至 `%LOCALAPPDATA%\Programs\XingJi` |
| **Android** | Android 8.0+ | `XingJi-<版本>-Android.apk` | v2 签名，含 `ARMv7` / `ARM64` / `x86_64`；可用同一签名直接覆盖旧版升级 |

详细升级与排障说明见 **[安装与升级指南](docs/USER_GUIDE.md#安装与升级)**。

---

## 快速上手

1. **单机离线记录**：首次启动在欢迎页创建资料库，设置至少 10 位的主密码，并将首次生成的**恢复码 `XJ1.…`** 离线妥善保存。即可开始新建待办、清单、重复提醒与版本历史。[首次使用与密码](docs/USER_GUIDE.md#首次使用与密码)
2. **添加本机图片**：Windows 在编辑页标题或正文按 `Ctrl+V` 直接粘贴截图或复制的图片（复制纯文本时保持常规文字粘贴）；Android 点击编辑页底部的“选择图片”或“粘贴图片”。图片仅在本机加密保存，换机前请另存原图。[本机图片说明](docs/USER_GUIDE.md#添加本机图片)
3. **配置双端同步**：按 **[PostgreSQL 部署说明](database/README.md)** 执行 `001`–`003` 初始化脚本并创建日常登录角色；先在原设备设置页配置连接完成首次同步，再在新设备欢迎页点击“连接已有资料库”，使用主密码或恢复码接入。[双端同步步骤](docs/USER_GUIDE.md#postgresql-双端同步)

---

## 从源码构建

项目基线环境为 **Flutter `3.47.8`（Dart `3.13.7`）**。Windows 编译需 Visual Studio 2022 C++ 桌面开发工具（MSVC v143）、Windows SDK 与 Inno Setup 7；Android 编译需 JDK 17、Android SDK 36 与 NDK `28.2.13676358`。完整环境说明见 **[构建与发布](docs/BUILD.md)**。

### 跨平台检查与 Android 构建（Linux / macOS / Windows）

```bash
git clone https://github.com/BeiBaiNian/xingji.git
cd xingji
dart run tool/check.dart                 # 依赖解析 + 静态分析 + 单并发全量回归测试
dart run tool/check.dart --build-android # 生成第三方许可证声明并构建 Android Release APK
```

### Windows PowerShell 完整测试与发行打包

```powershell
git clone https://github.com/BeiBaiNian/xingji.git
cd xingji
. .\tool\env.ps1
Get-XingJiDependencies
flutter analyze --no-pub
flutter test --no-pub --concurrency=1

.\tool\build.ps1 -SkipTests          # Windows：安装器、ZIP、SHA-256 清单 → dist\
.\tool\build_android.ps1 -SkipTests  # Android：签名 APK、说明、许可证 → dist\android\
```

---

## 仓库结构

| 路径 | 说明 |
| --- | --- |
| [lib/core/](lib/core/) | 核心领域模型、SQLite 事务与引用计数、`libsodium` 密钥包装与 AEAD 加密、PostgreSQL 同步引擎 |
| [lib/platform/](lib/platform/) | 双端提醒排程对账、Windows DPAPI FFI、图片 EXIF 剥离缩放、后台同步入口与敏感剪贴板通道 |
| [lib/ui/](lib/ui/) | 桌面工作区、移动工作区、自动保存防抖编辑器、按日浏览、历史预览及提醒诊断界面 |
| [windows/](windows/runner/) · [android/](android/app/src/main/kotlin/app/xingji/memo/) | Windows C++/WinRT + Rust 后台守护与 Android Kotlin（Keystore、AlarmManager、原生闹铃服务、单实例常驻守护、资源监控、JobScheduler）原生实现 |
| [database/](database/README.md) | PostgreSQL 最小权限结构脚本（`001_init.sql`、`002_permanent_delete.sql`、`003_changes_compaction.sql`）与运维指南 |
| [test/](test/) | 加密认证、存储回滚、永久删除、双端工作流以及隔离 PostgreSQL 16 + TLS 集成回归测试 |
| [tool/](tool/) | 版本号单一来源解析、Windows/Android 发布打包脚本、跨平台检查脚本与 CI 容器启动脚本 |
| [docs/](docs/AGENT_HANDOFF.md) | [使用说明](docs/USER_GUIDE.md)、[构建说明](docs/BUILD.md)、[发布流程](docs/RELEASING.md)、[开发交接](docs/AGENT_HANDOFF.md) |

---

## 参与贡献与安全反馈

- 提交 Issue 或 Pull Request 前请先阅读 **[贡献指南（CONTRIBUTING.md）](CONTRIBUTING.md)**，并确保 `flutter analyze --no-pub` 与 `flutter test --no-pub --concurrency=1` 全部通过。
- 改动同步协议或数据库结构时，请同步更新 [database/README.md](database/README.md) 与 [docs/AGENT_HANDOFF.md](docs/AGENT_HANDOFF.md) 中的兼容性说明。
- 发现潜在安全漏洞请**不要**创建公开 Issue，请遵循 **[安全策略（SECURITY.md）](SECURITY.md)** 通过 GitHub Private Vulnerability Reporting 私密提交。

## 开源许可

本项目源码基于 **[MIT 许可证](LICENSE)** 发布。随应用分发的第三方开源组件许可证与声明汇总见 **[第三方组件声明](docs/THIRD_PARTY_NOTICES.txt)**。
