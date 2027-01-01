#requires -Version 7.0
# L2 零缺陷门禁与夜间万级种子模糊编排脚本自测套件（check-design-contract / check-quint-spec / run-exploit-gate / run-t4-zero-bug-gate / run-nightly-fuzzing）。
$ErrorActionPreference = 'Stop'

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$scriptsDir = Join-Path $repoRoot 'scripts'
$checkContract = Join-Path $scriptsDir 'check-design-contract.ps1'
$checkQuint = Join-Path $scriptsDir 'check-quint-spec.ps1'
$exploitGate = Join-Path $scriptsDir 'run-exploit-gate.ps1'
$t4Gate = Join-Path $scriptsDir 'run-t4-zero-bug-gate.ps1'
$nightlyFuzz = Join-Path $scriptsDir 'run-nightly-fuzzing.ps1'

function Assert-Check([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('l2-zero-bug-gates-test-' + [guid]::NewGuid().ToString('N'))

try {
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null

    # 1. check-design-contract.ps1 正反例（含客户端同步契约列、spec-grill、exploit-target）
    $validContract = Join-Path $tempRoot 'valid_06_design_contract.md'
    $validBody = @'
# Demo T4 Contract
<!-- spec-grill: {"checkedItems":10,"resolvedQuestions":2,"status":"PASSED"} -->
<!-- mutation-target: {"targetClasses":["com.example.demo.DemoShopHandler"],"testClasses":["com.example.demo.DemoShopTest"],"minMutationScore":0.80,"enforceZeroCriticalSurvivors":true} -->
<!-- pbt-target: {"testClasses":["com.example.demo.DemoShopStatefulPbtTest"],"minTrials":20,"stepsPerTrial":30,"requireClientViewOracle":true} -->
<!-- exploit-target: {"moduleIds":["0x15"],"fuzzerTestClasses":["com.example.demo.DemoShopExploitTest"],"vectors":["EXP-01","EXP-02","EXP-08"]} -->

| 编号 | 当前 | 协议 | 前置 | 目标 | 错误码 | 条款 |
|---|---|---|---|---|---|---|
| `STM-01` | INIT | ShopBuy | 货币充足 | BOUGHT | 0 | BR-01 |
| `STM-02` | MAX | ShopBuy | 达到限购上限 | MAX | 1002 | EX-01 |
| `STM-03` | OLD_DAY | ShopBuy | 跨天自愈重置后购买 | BOUGHT | 0 | BR-02 |

| ID | 域 | 恒等式 | 入口 | 级别 |
|---|---|---|---|---|
| `INV-01` | 资产 | delta == -price | assertLedger | FATAL |

| ID | 单元 | 模式 | 跨天 | 懒重置 | 故障恢复 | 客户端同步契约 | 冷读 |
|---|---|---|---|---|---|---|---|
| `PFS-01` | DemoShopModule | 主表快照 | 00:00 | 写前自愈 | 快照回滚 | `LoginResponse全量 + Response` | SnapshotCodec |
'@
    [IO.File]::WriteAllBytes($validContract, $utf8NoBom.GetBytes(($validBody -replace "`r`n", "`n") + "`n"))

    $cdcOut = (& pwsh -NoProfile -File $checkContract -ContractPath $validContract -HostRoot $tempRoot -StrictStructuredTables -RequireClientSyncContract -RequireSpecGrill 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $cdcOut -match 'DESIGN_CONTRACT_CHECK_PASS: scanned=1 strictVerified=1 clientSyncVerified=1') "Valid L2 contract should pass: $cdcOut"

    # 2. check-quint-spec.ps1 静态校验（空壳恒真不变量必须拦截，非空状态不变量必须放行）
    $goodQnt = Join-Path $tempRoot 'good.qnt'
    $goodQntBody = @'
module DemoTransfer {
  var balanceA: int
  var balanceB: int
  action init = all { balanceA' = 100, balanceB' = 0 }
  action step = all { balanceA' = balanceA - 1, balanceB' = balanceB + 1 }
  val InvTotalConserved = balanceA + balanceB == 100
}
'@
    [IO.File]::WriteAllBytes($goodQnt, $utf8NoBom.GetBytes(($goodQntBody -replace "`r`n", "`n") + "`n"))
    $qOkOut = (& pwsh -NoProfile -File $checkQuint -SpecPath $goodQnt 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $qOkOut -match 'QUINT_CHECK_PASS') "Valid Quint spec should pass: $qOkOut"

    $badQnt = Join-Path $tempRoot 'trivial.qnt'
    $badQntBody = $goodQntBody -replace 'balanceA \+ balanceB == 100', 'true'
    [IO.File]::WriteAllBytes($badQnt, $utf8NoBom.GetBytes(($badQntBody -replace "`r`n", "`n") + "`n"))
    $qBadOut = (& pwsh -NoProfile -File $checkQuint -SpecPath $badQnt 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $qBadOut -match 'QUINT_TRIVIAL_INVARIANT') "Trivial Quint invariant must fail: $qBadOut"

    # 3. run-exploit-gate.ps1 靶向模式 + mock runner 校验
    $expPlanOut = (& pwsh -NoProfile -File $exploitGate -ContractPath $validContract -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $expPlanOut -match 'EXPLOIT_GATE_PLAN_READY: mode=TARGETED tests=com\.example\.demo\.DemoShopExploitTest vectors=EXP-01,EXP-02,EXP-08') "L2 exploit-gate plan should pass: $expPlanOut"

    $mockRunner = Join-Path $tempRoot 'mock-runner.ps1'
    [IO.File]::WriteAllBytes($mockRunner, $utf8NoBom.GetBytes("param([string]`$Project='',[string]`$Test='',[string]`$ExpectedTestsFile='',[string[]]`$ExtraArgs=@())`nWrite-Output `"MOCK_OK:`$Test`"`n"))
    $expRunOut = (& pwsh -NoProfile -File $exploitGate -ContractPath $validContract -SkipCompile -RunnerScript $mockRunner 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $expRunOut -match 'EXPLOIT_GATE_PASS: mode=TARGETED') "L2 exploit-gate mock run should pass: $expRunOut"

    # 4. run-t4-zero-bug-gate.ps1 动态规划校验
    $t4PlanOut = (& pwsh -NoProfile -File $t4Gate -ContractPath $validContract -HostRoot $tempRoot -RequireSpecGrill -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $t4PlanOut -match 'T4_ZERO_BUG_GATE_PLAN_READY:.*gates=arch-guard,mutation-gate,stateful-pbt,exploit-gate') "L2 T4 gate plan should pass: $t4PlanOut"

    # 5. run-nightly-fuzzing.ps1 规划、失败种子自动归档、归档种子优先重放与生产态 Fail-Closed
    $corpusFile = Join-Path $tempRoot 'seed-corpus.json'
    $nfPlanOut = (& pwsh -NoProfile -File $nightlyFuzz -Suite all -StatefulTestClass DemoPbt -DstTestClass DemoDst -ExploitTestClass DemoExp -BaseSeed 1000 -TotalSeeds 10000 -BatchSize 2500 -SeedCorpusPath $corpusFile -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $nfPlanOut -match 'NIGHTLY_FUZZ_PLAN_READY: suites=stateful-pbt,dst-gate,exploit-gate baseSeed=1000 totalSeeds=10000 batches=4 archivedSeeds=0') "Nightly fuzz plan should compute 4 batches for 10000 seeds: $nfPlanOut"

    # 模拟第 2 批（seed=1100）失败并验证自动归档至 seed-corpus.json（批跑须传 -Dstateful.pbt.masterSeed 而非 -Dstateful.pbt.seed 防 tries 坍缩为 1）
    $failOn1100Runner = Join-Path $tempRoot 'mock-fuzz-fail.ps1'
    $failRunnerCode = @'
param([string]$Project='',[string]$Test='',[string]$ExpectedTestsFile='',[string[]]$ExtraArgs=@())
$joined = $ExtraArgs -join ' '
if ($joined -match '-Dstateful\.pbt\.seed=') {
    Write-Error "BATCH_MUST_NOT_PASS_EXPLICIT_SINGLE_SEED:$joined"
    exit 1
}
if ($joined -match '-Dstateful\.pbt\.masterSeed=1100\b') {
    Write-Error 'SIMULATED_FUZZ_BREACH_1100'
    exit 1
}
Write-Output "FUZZ_BATCH_OK:$Test"
exit 0
'@
    [IO.File]::WriteAllBytes($failOn1100Runner, $utf8NoBom.GetBytes(($failRunnerCode -replace "`r`n", "`n") + "`n"))
    $nfFailOut = (& pwsh -NoProfile -File $nightlyFuzz -Suite stateful-pbt -StatefulTestClass DemoPbt -BaseSeed 1000 -TotalSeeds 300 -BatchSize 100 -SeedCorpusPath $corpusFile -RunnerScript $failOn1100Runner -SkipCompile 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $nfFailOut -match 'NIGHTLY_FUZZ_FAILED') "Nightly fuzz failure must return non-zero: $nfFailOut"
    Assert-Check (Test-Path -LiteralPath $corpusFile -PathType Leaf) "Nightly fuzz failure must archive seed corpus file"
    $savedCorpus = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($corpusFile, [Text.Encoding]::UTF8))
    Assert-Check (@($savedCorpus.seeds).Count -eq 1 -and [long]$savedCorpus.seeds[0].seed -eq 1100L) "Archived corpus must contain exact failing seed 1100"

    # 验证修复后（全部返回 0 的 runner）会优先重放归档种子 1100 并绿灯通过（无 failingTrialSeed 时以 masterSeed + tries=100 重放）
    $replayLog = Join-Path $tempRoot 'replay.log'
    $okLogRunner = Join-Path $tempRoot 'mock-fuzz-ok-log.ps1'
    [IO.File]::WriteAllBytes($okLogRunner, $utf8NoBom.GetBytes("param([string]`$Project='',[string]`$Test='',[string]`$ExpectedTestsFile='',[string[]]`$ExtraArgs=@())`nAdd-Content -LiteralPath '$replayLog' -Value (`$ExtraArgs -join ' ')`nexit 0`n"))
    $nfPassOut = (& pwsh -NoProfile -File $nightlyFuzz -Suite stateful-pbt -StatefulTestClass DemoPbt -BaseSeed 2000 -TotalSeeds 200 -BatchSize 100 -SeedCorpusPath $corpusFile -RunnerScript $okLogRunner -SkipCompile 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $nfPassOut -match 'NIGHTLY_FUZZ_PASS: batches=3 totalSeeds=200 baseSeed=2000 archivedSeeds=1') "Nightly fuzz must replay 1 archived seed + 2 new batches: $nfPassOut"
    $replayLines = @(Get-Content -LiteralPath $replayLog)
    Assert-Check ($replayLines.Count -eq 3 -and $replayLines[0] -match '-Dstateful\.pbt\.masterSeed=1100\b' -and $replayLines[0] -notmatch '-Dstateful\.pbt\.seed=' -and $replayLines[0] -match '-Dstateful\.pbt\.tries=100\b') "First execution must replay archived batch masterSeed 1100 with archived tries=100 (without single-seed clamp): $($replayLines -join '; ')"

    # 6. Round 2 上游回传回归（D5-HIGH-05/06/08/09 + D5-MED-04/05）：
    # 6.1 check-design-contract 剥离 HTML 注释、拦截未闭合围栏与空行断表孤立 PFS 行
    $htmlHiddenContract = Join-Path $tempRoot 'html_hidden_06.md'
    $htmlHiddenBody = @'
# Commented Tables
<!-- mutation-target: {"targetClasses":["com.example.demo.DemoShopHandler"],"testClasses":["com.example.demo.DemoShopTest"],"minMutationScore":0.85,"enforceZeroCriticalSurvivors":true} -->
<!--
| STM-01 | INIT | Buy | ok | DONE | 0 | BR-01 |
| INV-01 | asset | d==0 | assert | FATAL |
| PFS-01 | Mod | snap | 00:00 | lazy | rollback | Response | codec |
-->
'@
    [IO.File]::WriteAllBytes($htmlHiddenContract, $utf8NoBom.GetBytes(($htmlHiddenBody -replace "`r`n", "`n") + "`n"))
    $htmlOut = (& pwsh -NoProfile -File $checkContract -ContractPath $htmlHiddenContract -HostRoot $tempRoot -StrictStructuredTables 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $htmlOut -match 'MISSING_STATE_TRANSITION_MATRIX_ROW') "HTML-commented STM/INV/PFS rows must not pass check-design-contract: $htmlOut"

    $orphanPfsContract = Join-Path $tempRoot 'orphan_pfs_06.md'
    $orphanPfsBody = $validBody + "`n`n| ``PFS-02`` | OrphanMod | 主表快照 | 00:00 | 无 | 无 | ``无`` | Codec |"
    [IO.File]::WriteAllBytes($orphanPfsContract, $utf8NoBom.GetBytes(($orphanPfsBody -replace "`r`n", "`n") + "`n"))
    $orphanPfsOut = (& pwsh -NoProfile -File $checkContract -ContractPath $orphanPfsContract -HostRoot $tempRoot -StrictStructuredTables -RequireClientSyncContract 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $orphanPfsOut -match 'INVALID_PFS_CLIENT_SYNC_CELL') "Blank-line detached orphan PFS row must fail: $orphanPfsOut"

    # 6.2 check-quint-spec 校验 all { true } 空壳、.type 成员访问不截断、-MaxSteps<=0 拒绝
    $allTrueQnt = Join-Path $tempRoot 'all_true.qnt'
    $allTrueBody = $goodQntBody -replace 'balanceA \+ balanceB == 100', 'all { true }'
    [IO.File]::WriteAllBytes($allTrueQnt, $utf8NoBom.GetBytes(($allTrueBody -replace "`r`n", "`n") + "`n"))
    $allTrueOut = (& pwsh -NoProfile -File $checkQuint -SpecPath $allTrueQnt 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $allTrueOut -match 'QUINT_TRIVIAL_INVARIANT') "all { true } must be caught as trivial Quint invariant: $allTrueOut"

    $memberQnt = Join-Path $tempRoot 'member_type.qnt'
    $memberBody = $goodQntBody -replace 'balanceA \+ balanceB == 100', 'balanceA.type == 0 and balanceB >= 0'
    [IO.File]::WriteAllBytes($memberQnt, $utf8NoBom.GetBytes(($memberBody -replace "`r`n", "`n") + "`n"))
    $memberOut = (& pwsh -NoProfile -File $checkQuint -SpecPath $memberQnt 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $memberOut -match 'QUINT_CHECK_PASS') "Member access .type in Quint invariant must not truncate expression: $memberOut"

    $badStepsOut = (& pwsh -NoProfile -File $checkQuint -SpecPath $goodQnt -MaxSteps 0 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $badStepsOut -match 'QUINT_INVALID_MAX_STEPS') "-MaxSteps <= 0 must fail-closed: $badStepsOut"

    # 6.3 run-t4-zero-bug-gate 调无 -HostRoot 参数的宿主 check-quint-spec 不崩溃，且 dst-target+quint-spec 同在时传 -SkipQuint
    $hostMockDir = Join-Path $tempRoot 'host-mock-gates'
    New-Item -ItemType Directory -Path $hostMockDir -Force | Out-Null
    $t4Log = Join-Path $tempRoot 't4-host-calls.log'
    [IO.File]::WriteAllBytes((Join-Path $hostMockDir 'run-arch-guard.ps1'), $utf8NoBom.GetBytes("param([switch]`$SkipCompile)`nexit 0`n"))
    [IO.File]::WriteAllBytes((Join-Path $hostMockDir 'run-mutation-gate.ps1'), $utf8NoBom.GetBytes("param([Parameter(ValueFromRemainingArguments=`$true)][object[]]`$Rest)`nexit 0`n"))
    [IO.File]::WriteAllBytes((Join-Path $hostMockDir 'run-stateful-pbt.ps1'), $utf8NoBom.GetBytes("param([Parameter(ValueFromRemainingArguments=`$true)][object[]]`$Rest)`nexit 0`n"))
    [IO.File]::WriteAllBytes((Join-Path $hostMockDir 'run-exploit-gate.ps1'), $utf8NoBom.GetBytes("param([Parameter(ValueFromRemainingArguments=`$true)][object[]]`$Rest)`nexit 0`n"))
    [IO.File]::WriteAllBytes((Join-Path $hostMockDir 'run-dst-gate.ps1'), $utf8NoBom.GetBytes("param([string]`$Feature='',[string]`$ContractPath='',[switch]`$SkipCompile,[switch]`$SkipQuint,[switch]`$RequireCli)`nAdd-Content -LiteralPath '$t4Log' -Value (`"DST:SkipQuint=`" + `$SkipQuint.IsPresent)`nexit 0`n"))
    # 故意不声明 -HostRoot 参数（严格 CmdletBinding）模拟旧宿主 check-quint-spec.ps1
    [IO.File]::WriteAllBytes((Join-Path $hostMockDir 'check-quint-spec.ps1'), $utf8NoBom.GetBytes("[CmdletBinding()]`nparam([string]`$ContractPath='',[switch]`$RequireCli)`nAdd-Content -LiteralPath '$t4Log' -Value 'QUINT:OK'`nexit 0`n"))

    $dstQuintContract = Join-Path $tempRoot 'dst_quint_06.md'
    $dstQuintBody = ($validBody -replace '# Demo T4 Contract', "# Dst Quint Contract`n<!-- dst-target: {`"suiteClass`":`"com.example.demo.DemoDstTest`",`"defaultSeeds`":10,`"crossRpcSeeds`":5,`"lincheckTargetClasses`":[`"com.example.demo.Mailbox`"],`"replayProperty`":`"dst.seed`"} -->`n<!-- quint-spec: {`"specFiles`":[`"good.qnt`"],`"invariants`":[`"InvTotalConserved`"]} -->")
    [IO.File]::WriteAllBytes($dstQuintContract, $utf8NoBom.GetBytes(($dstQuintBody -replace "`r`n", "`n") + "`n"))
    $t4HostOut = (& pwsh -NoProfile -File $t4Gate -ContractPath $dstQuintContract -HostRoot $tempRoot -SkipCompile -ScriptsDir $hostMockDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $t4HostOut -match 'T4_ZERO_BUG_GATE_PASS:.*gates=arch-guard,mutation-gate,stateful-pbt,dst-gate,quint-spec,exploit-gate') "L2 T4 gate must invoke host check-quint-spec without -HostRoot crash and pass -SkipQuint: $t4HostOut"
    $t4Lines = @(Get-Content -LiteralPath $t4Log)
    Assert-Check (($t4Lines -contains 'DST:SkipQuint=True') -and ($t4Lines -contains 'QUINT:OK')) "L2 T4 gate must pass -SkipQuint to run-dst-gate and invoke check-quint-spec once: $($t4Lines -join '; ')"

    # 6.4 run-nightly-fuzzing 提取精确 failingTrialSeed 时按 tries=1 重放精确种子
    $exactCorpus = Join-Path $tempRoot 'exact-seed-corpus.json'
    $exactFailRunner = Join-Path $tempRoot 'mock-fuzz-exact-fail.ps1'
    $exactFailCode = @'
param([string]$Project='',[string]$Test='',[string]$ExpectedTestsFile='',[string[]]$ExtraArgs=@())
Write-Output '[STATEFUL_PBT_FAIL] failingTrialSeed=987654321'
exit 1
'@
    [IO.File]::WriteAllBytes($exactFailRunner, $utf8NoBom.GetBytes(($exactFailCode -replace "`r`n", "`n") + "`n"))
    $exactFailOut = (& pwsh -NoProfile -File $nightlyFuzz -Suite stateful-pbt -StatefulTestClass DemoPbt -BaseSeed 5000 -TotalSeeds 50 -BatchSize 50 -SeedCorpusPath $exactCorpus -RunnerScript $exactFailRunner -SkipCompile 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $exactFailOut -match 'NIGHTLY_FUZZ_FAILED') "Exact failingTrialSeed capture test expects failure"
    $exactLog = Join-Path $tempRoot 'exact-replay.log'
    $exactOkRunner = Join-Path $tempRoot 'mock-fuzz-exact-ok.ps1'
    [IO.File]::WriteAllBytes($exactOkRunner, $utf8NoBom.GetBytes("param([string]`$Project='',[string]`$Test='',[string]`$ExpectedTestsFile='',[string[]]`$ExtraArgs=@())`nAdd-Content -LiteralPath '$exactLog' -Value (`$ExtraArgs -join ' ')`nexit 0`n"))
    $exactPassOut = (& pwsh -NoProfile -File $nightlyFuzz -Suite stateful-pbt -StatefulTestClass DemoPbt -BaseSeed 6000 -TotalSeeds 10 -BatchSize 10 -SeedCorpusPath $exactCorpus -RunnerScript $exactOkRunner -SkipCompile 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $exactPassOut -match 'NIGHTLY_FUZZ_PASS:') "Exact failingTrialSeed replay should pass: $exactPassOut"
    $exactLines = @(Get-Content -LiteralPath $exactLog)
    Assert-Check ($exactLines[0] -match '-Dstateful\.pbt\.seed=987654321\b' -and $exactLines[0] -match '-Dstateful\.pbt\.tries=1\b') "When failingTrialSeed is captured, replay must use exact failingTrialSeed with tries=1: $($exactLines[0])"

    # 生产环境变量 Fail-Closed 拦截校验
    $savedRunMode = $env:SERVER_RUN_MODE
    try {
        $env:SERVER_RUN_MODE = 'PRODUCTION'
        $prodOut = (& pwsh -NoProfile -File $nightlyFuzz -Suite stateful-pbt -StatefulTestClass DemoPbt -PlanOnly 2>&1) | Out-String
        Assert-Check ($LASTEXITCODE -ne 0 -and $prodOut -match 'NIGHTLY_FUZZ_MODE_FORBIDDEN') "PRODUCTION env must block nightly fuzzing: $prodOut"
    } finally {
        if ($null -eq $savedRunMode) {
            Remove-Item Env:\SERVER_RUN_MODE -ErrorAction SilentlyContinue
        } else {
            $env:SERVER_RUN_MODE = $savedRunMode
        }
    }

    # 7. Round 3 上游回传回归（D5-HIGH-04 / D5-MED-01 / D5-LOW-01）：
    # 7.1 run-exploit-gate 同时传 -ContractPath + -TestClass + -HostRoot 时必须校验契约并保留 vectors/moduleIds
    $expComboOut = (& pwsh -NoProfile -File $exploitGate -ContractPath $dstQuintContract -HostRoot $tempRoot -TestClass 'com.example.CustomExploitTest' -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $expComboOut -match 'EXPLOIT_GATE_PLAN_READY: mode=TARGETED_CLASS tests=com\.example\.CustomExploitTest vectors=EXP-01,EXP-02,EXP-08') "run-exploit-gate with -ContractPath + -TestClass + -HostRoot must validate contract and keep vectors: $expComboOut"

    # 7.2 run-t4-zero-bug-gate 仅含普通“每日重置”的 3 行 STM 契约也必须强制要求 pbt-target
    $plainResetContract = Join-Path $tempRoot 'plain_reset_06.md'
    $plainResetBody = @'
# Plain Reset Contract
<!-- mutation-target: {"targetClasses":["com.example.demo.DemoShopHandler"],"testClasses":["com.example.demo.DemoShopTest"],"minMutationScore":0.85,"enforceZeroCriticalSurvivors":true} -->

| 编号 | 当前 | 协议 | 前置 | 目标 | 错误码 | 条款 |
|---|---|---|---|---|---|---|
| `STM-01` | INIT | Claim | 可领 | DONE | 0 | BR-01 |
| `STM-02` | DONE | Claim | 已领 | DONE | 1001 | EX-01 |
| `STM-03` | DONE | Claim | 每日重置后可再领 | DONE | 0 | BR-02 |

| ID | 域 | 恒等式 | 入口 | 级别 |
|---|---|---|---|---|
| `INV-01` | 计数 | c <= 1 | assert | FATAL |

| ID | 单元 | 模式 | 跨天 | 懒重置 | 故障恢复 | 客户端同步契约 | 冷读 |
|---|---|---|---|---|---|---|---|
| `PFS-01` | DemoMod | 主表快照 | 无 | 无 | 快照回滚 | `Response` | Codec |
'@
    [IO.File]::WriteAllBytes($plainResetContract, $utf8NoBom.GetBytes(($plainResetBody -replace "`r`n", "`n") + "`n"))
    $plainResetOut = (& pwsh -NoProfile -File $t4Gate -ContractPath $plainResetContract -HostRoot $tempRoot -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $plainResetOut -match 'T4_GATE_PBT_TARGET_REQUIRED_FOR_STATEFUL_CONTRACT') "3-row STM with plain '每日重置' must require pbt-target: $plainResetOut"

    # 7.3 check-quint-spec 多文件 + 跨文件共享 -Invariants 列表必须放行，缺任一不变量须失败
    $qntA = Join-Path $tempRoot 'multi_a.qnt'
    $qntB = Join-Path $tempRoot 'multi_b.qnt'
    [IO.File]::WriteAllBytes($qntA, $utf8NoBom.GetBytes("module MultiA {`n  var a: int`n  action init = a' = 1`n  action step = a' = a`n  val InvA = a >= 1`n}`n"))
    [IO.File]::WriteAllBytes($qntB, $utf8NoBom.GetBytes("module MultiB {`n  var b: int`n  action init = b' = 2`n  action step = b' = b`n  val InvB = b >= 2`n}`n"))
    $qMultiOk = (& pwsh -NoProfile -File $checkQuint -SpecPath "$qntA,$qntB" -Invariants 'InvA,InvB' 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $qMultiOk -match 'QUINT_CHECK_PASS.*files=2 invariants=2') "Multi-file Quint spec with disjoint invariants must pass: $qMultiOk"
    $qMultiMiss = (& pwsh -NoProfile -File $checkQuint -SpecPath "$qntA,$qntB" -Invariants 'InvA,InvMissing' 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $qMultiMiss -match 'QUINT_MISSING_INVARIANT') "Multi-file Quint spec missing required invariant must fail: $qMultiMiss"

    Write-Output 'L2_ZERO_BUG_GATES_TESTS_PASS'
} finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
