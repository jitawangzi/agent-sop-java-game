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

    # 模拟第 2 批（seed=1100）失败并验证自动归档至 seed-corpus.json
    $failOn1100Runner = Join-Path $tempRoot 'mock-fuzz-fail.ps1'
    $failRunnerCode = @'
param([string]$Project='',[string]$Test='',[string]$ExpectedTestsFile='',[string[]]$ExtraArgs=@())
$joined = $ExtraArgs -join ' '
if ($joined -match '-Dstateful\.pbt\.seed=1100\b') {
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

    # 验证修复后（全部返回 0 的 runner）会优先重放归档种子 1100 并绿灯通过
    $replayLog = Join-Path $tempRoot 'replay.log'
    $okLogRunner = Join-Path $tempRoot 'mock-fuzz-ok-log.ps1'
    [IO.File]::WriteAllBytes($okLogRunner, $utf8NoBom.GetBytes("param([string]`$Project='',[string]`$Test='',[string]`$ExpectedTestsFile='',[string[]]`$ExtraArgs=@())`nAdd-Content -LiteralPath '$replayLog' -Value (`$ExtraArgs -join ' ')`nexit 0`n"))
    $nfPassOut = (& pwsh -NoProfile -File $nightlyFuzz -Suite stateful-pbt -StatefulTestClass DemoPbt -BaseSeed 2000 -TotalSeeds 200 -BatchSize 100 -SeedCorpusPath $corpusFile -RunnerScript $okLogRunner -SkipCompile 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $nfPassOut -match 'NIGHTLY_FUZZ_PASS: batches=3 totalSeeds=200 baseSeed=2000 archivedSeeds=1') "Nightly fuzz must replay 1 archived seed + 2 new batches: $nfPassOut"
    $replayLines = @(Get-Content -LiteralPath $replayLog)
    Assert-Check ($replayLines.Count -eq 3 -and $replayLines[0] -match '-Dstateful\.pbt\.seed=1100\b') "First execution must replay archived seed 1100: $($replayLines -join '; ')"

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

    Write-Output 'L2_ZERO_BUG_GATES_TESTS_PASS'
} finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
