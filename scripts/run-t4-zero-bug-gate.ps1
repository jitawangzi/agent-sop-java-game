#Requires -Version 7.0
<#
.SYNOPSIS
    T4 零缺陷动态分级聚合硬门禁（L2 跨项目通用编排入口）。
.DESCRIPTION
    依据目标功能 06_design_contract.md 的三表结构与元数据特征，按固定顺序动态编排执行：
    1. 静态设计契约强校验（check-design-contract.ps1 -StrictStructuredTables -RequireClientSyncContract）；
    2. 强制门禁 1：arch-guard（宿主脚本 run-arch-guard.ps1）；
    3. 强制门禁 2：mutation-gate（强制声明 mutation-target 且 enforceZeroCriticalSurvivors=true、minMutationScore>=0.80）；
    4. 条件门禁 3：stateful-pbt（声明 pbt-target 或 STM-* 含周期/多状态特征时强绑）；
    5. 条件门禁 4：dst-gate / quint-spec（声明 dst-target/quint-spec 或 PFS-* 含跨服/异步锁特征时强绑；两者同在时均校验且防重复跑 Quint）；
    6. 条件门禁 5：exploit-gate（声明 exploit-target 时按向量集强绑，-RequireExploitForWrite 时写协议契约须声明 exploit-target 或具名 exploit-exempt）。
#>
[CmdletBinding()]
param(
    [string]$Feature = '',
    [string]$ContractPath = '',
    [string]$HostRoot = '',
    [switch]$RequireSpecGrill,
    [switch]$RequireCleanRoom,
    [switch]$RequireExploitForWrite,
    [switch]$RequireQuintCli,
    [switch]$SkipCompile,
    [switch]$PlanOnly,
    [string]$ScriptsDir = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$stackRoot = Split-Path -Parent $PSScriptRoot
$effectiveHostRoot = if (-not [string]::IsNullOrWhiteSpace($HostRoot)) {
    [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($HostRoot))
} else {
    [IO.Path]::GetFullPath((Split-Path -Parent $stackRoot))
}

$effectiveScriptsDir = if (-not [string]::IsNullOrWhiteSpace($ScriptsDir)) {
    [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ScriptsDir))
} else {
    Join-Path $effectiveHostRoot '.ai-workspace/scripts'
}

$checkContractScript = Join-Path $PSScriptRoot 'check-design-contract.ps1'

function Resolve-SubGateScript([string]$FileName) {
    $primary = Join-Path $effectiveScriptsDir $FileName
    if (Test-Path -LiteralPath $primary -PathType Leaf) {
        return $primary
    }
    $fallback = Join-Path $PSScriptRoot $FileName
    if ([string]::IsNullOrWhiteSpace($ScriptsDir) -and (Test-Path -LiteralPath $fallback -PathType Leaf)) {
        return $fallback
    }
    return $primary
}

function Test-ScriptDeclaresParameter([string]$ScriptFile, [string]$ParamName) {
    try {
        $cmd = Get-Command -Name $ScriptFile -ErrorAction Stop
        return ($null -ne $cmd.Parameters -and $cmd.Parameters.ContainsKey($ParamName))
    } catch {
        return $false
    }
}

function Strip-MarkdownFencesOnly([string]$Text) {
    $lines = $Text -split "`r?`n"
    $cleanLines = [System.Collections.Generic.List[string]]::new()
    $inFence = $false
    $fenceChar = ''
    $fenceLen = 0
    foreach ($line in $lines) {
        if (-not $inFence) {
            if ($line -match '^\s{0,3}(`{3,}|~{3,})(.*)$') {
                $marker = $Matches[1]
                $info = $Matches[2]
                if ($marker[0] -eq '`' -and $info.Contains('`')) {
                    $cleanLines.Add($line)
                    continue
                }
                $inFence = $true
                $fenceChar = [string]$marker[0]
                $fenceLen = $marker.Length
                continue
            }
            $cleanLines.Add($line)
        } else {
            if ($line -match ('^\s{0,3}' + [regex]::Escape($fenceChar) + '{' + $fenceLen + ',}\s*$')) {
                $inFence = $false
                $fenceChar = ''
                $fenceLen = 0
            }
        }
    }
    if ($inFence) {
        throw "T4_GATE_UNCLOSED_MARKDOWN_FENCE: Unclosed Markdown code fence detected in design contract"
    }
    return $cleanLines
}

function Strip-MarkdownCodeBlocksAndSpans([string]$Text) {
    $cleanLines = Strip-MarkdownFencesOnly -Text $Text
    $joined = $cleanLines -join "`n"
    return [regex]::Replace($joined, '(?<!`)(`+)(?!`)(?:[^`\r\n]+|(?!\1(?!`))(?>`+))*?(?<!`)\1(?!`)', '')
}

function Try-ParseSingleLineTarget([string]$StrippedContent, [string]$TagName) {
    $pattern = '(?s)<!--\s*' + [regex]::Escape($TagName) + ':(.*?)-->'
    $matches = [regex]::Matches($StrippedContent, $pattern)
    if ($matches.Count -eq 0) { return $null }
    if ($matches.Count -gt 1) {
        throw "T4_GATE_DUPLICATE_METADATA_BLOCK: Found $($matches.Count) <!-- ${TagName}: ... --> blocks (at most 1 allowed)"
    }
    $rawInner = $matches[0].Groups[1].Value.Trim()
    if (($rawInner -match '[\r\n]') -or -not ($rawInner.StartsWith('{') -and $rawInner.EndsWith('}'))) {
        throw "T4_GATE_INVALID_METADATA_FORMAT: <!-- ${TagName}: ... --> must be a single-line JSON object"
    }
    return (ConvertFrom-Json -InputObject $rawInner -ErrorAction Stop)
}

function Resolve-TargetContract {
    if (-not [string]::IsNullOrWhiteSpace($ContractPath)) {
        $resolved = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ContractPath))
        if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
            throw "T4_GATE_CONTRACT_MISSING: Specified contract path does not exist: '$resolved'"
        }
        $parentFeature = Split-Path -Leaf (Split-Path -Parent $resolved)
        $derivedFeature = if (-not [string]::IsNullOrWhiteSpace($Feature)) { $Feature.Trim() } else { $parentFeature }
        $isCanonicalHostSpec = $false
        if ($derivedFeature -match '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
            $canonicalPath = [IO.Path]::GetFullPath((Join-Path $effectiveHostRoot ".ai-specs/features/$derivedFeature/06_design_contract.md"))
            $isCanonicalHostSpec = $resolved.Equals($canonicalPath, [System.StringComparison]::OrdinalIgnoreCase)
        }
        return [pscustomobject]@{
            ContractPath   = $resolved
            FeatureName    = $derivedFeature
            IsHostSpecPath = $isCanonicalHostSpec
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Feature)) {
        if ($Feature -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
            throw "T4_GATE_INVALID_FEATURE_NAME: -Feature '$Feature' must be a single alphanumeric feature directory name"
        }
        $candidate = [IO.Path]::GetFullPath((Join-Path $effectiveHostRoot ".ai-specs/features/$Feature/06_design_contract.md"))
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            throw "T4_GATE_CONTRACT_MISSING: Design contract not found for feature '$Feature': '$candidate'"
        }
        return [pscustomobject]@{
            ContractPath   = $candidate
            FeatureName    = $Feature.Trim()
            IsHostSpecPath = $true
        }
    }

    $specDir = [string]$env:AI_SOP_SPEC_DIR
    if ([string]::IsNullOrWhiteSpace($specDir) -or -not (Test-Path -LiteralPath $specDir -PathType Container)) {
        throw "T4_GATE_SPEC_DIR_MISSING: 未显式传入 -Feature/-ContractPath 且环境变量 AI_SOP_SPEC_DIR 未设置或目录不存在（'$specDir'）。"
    }
    $fromEnv = [IO.Path]::GetFullPath((Join-Path $specDir '06_design_contract.md'))
    if (-not (Test-Path -LiteralPath $fromEnv -PathType Leaf)) {
        throw "T4_GATE_CONTRACT_MISSING: 未找到设计契约文件 '$fromEnv'。"
    }
    $envFeature = Split-Path -Leaf $specDir
    $isEnvCanonicalHostSpec = $false
    if ($envFeature -match '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
        $canonicalEnvPath = [IO.Path]::GetFullPath((Join-Path $effectiveHostRoot ".ai-specs/features/$envFeature/06_design_contract.md"))
        $isEnvCanonicalHostSpec = $fromEnv.Equals($canonicalEnvPath, [System.StringComparison]::OrdinalIgnoreCase)
    }
    return [pscustomobject]@{
        ContractPath   = $fromEnv
        FeatureName    = $envFeature
        IsHostSpecPath = $isEnvCanonicalHostSpec
    }
}

$targetInfo = Resolve-TargetContract
$resolvedContractPath = $targetInfo.ContractPath
$featureName = $targetInfo.FeatureName

$contractArgs = @(
    '-NoProfile', '-File', $checkContractScript,
    '-ContractPath', $resolvedContractPath,
    '-HostRoot', $effectiveHostRoot,
    '-StrictStructuredTables',
    '-RequireClientSyncContract'
)
if ($RequireSpecGrill.IsPresent) {
    $contractArgs += '-RequireSpecGrill'
}
Write-Host "[t4-zero-bug-gate] 校验设计契约与同步契约列: $resolvedContractPath"
& pwsh @contractArgs
if ($LASTEXITCODE -ne 0) {
    throw "T4_GATE_CONTRACT_CHECK_FAILED: check-design-contract.ps1 failed for '$resolvedContractPath'"
}

$rawContent = [IO.File]::ReadAllText($resolvedContractPath, [Text.Encoding]::UTF8)
$unFencedLines = Strip-MarkdownFencesOnly -Text $rawContent
$strippedContent = Strip-MarkdownCodeBlocksAndSpans -Text $rawContent

$mutationTarget = Try-ParseSingleLineTarget -StrippedContent $strippedContent -TagName 'mutation-target'
$pbtTarget = Try-ParseSingleLineTarget -StrippedContent $strippedContent -TagName 'pbt-target'
$dstTarget = Try-ParseSingleLineTarget -StrippedContent $strippedContent -TagName 'dst-target'
$quintSpec = Try-ParseSingleLineTarget -StrippedContent $strippedContent -TagName 'quint-spec'
$exploitTarget = Try-ParseSingleLineTarget -StrippedContent $strippedContent -TagName 'exploit-target'
$exploitExempt = Try-ParseSingleLineTarget -StrippedContent $strippedContent -TagName 'exploit-exempt'

if ($null -eq $mutationTarget) {
    throw "T4_GATE_MUTATION_TARGET_REQUIRED: T4 delivery requires <!-- mutation-target: {...} --> in '$resolvedContractPath'"
}
if ($true -ne $mutationTarget.enforceZeroCriticalSurvivors) {
    throw "T4_GATE_CRITICAL_SURVIVOR_ENFORCEMENT_REQUIRED: T4 mutation-target must set enforceZeroCriticalSurvivors=true in '$resolvedContractPath'"
}
if ($null -eq $mutationTarget.PSObject.Properties['minMutationScore'] -or ([double]$mutationTarget.minMutationScore -lt 0.80)) {
    throw "T4_GATE_MIN_MUTATION_SCORE_TOO_LOW: T4 mutation-target.minMutationScore must be >= 0.80, actual=$($mutationTarget.minMutationScore) in '$resolvedContractPath'"
}
if ($null -ne $mutationTarget.PSObject.Properties['maxTimedOutRatio'] -and $null -ne $mutationTarget.maxTimedOutRatio -and ([double]$mutationTarget.maxTimedOutRatio -gt 0.50)) {
    throw "T4_GATE_MAX_TIMED_OUT_RATIO_TOO_HIGH: T4 mutation-target.maxTimedOutRatio must be <= 0.50, actual=$($mutationTarget.maxTimedOutRatio) in '$resolvedContractPath'"
}

$stmRows = [System.Collections.Generic.List[string]]::new()
$pfsRows = [System.Collections.Generic.List[string]]::new()
$unFencedNoHtml = [regex]::Replace(($unFencedLines -join "`n"), '(?s)<!--.*?-->', '')
foreach ($ln in ($unFencedNoHtml -split "`r?`n")) {
    if ($ln -match '^\s*\|\s*(?:[*_~`]+\s*)?STM-\d+(?:\s*[*_~`]+)?(?:\s+[^|\r\n]+)?\s*\|') { $stmRows.Add($ln) }
    elseif ($ln -match '^\s*\|\s*(?:[*_~`]+\s*)?PFS-\d+(?:\s*[*_~`]+)?(?:\s+[^|\r\n]+)?\s*\|') { $pfsRows.Add($ln) }
}

$stmText = $stmRows -join "`n"
$pfsText = $pfsRows -join "`n"
$hasStatefulPeriodicSignal = ($stmRows.Count -ge 3) -and (
    ($stmText -match '(跨天|跨周期|跨周|跨月|日切|重置|限购|上限|NewDay|NewDay5|周期|保底|通行证|刷新|冷却|计数|次/日|次/周)') -or
    ($pfsText -match '(00:00|05:00|NewDay|NewDay5|懒重置|周期自愈)')
)
$hasCrossOrAsyncLockSignal = ($pfsText -match '(跨服|分布式锁|CrossServer|CrossRpc|DistributedLock|Async|Future|CompletableFuture|COMMITTED_BUT_TIMEOUT|RPC\s*超时|独立表异步|跨进程|RPC)')

if ($hasStatefulPeriodicSignal -and $null -eq $pbtTarget) {
    throw "T4_GATE_PBT_TARGET_REQUIRED_FOR_STATEFUL_CONTRACT: Contract '$resolvedContractPath' declares multi-state periodic STM-* transitions ($($stmRows.Count) rows) without <!-- pbt-target: {...} -->"
}
if ($hasCrossOrAsyncLockSignal -and $null -eq $dstTarget -and $null -eq $quintSpec) {
    throw "T4_GATE_DST_TARGET_REQUIRED_FOR_ASYNC_OR_CROSS: Contract '$resolvedContractPath' declares cross-server or async-lock PFS-* semantics without <!-- dst-target: {...} --> or <!-- quint-spec: {...} -->"
}

$hasValidExploitExempt = $false
if ($null -ne $exploitExempt) {
    $exemptReason = if ($null -ne $exploitExempt.PSObject.Properties['reason'] -and ($exploitExempt.reason -is [string])) { $exploitExempt.reason.Trim() } else { '' }
    $compactReason = ($exemptReason -replace '\s+', '')
    if ($compactReason.Length -lt 10 -or $exemptReason -match '(?i)(TODO_CONTRACT_|\bTODO\b|\bTBD\b|待定|暂缓|跳过|\bskip\b|\btemp\b)') {
        throw "T4_GATE_INVALID_EXPLOIT_EXEMPT_REASON: exploit-exempt.reason must be at least 10 non-whitespace chars without placeholders in '$resolvedContractPath'"
    }
    $hasValidExploitExempt = $true
}
$requiresExploitTarget = ($stmRows.Count -ge 1) -and (-not $hasValidExploitExempt) -and (
    ($stmText -match '(Request|购买|领奖|领取|扣费|扣除|消耗|发奖|奖励|合成|分解|穿戴|升级|强化|抽奖|招募|刷新|捐献|申请|删除|修改|设置|兑换|出售|使用|写入|提交|Buy|Claim|Receive|Draw|Upgrade|Use|Sell|Donate|Update|Set|Create|Delete)') -or
    ($pfsText -match '(写协议|写入口|写前|定时快照|独立表|DAO|落库|保存)')
)
if ($RequireExploitForWrite.IsPresent -and $requiresExploitTarget -and ($null -eq $exploitTarget)) {
    throw "T4_GATE_EXPLOIT_TARGET_REQUIRED_FOR_WRITE_CONTRACT: Write contract requires <!-- exploit-target: {...} --> (or named <!-- exploit-exempt: {`"reason`":`"...`"} --> for read-only/infra) in '$resolvedContractPath'"
}

$plannedGates = [System.Collections.Generic.List[string]]::new()
$plannedGates.Add('arch-guard')
$plannedGates.Add('mutation-gate')
if ($null -ne $pbtTarget) { $plannedGates.Add('stateful-pbt') }
if ($null -ne $dstTarget) { $plannedGates.Add('dst-gate') }
if ($null -ne $quintSpec) { $plannedGates.Add('quint-spec') }
if ($null -ne $exploitTarget) { $plannedGates.Add('exploit-gate') }

if ($PlanOnly.IsPresent) {
    Write-Output ("T4_ZERO_BUG_GATE_PLAN_READY: feature={0} gates={1}" -f $featureName, ($plannedGates -join ','))
    exit 0
}

Push-Location $effectiveHostRoot
try {
    if (-not $SkipCompile.IsPresent) {
        Write-Host '[t4-zero-bug-gate] 执行全工程生产代码编译...'
        & mvn -B '-DskipTests' compile
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }

    # Gate 1: arch-guard
    $archScript = Resolve-SubGateScript 'run-arch-guard.ps1'
    if (-not (Test-Path -LiteralPath $archScript -PathType Leaf)) {
        throw "T4_GATE_RUNNER_MISSING: Missing arch-guard runner script: $archScript"
    }
    & pwsh -NoProfile -File $archScript -SkipCompile
    if ($LASTEXITCODE -ne 0) {
        throw "T4_GATE_ARCH_GUARD_FAILED: arch-guard failed with exit code $LASTEXITCODE"
    }

    # Gate 2: mutation-gate
    $mutScript = Resolve-SubGateScript 'run-mutation-gate.ps1'
    if (-not (Test-Path -LiteralPath $mutScript -PathType Leaf)) {
        throw "T4_GATE_RUNNER_MISSING: Missing mutation-gate runner script: $mutScript"
    }
    $mutArgs = @('-NoProfile', '-File', $mutScript, '-SkipCompile')
    if ($targetInfo.IsHostSpecPath) {
        $mutArgs += @('-Feature', $featureName)
    } else {
        $mutArgs += @('-TargetClasses', ($mutationTarget.targetClasses -join ','))
        if ($null -ne $mutationTarget.testClasses -and $mutationTarget.testClasses.Count -gt 0) {
            $mutArgs += @('-TestClasses', ($mutationTarget.testClasses -join ','))
        }
        if ($null -ne $mutationTarget.PSObject.Properties['acceptanceModuleIds'] -and $null -ne $mutationTarget.acceptanceModuleIds -and $mutationTarget.acceptanceModuleIds.Count -gt 0) {
            $mutArgs += @('-AcceptanceModuleIds', ($mutationTarget.acceptanceModuleIds -join ','))
        }
        $mutArgs += @('-MinMutationScore', ([double]$mutationTarget.minMutationScore).ToString([System.Globalization.CultureInfo]::InvariantCulture))
        if ($null -ne $mutationTarget.PSObject.Properties['maxTimedOutRatio'] -and $null -ne $mutationTarget.maxTimedOutRatio) {
            $mutArgs += @('-MaxTimedOutRatio', ([double]$mutationTarget.maxTimedOutRatio).ToString([System.Globalization.CultureInfo]::InvariantCulture))
        }
    }
    if ($RequireCleanRoom.IsPresent) { $mutArgs += '-RequireCleanRoom' }
    & pwsh @mutArgs
    if ($LASTEXITCODE -ne 0) {
        throw "T4_GATE_MUTATION_FAILED: mutation-gate failed with exit code $LASTEXITCODE"
    }

    # Gate 3: stateful-pbt
    if ($null -ne $pbtTarget) {
        $pbtScript = Resolve-SubGateScript 'run-stateful-pbt.ps1'
        if (-not (Test-Path -LiteralPath $pbtScript -PathType Leaf)) {
            throw "T4_GATE_RUNNER_MISSING: Missing stateful-pbt runner script: $pbtScript"
        }
        $pbtArgs = @(
            '-NoProfile', '-File', $pbtScript,
            '-SkipCompile',
            '-TestClass', ($pbtTarget.testClasses -join ','),
            '-Tries', ([string]$pbtTarget.minTrials),
            '-MaxSteps', ([string]$pbtTarget.stepsPerTrial)
        )
        & pwsh @pbtArgs
        if ($LASTEXITCODE -ne 0) {
            throw "T4_GATE_STATEFUL_PBT_FAILED: stateful-pbt failed with exit code $LASTEXITCODE"
        }
    }

    # Gate 4: dst-gate / quint-spec（两者同在时均执行；若宿主 run-dst-gate 支持 -SkipQuint 则传参防重复校验）
    if ($null -ne $dstTarget) {
        $dstScript = Resolve-SubGateScript 'run-dst-gate.ps1'
        if (-not (Test-Path -LiteralPath $dstScript -PathType Leaf)) {
            throw "T4_GATE_RUNNER_MISSING: Missing dst-gate runner script: $dstScript"
        }
        $dstArgs = @('-NoProfile', '-File', $dstScript, '-SkipCompile')
        if ($targetInfo.IsHostSpecPath) {
            $dstArgs += @('-Feature', $featureName)
        } else {
            if ($featureName -match '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
                $dstArgs += @('-Feature', $featureName)
            }
            $dstArgs += @('-ContractPath', $resolvedContractPath)
        }
        if ($RequireQuintCli.IsPresent) { $dstArgs += '-RequireCli' }
        if ($null -ne $quintSpec -and (Test-ScriptDeclaresParameter -ScriptFile $dstScript -ParamName 'SkipQuint')) {
            $dstArgs += '-SkipQuint'
        }
        & pwsh @dstArgs
        if ($LASTEXITCODE -ne 0) {
            throw "T4_GATE_DST_FAILED: dst-gate failed with exit code $LASTEXITCODE"
        }
    }
    if ($null -ne $quintSpec) {
        $quintScript = Resolve-SubGateScript 'check-quint-spec.ps1'
        if (-not (Test-Path -LiteralPath $quintScript -PathType Leaf)) {
            throw "T4_GATE_RUNNER_MISSING: Missing check-quint-spec runner script: $quintScript"
        }
        $qArgs = @('-NoProfile', '-File', $quintScript, '-ContractPath', $resolvedContractPath)
        if (Test-ScriptDeclaresParameter -ScriptFile $quintScript -ParamName 'HostRoot') {
            $qArgs += @('-HostRoot', $effectiveHostRoot)
        }
        if ($RequireQuintCli.IsPresent) { $qArgs += '-RequireCli' }
        & pwsh @qArgs
        if ($LASTEXITCODE -ne 0) {
            throw "T4_GATE_QUINT_FAILED: check-quint-spec failed for '$resolvedContractPath' with exit code $LASTEXITCODE"
        }
    }

    # Gate 5: exploit-gate
    if ($null -ne $exploitTarget) {
        $exploitScript = Resolve-SubGateScript 'run-exploit-gate.ps1'
        if (-not (Test-Path -LiteralPath $exploitScript -PathType Leaf)) {
            throw "T4_GATE_RUNNER_MISSING: Missing exploit-gate runner script: $exploitScript"
        }
        $expArgs = @('-NoProfile', '-File', $exploitScript, '-SkipCompile')
        if ($targetInfo.IsHostSpecPath) {
            $expArgs += @('-Feature', $featureName)
        } else {
            if ($featureName -match '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
                $expArgs += @('-Feature', $featureName)
            }
            $expArgs += @('-ContractPath', $resolvedContractPath)
        }
        & pwsh @expArgs
        if ($LASTEXITCODE -ne 0) {
            throw "T4_GATE_EXPLOIT_FAILED: exploit-gate failed with exit code $LASTEXITCODE"
        }
    }

    Write-Output ("T4_ZERO_BUG_GATE_PASS: feature={0} gates={1}" -f $featureName, ($plannedGates -join ','))
    exit 0
} finally {
    Pop-Location
}
