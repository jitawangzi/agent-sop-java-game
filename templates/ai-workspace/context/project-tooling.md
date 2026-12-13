{{CONTEXT_META}}
# 工程工具链与验证命令（{{PROJECT_NAME}}）

## 构建与编译

- **构建工具**：{{BUILD_TOOL}}（目标：{{TARGET_JDK}}）
- **主源码编译**：`{{COMPILE_CMD}}`
- **测试代码编译**：`{{COMPILE_TESTS_CMD}}`

## 自动化测试（经由 L2 防假绿执行器）

所有 JVM 单测与回归统一经由 `.ai-stack/scripts/run-jvm-tests.ps1` 执行，以强制破除跳过开关并核验 JUnit XML 新报告（拒绝零执行、过期报告与跳过用例）：

```powershell
# 运行全量测试
{{TEST_RUNNER_CMD}}

# 按子模块与测试类定点执行
{{TEST_RUNNER_CMD}} -Project <moduleName> -Test <TestClassName>

# 结合预期测试清单执行严格核验
{{TEST_RUNNER_CMD}} -Project <moduleName> -Test <TestClassName> -ExpectedTestsFile ./.ai-workspace/context/<expected-suite>.json
```

## 环境自检与工作区契约校验

```powershell
pwsh -NoProfile -File ./ai-sop.ps1 Doctor
pwsh -NoProfile -File ./ai-sop.ps1 Check
```
