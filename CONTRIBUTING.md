# 参与贡献（Contributing Guide）

欢迎为星记（XingJi）提交问题反馈、文档改进或代码 Pull Request。开始前请先阅读本文与 [开发交接说明](docs/AGENT_HANDOFF.md)。

## 1. 开发环境准备

版本基线与官方构建保持一致（详见 [构建与发布说明](docs/BUILD.md)）：

- **Flutter / Dart**：Flutter `3.47.8`（Dart `3.13.7`），依赖由 `pubspec.lock` 锁定。
- **Windows 端**：Windows 11 x64、Visual Studio 2022 C++ 桌面开发工具（MSVC v143）与 Windows SDK；打包安装器另需 Inno Setup 7。
- **Android 端**：JDK 17、Android SDK 36、NDK `28.2.13676358`。
- **数据库集成测试（可选）**：PostgreSQL 16（Docker 或独立测试实例）。

## 2. 提交前的本地检查

所有 PR 必须通过静态分析与单并发回归测试（`--concurrency=1` 避免并发争用测试 SQLite 资源）。

### 跨平台通用入口（Linux / macOS / Windows）
```bash
dart run tool/check.dart
```

### Windows PowerShell 工作区入口
```powershell
. .\tool\env.ps1
Get-XingJiDependencies
flutter analyze --no-pub
flutter test --no-pub --concurrency=1
```

### 涉及同步协议、TLS 或 PostgreSQL 脚本时
如果有 Docker 与 Bash 环境，可直接复用 CI 脚本启动带自签 TLS 的隔离 PostgreSQL 16 容器（端口 `55473`）并跑通 5 项数据库集成用例：

```bash
bash tool/ci/start_pg_test.sh
XINGJI_PG_TEST=1 XINGJI_TEST_CA=./xingji-test-ca.pem \
  flutter test --no-pub --concurrency=1 \
  test/sync_integration_test.dart test/purge_sync_test.dart test/transport_test.dart
```

## 3. 设计与安全准则

星记处理用户的私密备忘录，代码评审会严格核对以下红线：

1. **绝不泄露业务明文**：标题、正文、标签、清单、主密码、恢复码及数据库口令不得写入标准输出、崩溃日志、诊断回执（如 `ReminderDiagnostics`）或未加密的数据库列。
2. **先认证后采信**：从 SQLite、备份文件或 PostgreSQL 读取的任何密文包与删除标记，必须先完成 AEAD 认证与身份字段（`vault_id`、`record_id`、`deleted`）核对，再在事务内更新本地状态或推进同步游标。
3. **数据与协议兼容**：
   - 修改 SQLite 表结构或迁移逻辑时，确保旧版资料库可无损升级并补充对应升级回归测试。
   - 修改 PostgreSQL 函数或表结构时，新增幂等、可事务回滚的编号升级脚本（如 `database/00X_*.sql`），禁止破坏旧客户端的基本读写安全，并同步更新 [database/README.md](database/README.md) 与 [docs/AGENT_HANDOFF.md](docs/AGENT_HANDOFF.md)。
4. **原生代码警告零容忍**：Windows C++ 工程启用了 `/W4 /WX`（警告视为错误），修改 `windows/runner/` 或 `android/` 后请确认对应平台的 `--debug` 编译通过。
5. **依赖变更**：尽量保持精简的依赖树；升级或新增依赖后，请运行 `dart run tool/collect_notices.dart`（或 `.\tool\collect_notices.ps1`）同步更新 [docs/THIRD_PARTY_NOTICES.txt](docs/THIRD_PARTY_NOTICES.txt)。

## 4. 提交信息与 PR 规范

- 推荐使用清晰的中文或英文前缀：`feat:`、`fix:`、`perf:`、`ci:`、`docs:`、`test:`、`deps:`、`chore:`。
- **严禁提交私有材料**：确认提交中不含 `.signing/`、`*.p12`、`*.keystore`、`*.dpapi`、`*.xingji`、`*.sqlite3` 或任何真实环境口令。
- 安全漏洞请遵循 [SECURITY.md](SECURITY.md) 私密上报，不要直接提公开 Issue 或公开 PR。
