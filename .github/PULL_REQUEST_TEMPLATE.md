## 改动说明

- 简述本次修改解决的问题或新增的能力：
- 关联 Issue（如有）：

## 自检清单

- [ ] 已阅读 [CONTRIBUTING.md](../CONTRIBUTING.md)，日志、诊断与未加密字段中未引入任何业务明文或凭据
- [ ] 本地或 CI 已通过 `flutter analyze --no-pub` 与 `flutter test --no-pub --concurrency=1`
- [ ] 若修改了 `windows/` 或 `android/` 原生代码，已确认对应平台编译通过
- [ ] 若修改了 SQLite / PostgreSQL 结构或同步行为，已更新 `database/README.md` 与 `docs/AGENT_HANDOFF.md` 并附带兼容/回归测试
- [ ] 若升级或变更了第三方依赖，已更新 `docs/THIRD_PARTY_NOTICES.txt`
