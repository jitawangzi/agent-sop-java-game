#Requires -Version 7.0
<#
.SYNOPSIS
    夜间万级种子持续模糊轰炸与失败种子自动归档编排器（S8 Nightly Continuous Fuzzing）。
.DESCRIPTION
    面向独立测试节点，按确定性基准种子派生多批次（默认总量 10,000+ 试验种子），
    依次驱动 stateful-pbt / dst-gate / exploit-gate 持续长周期模糊测试：
    1. 支持先重放已有失败回归种子库（-SeedCorpusPath），确保历史归档缺陷永不回潮；
    2. 按 -BatchSize 分片循环下发确定性 64 位种子，任意批次失败立即将失败种子、套件与摘要自动持久化归档至 -SeedCorpusPath；
    3. 严禁触碰生产环境（自动检查并拒绝 PRODUCTION / PRESSURE 运行环境变量）；
    4. 支持 -PlanOnly 静态规划与 -RunnerScript 注入，便于全自动脚本自测。
#>
[CmdletBinding()]
param(
    [ValidateSet('stateful-pbt', 'dst-gate', 'exploit-gate', 'all')]
    [string]$Suite = 'all',
    [string]$Project = '',
    [string]$StatefulTestClass = '',
    [string]$DstTestClass = '',
    [string]$ExploitTestClass = '',
    [long]$BaseSeed = 0L,
    [int]$TotalSeeds = 10000,
    [int]$BatchSize = 500,
    [int]$MaxSteps = 40,
    [string]$SeedCorpusPath = '',
    [string]$RunnerScript = '',
    [switch]$StopOnFirstFailure,
    [switch]$SkipCompile,
    [switch]$PlanOnly
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# Fail-Closed：夜间模糊轰炸严禁在生产或压测环境变量下启动
foreach ($envKey in @('SERVER_RUN_MODE', 'GAME_RUN_MODE', 'APP_RUN_MODE')) {
    $val = [System.Environment]::GetEnvironmentVariable($envKey)
    if (-not [string]::IsNullOrWhiteSpace($val) -and ($val.Trim() -imatch '^(PRODUCTION|PROD|PRESSURE)$')) {
        throw "NIGHTLY_FUZZ_MODE_FORBIDDEN: Refusing to run continuous fuzzing under $envKey='$val'"
    }
}

if ($TotalSeeds -lt 1) {
    throw "NIGHTLY_FUZZ_INVALID_TOTAL_SEEDS: -TotalSeeds must be >= 1, got '$TotalSeeds'"
}
if ($BatchSize -lt 1) {
    throw "NIGHTLY_FUZZ_INVALID_BATCH_SIZE: -BatchSize must be >= 1, got '$BatchSize'"
}
if ($MaxSteps -lt 1) {
    throw "NIGHTLY_FUZZ_INVALID_MAX_STEPS: -MaxSteps must be >= 1, got '$MaxSteps'"
}

$stackRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $stackRoot
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

$effectiveBaseSeed = if ($BaseSeed -ne 0L) {
    $BaseSeed
} else {
    [long]([DateTimeOffset]::UtcNow.ToString('yyyyMMddHH', [System.Globalization.CultureInfo]::InvariantCulture)) * 1000000L + 1L
}

$effectiveCorpusPath = if (-not [string]::IsNullOrWhiteSpace($SeedCorpusPath)) {
    [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($SeedCorpusPath))
} else {
    Join-Path $hostRoot '.ai-workspace/.runtime/nightly-fuzz-seed-corpus.json'
}

$effectiveRunner = if (-not [string]::IsNullOrWhiteSpace($RunnerScript)) {
    [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($RunnerScript))
} else {
    Join-Path $PSScriptRoot 'run-jvm-tests.ps1'
}

# 构建本次计划执行的测试套件清单
$targets = [System.Collections.Generic.List[pscustomobject]]::new()
if (($Suite -eq 'all' -or $Suite -eq 'stateful-pbt') -and -not [string]::IsNullOrWhiteSpace($StatefulTestClass)) {
    $targets.Add([pscustomobject]@{ Name = 'stateful-pbt'; TestClass = $StatefulTestClass.Trim() })
}
if (($Suite -eq 'all' -or $Suite -eq 'dst-gate') -and -not [string]::IsNullOrWhiteSpace($DstTestClass)) {
    $targets.Add([pscustomobject]@{ Name = 'dst-gate'; TestClass = $DstTestClass.Trim() })
}
if (($Suite -eq 'all' -or $Suite -eq 'exploit-gate') -and -not [string]::IsNullOrWhiteSpace($ExploitTestClass)) {
    $targets.Add([pscustomobject]@{ Name = 'exploit-gate'; TestClass = $ExploitTestClass.Trim() })
}

if ($targets.Count -eq 0) {
    throw "NIGHTLY_FUZZ_NO_TARGETS: Specify at least one target test class (-StatefulTestClass / -DstTestClass / -ExploitTestClass) matching -Suite '$Suite'"
}

$batchCount = [int][Math]::Ceiling($TotalSeeds / [double]$BatchSize)

function Read-SeedCorpus([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return [pscustomobject]@{
            schemaVersion = '1.0'
            updatedAtUtc  = ''
            seeds         = [System.Collections.Generic.List[object]]::new()
        }
    }
    $parsed = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)) -ErrorAction Stop
    $list = [System.Collections.Generic.List[object]]::new()
    if ($null -ne $parsed -and $null -ne $parsed.PSObject.Properties['seeds'] -and $null -ne $parsed.seeds) {
        foreach ($entry in @($parsed.seeds)) {
            $list.Add($entry)
        }
    }
    return [pscustomobject]@{
        schemaVersion = '1.0'
        updatedAtUtc  = [string]$parsed.updatedAtUtc
        seeds         = $list
    }
}

function Save-SeedCorpus([string]$Path, [pscustomobject]$Corpus) {
    $dir = Split-Path -Parent $Path
    if (-not [string]::IsNullOrWhiteSpace($dir) -and -not (Test-Path -LiteralPath $dir -PathType Container)) {
        [System.IO.Directory]::CreateDirectory($dir) | Out-Null
    }
    $payload = [ordered]@{
        schemaVersion = '1.0'
        updatedAtUtc  = [DateTimeOffset]::UtcNow.ToString('o')
        seeds         = @($Corpus.seeds)
    }
    $json = ($payload | ConvertTo-Json -Depth 6) -replace "`r`n", "`n"
    if (-not $json.EndsWith("`n")) { $json += "`n" }
    [IO.File]::WriteAllBytes($Path, $utf8NoBom.GetBytes($json))
}

function Add-FailureSeedToCorpus(
    [pscustomobject]$Corpus,
    [string]$SuiteName,
    [string]$TestClassName,
    [long]$FailedSeed,
    [string]$Summary,
    [int]$Tries = 1,
    [int]$RecordedMaxSteps = 40,
    [Nullable[long]]$ExactFailingTrialSeed = $null
) {
    $effectiveTries = if ($Tries -ge 1) { $Tries } else { 1 }
    foreach ($existing in $Corpus.seeds) {
        $sameSeed = ([string]$existing.suite -eq $SuiteName -and [string]$existing.testClass -eq $TestClassName -and [long]$existing.seed -eq $FailedSeed)
        if ($sameSeed) {
            if ($null -ne $ExactFailingTrialSeed -and ($null -eq $existing.PSObject.Properties['failingTrialSeed'] -or $null -eq $existing.failingTrialSeed)) {
                $existing | Add-Member -NotePropertyName 'failingTrialSeed' -NotePropertyValue ([long]$ExactFailingTrialSeed) -Force
            }
            if ($null -eq $existing.PSObject.Properties['tries'] -or [int]$existing.tries -lt $effectiveTries) {
                $existing | Add-Member -NotePropertyName 'tries' -NotePropertyValue $effectiveTries -Force
            }
            return
        }
    }
    $entry = [ordered]@{
        suite        = $SuiteName
        testClass    = $TestClassName
        seed         = $FailedSeed
        tries        = $effectiveTries
        maxSteps     = $RecordedMaxSteps
        recordedUtc  = [DateTimeOffset]::UtcNow.ToString('o')
        summary      = $Summary
    }
    if ($null -ne $ExactFailingTrialSeed) {
        $entry['failingTrialSeed'] = [long]$ExactFailingTrialSeed
    }
    $Corpus.seeds.Add($entry)
}

function Try-ExtractFailingTrialSeed([string]$OutputText) {
    if ([string]::IsNullOrWhiteSpace($OutputText)) { return $null }
    $m = [regex]::Match($OutputText, 'failingTrialSeed\s*=\s*(-?\d+)')
    if ($m.Success) {
        $parsed = 0L
        if ([long]::TryParse($m.Groups[1].Value, [ref]$parsed)) {
            return [Nullable[long]]$parsed
        }
    }
    return $null
}

$corpus = Read-SeedCorpus -Path $effectiveCorpusPath

if ($PlanOnly.IsPresent) {
    $suiteNames = ($targets | ForEach-Object { $_.Name }) -join ','
    Write-Output ("NIGHTLY_FUZZ_PLAN_READY: suites={0} baseSeed={1} totalSeeds={2} batches={3} archivedSeeds={4}" -f $suiteNames, $effectiveBaseSeed, $TotalSeeds, $batchCount, $corpus.seeds.Count)
    exit 0
}

if (-not (Test-Path -LiteralPath $effectiveRunner -PathType Leaf)) {
    throw "NIGHTLY_FUZZ_RUNNER_MISSING: Missing JVM test runner script: $effectiveRunner"
}

Push-Location $hostRoot
try {
    if (-not $SkipCompile.IsPresent) {
        Write-Host '[nightly-fuzz] 执行全工程编译...'
        & mvn -B '-DskipTests' compile
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }

    $failedBatches = [System.Collections.Generic.List[string]]::new()
    $executedBatches = 0

    # 1. 优先重放历史归档的失败种子，确保回归零复发（若已记录精确 failingTrialSeed 则单次重放；否则按归档批次 tries 完整重放防第 k>=2 次命中假绿）
    foreach ($archived in @($corpus.seeds)) {
        $archSuite = [string]$archived.suite
        $archClass = [string]$archived.testClass
        $archSeed = [long]$archived.seed
        if ($Suite -ne 'all' -and $archSuite -ne $Suite) { continue }

        $hasExactTrialSeed = ($null -ne $archived.PSObject.Properties['failingTrialSeed'] -and $null -ne $archived.failingTrialSeed)
        $replaySeed = if ($hasExactTrialSeed) { [long]$archived.failingTrialSeed } else { $archSeed }
        $replayTries = if ($hasExactTrialSeed) {
            1
        } elseif ($null -ne $archived.PSObject.Properties['tries'] -and $null -ne $archived.tries -and [int]$archived.tries -ge 1) {
            [int]$archived.tries
        } else {
            $BatchSize
        }
        $replayMaxSteps = if ($null -ne $archived.PSObject.Properties['maxSteps'] -and $null -ne $archived.maxSteps -and [int]$archived.maxSteps -ge 1) {
            [int]$archived.maxSteps
        } else {
            $MaxSteps
        }

        $replayExtra = if ($hasExactTrialSeed -or $replayTries -le 1) {
            @(
                "-Dstateful.pbt.seed=$replaySeed",
                "-Dpbt.seed=$replaySeed",
                "-Ddst.replay.seed=$replaySeed",
                "-Ddst.seed=$replaySeed",
                "-Dexploit.gate.seed=$replaySeed",
                "-Dstateful.pbt.tries=1",
                "-Dstateful.pbt.maxSteps=$replayMaxSteps"
            )
        } else {
            @(
                "-Dstateful.pbt.masterSeed=$replaySeed",
                "-Dpbt.masterSeed=$replaySeed",
                "-Ddst.baseSeed=$replaySeed",
                "-Ddst.defaultSeeds=$replayTries",
                "-Dexploit.gate.seed=$replaySeed",
                "-Dstateful.pbt.tries=$replayTries",
                "-Dstateful.pbt.maxSteps=$replayMaxSteps"
            )
        }
        $replayParams = @{ Test = $archClass; ExtraArgs = $replayExtra }
        if (-not [string]::IsNullOrWhiteSpace($Project)) { $replayParams['Project'] = $Project.Trim() }
        Write-Host "[nightly-fuzz] 重放归档种子: suite=$archSuite class=$archClass seed=$replaySeed tries=$replayTries exact=$hasExactTrialSeed"
        $global:LASTEXITCODE = 0
        $rc = 0
        try {
            & $effectiveRunner @replayParams
            $rc = if ($null -eq $LASTEXITCODE) { 0 } else { $LASTEXITCODE }
        } catch {
            Write-Host "[nightly-fuzz] 重放归档种子抛出异常: $($_.Exception.Message)"
            $rc = 1
        }
        $executedBatches++
        if ($rc -ne 0) {
            $failedBatches.Add("REPLAY:${archSuite}:${archClass}:seed=${replaySeed}")
            if ($StopOnFirstFailure.IsPresent) { break }
        }
    }

    # 2. 按批次推进新种子模糊轰炸，失败自动归档进回归种子库
    if (-not ($StopOnFirstFailure.IsPresent -and $failedBatches.Count -gt 0)) {
        for ($b = 0; $b -lt $batchCount; $b++) {
            $batchSeed = $effectiveBaseSeed + ([long]$b * [long]$BatchSize)
            $remaining = $TotalSeeds - ($b * $BatchSize)
            $triesForBatch = [Math]::Min($BatchSize, $remaining)

            foreach ($t in $targets) {
                $batchExtra = if ($triesForBatch -le 1) {
                    @(
                        "-Dstateful.pbt.seed=$batchSeed",
                        "-Dpbt.seed=$batchSeed",
                        "-Ddst.replay.seed=$batchSeed",
                        "-Ddst.seed=$batchSeed",
                        "-Dexploit.gate.seed=$batchSeed",
                        "-Dstateful.pbt.tries=1",
                        "-Dstateful.pbt.maxSteps=$MaxSteps"
                    )
                } else {
                    @(
                        "-Dstateful.pbt.masterSeed=$batchSeed",
                        "-Dpbt.masterSeed=$batchSeed",
                        "-Ddst.baseSeed=$batchSeed",
                        "-Ddst.defaultSeeds=$triesForBatch",
                        "-Dexploit.gate.seed=$batchSeed",
                        "-Dstateful.pbt.tries=$triesForBatch",
                        "-Dstateful.pbt.maxSteps=$MaxSteps"
                    )
                }
                $invokeParams = @{ Test = $t.TestClass; ExtraArgs = $batchExtra }
                if (-not [string]::IsNullOrWhiteSpace($Project)) { $invokeParams['Project'] = $Project.Trim() }

                Write-Host "[nightly-fuzz] 批次 $($b + 1)/$batchCount suite=$($t.Name) seed=$batchSeed tries=$triesForBatch"
                $global:LASTEXITCODE = 0
                $rc = 0
                $errDetail = ''
                $capturedOut = ''
                try {
                    $capturedOut = (& $effectiveRunner @invokeParams 2>&1 | Out-String)
                    if (-not [string]::IsNullOrWhiteSpace($capturedOut)) {
                        Write-Host $capturedOut.TrimEnd()
                    }
                    $rc = if ($null -eq $LASTEXITCODE) { 0 } else { $LASTEXITCODE }
                } catch {
                    $errDetail = $_.Exception.Message
                    $capturedOut = $errDetail
                    Write-Host "[nightly-fuzz] 批次执行抛出异常: $errDetail"
                    $rc = 1
                }
                $executedBatches++
                if ($rc -ne 0) {
                    $exactTrialSeed = Try-ExtractFailingTrialSeed -OutputText $capturedOut
                    $failedBatches.Add("BATCH:$($t.Name):$($t.TestClass):seed=$batchSeed")
                    $sum = if ([string]::IsNullOrWhiteSpace($errDetail)) { "exitCode=$rc batch=$($b + 1)/$batchCount tries=$triesForBatch" } else { "exitCode=$rc batch=$($b + 1)/$batchCount tries=$triesForBatch error=$errDetail" }
                    Add-FailureSeedToCorpus -Corpus $corpus -SuiteName $t.Name -TestClassName $t.TestClass -FailedSeed $batchSeed -Summary $sum -Tries $triesForBatch -RecordedMaxSteps $MaxSteps -ExactFailingTrialSeed $exactTrialSeed
                    Save-SeedCorpus -Path $effectiveCorpusPath -Corpus $corpus
                    if ($StopOnFirstFailure.IsPresent) { break }
                }
            }
            if ($StopOnFirstFailure.IsPresent -and $failedBatches.Count -gt 0) { break }
        }
    }

    if ($failedBatches.Count -gt 0) {
        throw ("NIGHTLY_FUZZ_FAILED: failures={0} archivedCorpus={1} details={2}" -f $failedBatches.Count, $effectiveCorpusPath, ($failedBatches -join '; '))
    }

    Write-Output ("NIGHTLY_FUZZ_PASS: batches={0} totalSeeds={1} baseSeed={2} archivedSeeds={3}" -f $executedBatches, $TotalSeeds, $effectiveBaseSeed, $corpus.seeds.Count)
    exit 0
} finally {
    Pop-Location
}
