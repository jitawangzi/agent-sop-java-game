{{CONTEXT_META}}
# 宿主项目 AI 上下文索引（{{PROJECT_NAME}}）

本目录属于三层架构中的第 3 层（`.ai-workspace/context/`），承载当前宿主项目的架构映射、业务规范增量与工具链命令。
第 2 层通用规范位于 `.ai-stack/rules/`（`coding-style-base.md`、`architecture-principles.md`、`defect-catalog.md`），本目录仅记录宿主差异化约束与具体代码入口。

## 文档索引

- [project-summary.md](./project-summary.md) — 工程概览、构建工具（{{BUILD_TOOL}} / {{TARGET_JDK}}）与模块边界
- [coding-style.md](./coding-style.md) — 宿主专属编码约定、时钟/日志/资源 API 与异常规范
- [business-logic-pattern.md](./business-logic-pattern.md) — 宿主请求链路、模块保存模型与业务模式映射
- [project-tooling.md](./project-tooling.md) — 编译、测试执行器与本地验证命令
- [defect-checkpoints.md](./defect-checkpoints.md) — 将 L2 17 项缺陷模式映射到本服具体类与校验点
- [project-policy.json](./project-policy.json) — 宿主扩展路径规则、高危触发器与 VCS 协作策略
- [verification-commands.json](./verification-commands.json) — AI SOP 校验命令配置
- [verification-inputs.json](./verification-inputs.json) — 工作区输入摘要纳入与排除规则
