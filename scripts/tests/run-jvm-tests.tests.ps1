#requires -Version 7.0
<#
.SYNOPSIS
    agent-sop-java-game 全仓自动化自测套件。
.DESCRIPTION
    覆盖以下验证维度：
    1. 全仓零宿主私有符号泄漏、全仓 .ps1/.json/.md 零 UTF-8 BOM 与 LF 换行、禁用命令与 PS AST 语法校验；
    2. stack.json 元数据与 stack-policy.json Schema 校验（存在 L1 agent-sop 时直连 project-policy.schema.json）；
    3. jvm-test-evidence.ps1 防假绿校验（零执行、过期报告、跳过用例、失败、ExpectedTestsFile 与拼错选择器）；
    4. run-jvm-tests.ps1 单模块 Maven、多模块嵌套 Maven（破除 <skipTests>true</skipTests>）、拼错 -Test 与 Gradle 场景；
    5. doctor-stack.ps1 对 JDK 版本匹配/不匹配、无效 JAVA_HOME 与 Maven/Gradle 探测行为；
    6. init-host.ps1 在 Team/Solo 模式下的骨架生成、幂等性、.gitignore、Schema 校验及与 L1 check-workspace-base.ps1 联动通过。
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$scriptsDir = Join-Path $repoRoot 'scripts'
$evidenceScript = Join-Path $scriptsDir 'jvm-test-evidence.ps1'
$runnerScript = Join-Path $scriptsDir 'run-jvm-tests.ps1'
$doctorScript = Join-Path $scriptsDir 'doctor-stack.ps1'
$initHostScript = Join-Path $scriptsDir 'init-host.ps1'
$stackPolicyPath = Join-Path $repoRoot 'stack-policy.json'
$stackJsonPath = Join-Path $repoRoot 'stack.json'

. $evidenceScript

$script:Passed = 0
$script:Failed = 0
$script:FailureMessages = [System.Collections.Generic.List[string]]::new()

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Name,
        [string]$Detail = ''
    )
    if ($Condition) {
        $script:Passed++
        Write-Output "[PASS] $Name"
    } else {
        $script:Failed++
        $msg = if ([string]::IsNullOrWhiteSpace($Detail)) { $Name } else { "$Name :: $Detail" }
        $script:FailureMessages.Add($msg)
        Write-Output "[FAIL] $msg"
    }
}

function Assert-ThrowsCode {
    param(
        [scriptblock]$Action,
        [string]$ExpectedCode,
        [string]$Name
    )
    $caught = $null
    try {
        $null = & $Action
    } catch {
        $caught = $_.Exception.Message
    }
    Assert-True ($null -ne $caught -and $caught.Contains($ExpectedCode)) $Name "expected='$ExpectedCode', actual='$caught'"
}

function Invoke-PwshScript {
    param(
        [string]$ScriptPath,
        [string[]]$Arguments = @(),
        [hashtable]$EnvOverrides = @{}
    )
    $savedEnv = @{}
    foreach ($k in $EnvOverrides.Keys) {
        $savedEnv[$k] = [System.Environment]::GetEnvironmentVariable($k)
        [System.Environment]::SetEnvironmentVariable($k, $EnvOverrides[$k])
    }
    try {
        $pwshExe = (Get-Process -Id $PID).Path
        $out = (& $pwshExe -NoProfile -File $ScriptPath @Arguments 2>&1) | Out-String
        $code = $LASTEXITCODE
        if ($null -eq $code) { $code = 0 }
        return [pscustomobject]@{
            ExitCode = $code
            Output   = $out
        }
    } finally {
        foreach ($k in $savedEnv.Keys) {
            [System.Environment]::SetEnvironmentVariable($k, $savedEnv[$k])
        }
    }
}

function Find-L1SopRoot {
    $candidates = [System.Collections.Generic.List[string]]::new()
    if (-not [string]::IsNullOrWhiteSpace($env:AI_SOP_L1_ROOT)) {
        $candidates.Add($env:AI_SOP_L1_ROOT)
    }
    $candidates.Add((Join-Path (Split-Path -Parent $repoRoot) 'agent-sop'))
    $candidates.Add((Join-Path (Split-Path -Parent $repoRoot) '.ai-sop'))
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $c 'schemas/project-policy.schema.json') -PathType Leaf) {
            return [System.IO.Path]::GetFullPath($c)
        }
    }
    return $null
}

$l1SopRoot = Find-L1SopRoot
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('agent-sop-java-game-tests-' + [guid]::NewGuid().ToString('N'))
[System.IO.Directory]::CreateDirectory($tempRoot) | Out-Null

try {
    # =========================================================================
    # 1. 全仓卫生、零宿主私有符号泄漏、编码、禁用命令与 PS AST 校验
    # =========================================================================
    $requiredRepoFiles = @(
        'README.md',
        '.gitignore',
        'stack.json',
        'stack-policy.json',
        'rules/coding-style-base.md',
        'rules/architecture-principles.md',
        'rules/defect-catalog.md',
        'skills/dual-track-acceptance/SKILL.md',
        'skills/spec-grill/SKILL.md',
        'skills/game-proof-carrying-audit/SKILL.md',
        'skills/exploit-red-teamer/SKILL.md',
        'skills/clean-room-test-generator/SKILL.md',
        'skills/stateful-pbt-tester/SKILL.md',
        'scripts/jvm-test-evidence.ps1',
        'scripts/run-jvm-tests.ps1',
        'scripts/doctor-stack.ps1',
        'scripts/init-host.ps1',
        'scripts/check-design-contract.ps1',
        'scripts/check-quint-spec.ps1',
        'scripts/run-exploit-gate.ps1',
        'scripts/run-t4-zero-bug-gate.ps1',
        'scripts/run-nightly-fuzzing.ps1',
        'templates/design-contract-starter.md',
        'templates/audit-evidence-card.template.json',
        'templates/host-semantics.template.json'
    )
    foreach ($rel in $requiredRepoFiles) {
        Assert-True (Test-Path -LiteralPath (Join-Path $repoRoot $rel) -PathType Leaf) "Repo asset exists: $rel"
    }

    # 通过运行时拼接构造黑名单，确保测试脚本正文自身零字面命中。
    $forbiddenTokens = @(
        ('cn' + '.' + 'game'),
        ('com' + '.' + 'joyfort'),
        ('Player' + 'Helper'),
        ('Db' + 'Entity'),
        ('Pb' + 'Protocol'),
        ('TagManager' + 'Test'),
        ('InProcess' + 'AcceptanceKit'),
        ('ModuleAcceptance' + 'Engine'),
        ('gm-' + 'console'),
        ('180' + '80'),
        ('dual-agent' + '-studio'),
        ('Player' + 'AllInfo'),
        ('Player' + 'LoginResponse'),
        ('Async' + 'Utils')
    )
    $forbiddenWordTokens = @(
        ('Lock' + 'Util')
    )

    $allRepoFiles = @(Get-ChildItem -LiteralPath $repoRoot -Recurse -File -Force |
        Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' -and $_.FullName -notmatch '[\\/]zero-bug-game-kit[\\/]target[\\/]' })

    $leakHits = [System.Collections.Generic.List[string]]::new()
    $bomHits = [System.Collections.Generic.List[string]]::new()
    $crlfHits = [System.Collections.Generic.List[string]]::new()
    $startProcessHits = [System.Collections.Generic.List[string]]::new()
    $astErrors = [System.Collections.Generic.List[string]]::new()
    $forbiddenCmd = 'Start-' + 'Process'

    foreach ($file in $allRepoFiles) {
        $rel = [System.IO.Path]::GetRelativePath($repoRoot, $file.FullName).Replace('\', '/')
        $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
        $text = [System.Text.Encoding]::UTF8.GetString($bytes)

        foreach ($tok in $forbiddenTokens) {
            if ($text.IndexOf($tok, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $leakHits.Add("$rel -> $tok")
            }
        }
        foreach ($wtok in $forbiddenWordTokens) {
            if ($text -cmatch ('(?<![A-Za-z0-9_])' + [regex]::Escape($wtok) + '(?![A-Za-z0-9_])')) {
                $leakHits.Add("$rel -> $wtok")
            }
        }

        if ($file.Extension -in @('.ps1', '.json', '.md') -or $file.Name -eq '.gitignore') {
            if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
                $bomHits.Add($rel)
            }
            if ($text.Contains("`r`n")) {
                $crlfHits.Add($rel)
            }
        }

        if ($file.Extension -eq '.ps1') {
            if ($text.IndexOf($forbiddenCmd, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $startProcessHits.Add($rel)
            }
            $tokens = $null
            $parseErrors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$parseErrors)
            if ($parseErrors -and $parseErrors.Count -gt 0) {
                $astErrors.Add("$rel`: $($parseErrors[0].Message)")
            }
        }
    }

    Assert-True ($leakHits.Count -eq 0) 'Zero host-private symbol leaks across entire repo' ($leakHits -join '; ')
    Assert-True ($bomHits.Count -eq 0) 'Zero UTF-8 BOM across .ps1/.json/.md/.gitignore files' ($bomHits -join '; ')
    Assert-True ($crlfHits.Count -eq 0) 'LF-only line endings across .ps1/.json/.md/.gitignore files' ($crlfHits -join '; ')
    Assert-True ($startProcessHits.Count -eq 0) 'Zero forbidden process launcher calls in .ps1 files' ($startProcessHits -join '; ')
    Assert-True ($astErrors.Count -eq 0) 'PowerShell AST parses cleanly for all .ps1 files' ($astErrors -join '; ')

    # =========================================================================
    # 2. stack.json & stack-policy.json 契约与 Schema 校验
    # =========================================================================
    $stackMeta = [System.IO.File]::ReadAllText($stackJsonPath) | ConvertFrom-Json
    Assert-True ($stackMeta.name -eq 'agent-sop-java-game' -and $stackMeta.schemaVersion -eq '1.0' -and $stackMeta.targetStack -eq 'java-game-server') 'stack.json declares required identity fields'
    Assert-True (@($stackMeta.requiredSopFeatures).Count -gt 0) 'stack.json declares requiredSopFeatures'

    $stackPolicyRaw = [System.IO.File]::ReadAllText($stackPolicyPath)
    $stackPolicyObj = $stackPolicyRaw | ConvertFrom-Json
    Assert-True ($stackPolicyObj.schemaVersion -eq '1.0' -and @($stackPolicyObj.productionPatterns).Count -ge 4) 'stack-policy.json has valid schemaVersion and productionPatterns'

    $expectedReqCtx = @('README.md', 'project-summary.md', 'coding-style.md', 'business-logic-pattern.md', 'project-tooling.md')
    $actualReqCtx = @($stackPolicyObj.requiredContextFiles)
    $ctxMatch = ($actualReqCtx.Count -eq $expectedReqCtx.Count) -and ((Compare-Object $expectedReqCtx $actualReqCtx).Count -eq 0)
    Assert-True $ctxMatch 'stack-policy.json requiredContextFiles matches contract' ("actual=$($actualReqCtx -join ',')")

    $regexErrors = [System.Collections.Generic.List[string]]::new()
    foreach ($p in @($stackPolicyObj.productionPatterns)) {
        try { [void][regex]::new($p) } catch { $regexErrors.Add($p) }
    }
    foreach ($cat in @('statePersistenceMutation', 'typeExtension', 'publicRouting', 'compatConcurrency', 'structuralConfig')) {
        foreach ($p in @($stackPolicyObj.riskPatterns.$cat)) {
            try { [void][regex]::new($p) } catch { $regexErrors.Add("$cat`:$p") }
        }
    }
    foreach ($c in @($stackPolicyObj.riskPatterns.custom)) {
        try { [void][regex]::new($c.pattern) } catch { $regexErrors.Add("custom:$($c.trigger)") }
    }
    Assert-True ($regexErrors.Count -eq 0) 'All regex patterns in stack-policy.json compile cleanly' ($regexErrors -join '; ')

    $cfgTableRule = @($stackPolicyObj.riskPatterns.custom | Where-Object { $_.trigger -eq 'GAME_CONFIG_TABLE_CHANGE' })[0]
    $falsePositiveSamples = @('+ private RestTemplate restTemplate;', '+ private JdbcTemplate jdbcTemplate;', '+ private RedisTemplate<String, String> redisTemplate;', '+ SecurityConfig cfg = getSecurityConfig();')
    $cfgFpHit = $false
    foreach ($sample in $falsePositiveSamples) {
        if ([regex]::IsMatch($sample, $cfgTableRule.pattern)) { $cfgFpHit = $true }
    }
    Assert-True (-not $cfgFpHit) 'GAME_CONFIG_TABLE_CHANGE does not falsely match RestTemplate/JdbcTemplate/RedisTemplate/SecurityConfig'
    Assert-True (-not [regex]::IsMatch('+++ b/game/gamedata/shop_table.csv', $cfgTableRule.pattern)) 'GAME_CONFIG_TABLE_CHANGE must not falsely match +++ b/ diff headers'
    Assert-True ([regex]::IsMatch('+ ShopConfigManager.reload();', $cfgTableRule.pattern)) 'GAME_CONFIG_TABLE_CHANGE matches explicit game config manager'
    Assert-True ([regex]::IsMatch('+ ItemTableLoader.loadAll();', $cfgTableRule.pattern)) 'GAME_CONFIG_TABLE_CHANGE matches game table loader code'

    $currencyRule = @($stackPolicyObj.riskPatterns.custom | Where-Object { $_.trigger -eq 'GAME_CURRENCY_MUTATION' })[0]
    Assert-True ([regex]::IsMatch('+ player.addGold(100);', $currencyRule.pattern)) 'GAME_CURRENCY_MUTATION matches verb-first Java currency mutation'
    Assert-True ([regex]::IsMatch('+ wallet.deductDiamond(50);', $currencyRule.pattern)) 'GAME_CURRENCY_MUTATION matches verb-first deductDiamond'
    Assert-True ([regex]::IsMatch('+ goldAdd(100);', $currencyRule.pattern)) 'GAME_CURRENCY_MUTATION still matches noun-first goldAdd'
    Assert-True (-not [regex]::IsMatch('+++ b/src/main/java/GoldAddService.java', $currencyRule.pattern)) 'GAME_CURRENCY_MUTATION must not match +++ b/ diff header'

    $statePat0 = $stackPolicyObj.riskPatterns.statePersistenceMutation[0]
    Assert-True (-not [regex]::IsMatch('+ String s = player.getName().substring(0, 3);', $statePat0)) 'statePersistenceMutation must not falsely match substring'
    Assert-True (-not [regex]::IsMatch('+ List<String> l = player.getItems().subList(0, 1);', $statePat0)) 'statePersistenceMutation must not falsely match subList'
    Assert-True ([regex]::IsMatch('+ player.subtractGold(10);', $statePat0)) 'statePersistenceMutation matches subtractGold'

    $typeExtPatterns = @($stackPolicyObj.riskPatterns.typeExtension)
    $trivialSwitchHit = $false
    foreach ($tp in $typeExtPatterns) {
        if ([regex]::IsMatch('+ switch (dayIndex) { case MONDAY: break; }', $tp)) { $trivialSwitchHit = $true }
    }
    Assert-True (-not $trivialSwitchHit) 'typeExtension does not falsely match ordinary switch/case'
    Assert-True ([regex]::IsMatch('+ switch (rewardType) {', $typeExtPatterns[0])) 'typeExtension matches business type dispatch switch'

    if ($null -ne $l1SopRoot) {
        $policySchema = Join-Path $l1SopRoot 'schemas/project-policy.schema.json'
        $schemaErr = $null
        $schemaOk = $stackPolicyRaw | Test-Json -SchemaFile $policySchema -ErrorAction SilentlyContinue -ErrorVariable schemaErr
        Assert-True ([bool]$schemaOk) 'stack-policy.json passes L1 project-policy.schema.json' (($schemaErr | Out-String).Trim())
    }

    # 校验双轨验收 Skill 包含 acceptance-target 契约块
    $skillText = [System.IO.File]::ReadAllText((Join-Path $repoRoot 'skills/dual-track-acceptance/SKILL.md'))
    Assert-True ($skillText.Contains('<!-- acceptance-target:')) 'dual-track-acceptance SKILL.md defines acceptance-target block'
    Assert-True ($skillText.Contains('SPEC_CODE_MISMATCH') -and $skillText.Contains('DOC_DRIFT_WARNING') -and $skillText.Contains('LEGACY_CODE_INFERRED')) 'dual-track-acceptance SKILL.md defines 3-tier conflict arbitration'

    # =========================================================================
    # 3. jvm-test-evidence.ps1 防假绿核验单元测试
    # =========================================================================
    $evFixture = Join-Path $tempRoot 'evidence-fixtures'
    [System.IO.Directory]::CreateDirectory($evFixture) | Out-Null

    function Write-XmlFixture {
        param([string]$Body)
        $p = Join-Path $evFixture ('TEST-' + [guid]::NewGuid().ToString('N') + '.xml')
        [System.IO.File]::WriteAllBytes($p, $utf8NoBom.GetBytes($Body))
        return Get-Item -LiteralPath $p
    }

    $goodXml = Write-XmlFixture '<testsuite tests="2" skipped="0" failures="0" errors="0"><testcase classname="example.Target" name="required"/><testcase classname="example.Target" name="other"/></testsuite>'
    $otherXml = Write-XmlFixture '<testsuite tests="1" skipped="0" failures="0" errors="0"><testcase classname="example.Other" name="passes"/></testsuite>'
    $gradleMethodXml = Write-XmlFixture '<testsuite tests="1" skipped="0" failures="0" errors="0"><testcase classname="example.GradleTarget" name="verifyFlow()"/></testsuite>'

    $evRes = Assert-JvmTestEvidence -ReportFiles @($goodXml) -ExpectedTests @('example.Target', 'example.Target#required')
    Assert-True ($evRes.Executed -eq 2 -and $evRes.Expected -eq 2) 'jvm-test-evidence accepts valid class and method expectations'

    $evGradle = Assert-JvmTestEvidence -ReportFiles @($gradleMethodXml) -ExpectedTests @('example.GradleTarget#verifyFlow') -RequestedTestSelector 'example.GradleTarget#verifyFlow'
    Assert-True ($evGradle.Executed -eq 1) 'jvm-test-evidence matches Gradle JUnit 5 method() naming'

    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($otherXml) -ExpectedTests @('example.Target') } 'JAVA_EXPECTED_TEST_MISSING' 'jvm-test-evidence rejects missing expected class'
    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($goodXml) -ExpectedTests @('example.Target#missing') } 'JAVA_EXPECTED_TEST_MISSING' 'jvm-test-evidence rejects missing expected method'
    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($goodXml) -ExpectedTests @('example.Target#Required') } 'JAVA_EXPECTED_TEST_MISSING' 'jvm-test-evidence enforces case-sensitive method matching'

    $skippedXml = Write-XmlFixture '<testsuite tests="2" skipped="1" failures="0" errors="0"><testcase classname="example.Target" name="required"><skipped/></testcase><testcase classname="example.Target" name="other"/></testsuite>'
    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($skippedXml) -ExpectedTests @('example.Target#required') } 'JAVA_EXPECTED_TEST_SKIPPED' 'jvm-test-evidence rejects skipped expected method'
    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($skippedXml) -ExpectedTests @('example.Target') } 'JAVA_EXPECTED_TEST_SKIPPED' 'jvm-test-evidence rejects partially skipped class-level expected target (D5-HIGH-04)'
    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($skippedXml) -RequestedTestSelector 'example.Target' } 'JAVA_TESTS_SKIPPED' 'jvm-test-evidence rejects partially skipped class-level -Test selector (D5-HIGH-04)'
    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($skippedXml) -RequestedTestSelector '*Target' } 'JAVA_TESTS_SKIPPED' 'jvm-test-evidence rejects partially skipped wildcard -Test selector (D5-MED-03)'
    $evExclMethod = Assert-JvmTestEvidence -ReportFiles @($goodXml) -RequestedTestSelector 'example.Target#other+!required'
    Assert-True ($evExclMethod.Executed -eq 2) 'jvm-test-evidence accepts Surefire method-exclusion syntax Class#m1+!m2 (D5-MED-03)'

    $allSkippedXml = Write-XmlFixture '<testsuite tests="1" skipped="1" failures="0" errors="0"><testcase classname="example.Target" name="required"><skipped/></testcase></testsuite>'
    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($allSkippedXml, $otherXml) -ExpectedTests @('example.Target') } 'JAVA_EXPECTED_TEST_SKIPPED' 'jvm-test-evidence rejects all-skipped expected class'
    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($allSkippedXml) } 'JAVA_TESTS_NOT_EXECUTED' 'jvm-test-evidence rejects zero non-skipped executed tests'

    $failedXml = Write-XmlFixture '<testsuite tests="1" skipped="0" failures="1" errors="0"><testcase classname="example.Target" name="required"><failure message="boom"/></testcase></testsuite>'
    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($failedXml) } 'JAVA_TESTS_FAILED' 'jvm-test-evidence rejects test failures'

    $suiteErrXml = Write-XmlFixture '<testsuite tests="1" skipped="0" failures="0" errors="1"><testcase classname="example.Target" name="required"/></testsuite>'
    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($suiteErrXml) } 'JAVA_TESTS_FAILED' 'jvm-test-evidence rejects suite-level errors'

    $beforeMap = @{ $goodXml.FullName = $goodXml.LastWriteTimeUtc.Ticks }
    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($goodXml) -Before $beforeMap } 'JAVA_TESTS_NOT_EXECUTED' 'jvm-test-evidence rejects stale unrefreshed report'
    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($goodXml, $otherXml) -Before $beforeMap -ExpectedTests @('example.Target#required') } 'JAVA_EXPECTED_TEST_MISSING' 'jvm-test-evidence ignores stale report when another report is fresh'
    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @() } 'JAVA_TESTS_NOT_EXECUTED' 'jvm-test-evidence rejects empty report collection'

    $zeroCaseXml = Write-XmlFixture '<testsuite tests="0" skipped="0" failures="0" errors="0"/>'
    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($zeroCaseXml) } 'JAVA_TESTS_NOT_EXECUTED' 'jvm-test-evidence rejects testsuite with zero testcases'

    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($goodXml) -RequestedTestSelector 'NonExistentTest' } 'JAVA_TESTS_NOT_EXECUTED' 'jvm-test-evidence rejects typo -Test selector with 0 matches'

    $paramXml = Write-XmlFixture '<testsuite tests="2" skipped="0" failures="0" errors="0"><testcase classname="example.Target$Nested" name="required(String)[1]"/><testcase classname="example.Target$Nested" name="required(String)[2]"/></testsuite>'
    $evParam = Assert-JvmTestEvidence -ReportFiles @($paramXml) -ExpectedTests @('example.Target$Nested#required')
    Assert-True ($evParam.Executed -eq 2) 'jvm-test-evidence supports JUnit 5 parameterized tests'

    $partialSkipParam = Write-XmlFixture '<testsuite tests="2" skipped="1" failures="0" errors="0"><testcase classname="example.Target" name="required(String)[1]"/><testcase classname="example.Target" name="required(String)[2]"><skipped/></testcase></testsuite>'
    Assert-ThrowsCode { Assert-JvmTestEvidence -ReportFiles @($partialSkipParam) -ExpectedTests @('example.Target#required') } 'JAVA_EXPECTED_TEST_SKIPPED' 'jvm-test-evidence rejects partially skipped parameterized method'

    $manifestFile = Join-Path $evFixture 'expected.json'
    [System.IO.File]::WriteAllBytes($manifestFile, $utf8NoBom.GetBytes('["example.Target$Nested#required","example.Target"]'))
    Assert-True ((@(Read-ExpectedJvmTests -Path $manifestFile).Count) -eq 2) 'Read-ExpectedJvmTests parses valid manifest'
    Assert-True ((@(Read-ExpectedJvmTests -Path '').Count) -eq 0) 'Read-ExpectedJvmTests returns empty for empty path'
    foreach ($badJson in @('[]', '{}', '[1]', '["example.Target "]', '["example.Target#"]', 'not-json')) {
        [System.IO.File]::WriteAllBytes($manifestFile, $utf8NoBom.GetBytes($badJson))
        Assert-ThrowsCode { Read-ExpectedJvmTests -Path $manifestFile } 'JAVA_EXPECTATIONS_INVALID' "Read-ExpectedJvmTests rejects invalid payload: $badJson"
    }

    # =========================================================================
    # 4. run-jvm-tests.ps1 单模块 Maven / 多模块嵌套 Maven / 拼错 -Test / Gradle 测试
    # =========================================================================
    # 4a. 单模块 Maven（含 <skipTests>true</skipTests>）
    $singleMavenDir = Join-Path $tempRoot 'maven-single'
    [System.IO.Directory]::CreateDirectory($singleMavenDir) | Out-Null
    $singlePom = @'
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <groupId>org.example</groupId>
  <artifactId>single-game</artifactId>
  <version>1.0.0</version>
  <properties>
    <skipTests>true</skipTests>
    <java.version>21</java.version>
  </properties>
</project>
'@
    [System.IO.File]::WriteAllBytes((Join-Path $singleMavenDir 'pom.xml'), $utf8NoBom.GetBytes($singlePom))

    $mockMvnScript = Join-Path $tempRoot 'mock-mvn.ps1'
    $mockMvnBody = @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
$argsLog = Join-Path (Get-Location).Path 'mvn-args.log'
[System.IO.File]::WriteAllText($argsLog, ($Rest -join "`n"))
$joined = $Rest -join ' '
if ($joined -match '-Dtest=NonExistentTest') {
    Write-Output 'BUILD SUCCESS (0 tests matched)'
    exit 0
}
if ($joined -match '-DmockMode=stale') {
    Write-Output 'BUILD SUCCESS (did not refresh report)'
    exit 0
}
$targetMod = ''
for ($i = 0; $i -lt $Rest.Count; $i++) {
    if ($Rest[$i] -eq '-pl' -and ($i + 1) -lt $Rest.Count) {
        $targetMod = $Rest[$i + 1]
    }
}
$reportDir = if ([string]::IsNullOrWhiteSpace($targetMod)) {
    Join-Path (Get-Location).Path 'target/surefire-reports'
} else {
    Join-Path (Get-Location).Path "$targetMod/target/surefire-reports"
}
[System.IO.Directory]::CreateDirectory($reportDir) | Out-Null
$cls = if ([string]::IsNullOrWhiteSpace($targetMod)) { 'org.example.SingleGameTest' } else { 'org.example.NestedGameTest' }
$xml = "<testsuite tests=`"1`" skipped=`"0`" failures=`"0`" errors=`"0`"><testcase classname=`"$cls`" name=`"verifyMainFlow`"/></testsuite>"
$xmlPath = Join-Path $reportDir "TEST-$cls.xml"
[System.IO.File]::WriteAllText($xmlPath, $xml)
Write-Output 'BUILD SUCCESS'
exit 0
'@
    [System.IO.File]::WriteAllBytes($mockMvnScript, $utf8NoBom.GetBytes($mockMvnBody))

    $mockMvnWrapper = if ([System.OperatingSystem]::IsWindows()) {
        $w = Join-Path $tempRoot 'mock-mvn.cmd'
        $pwshPath = (Get-Process -Id $PID).Path
        [System.IO.File]::WriteAllText($w, "@echo off`r`n`"$pwshPath`" -NoProfile -File `"$mockMvnScript`" %*`r`n")
        $w
    } else {
        $w = Join-Path $tempRoot 'mock-mvn.sh'
        [System.IO.File]::WriteAllBytes($w, $utf8NoBom.GetBytes("#!/usr/bin/env sh`npwsh -NoProfile -File `"$mockMvnScript`" `"`$@`"`n"))
        & chmod +x $w
        $w
    }

    $rSingle = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $singleMavenDir, '-MavenExecutable', $mockMvnWrapper)
    Assert-True ($rSingle.ExitCode -eq 0 -and $rSingle.Output -match 'JVM_TESTS_PASS: tool=maven executed=1') 'run-jvm-tests passes on single-module Maven' $rSingle.Output
    $singleArgsLog = [System.IO.File]::ReadAllText((Join-Path $singleMavenDir 'mvn-args.log'))
    Assert-True ($singleArgsLog -match '-DskipTests=false' -and $singleArgsLog -match '-Dmaven\.test\.skip=false') 'run-jvm-tests forces -DskipTests=false and -Dmaven.test.skip=false' $singleArgsLog
    Assert-True ($singleArgsLog -match 'org\.apache\.maven\.plugins:maven-surefire-plugin:3\.5\.2:test') 'run-jvm-tests falls back to Surefire 3.5.2 when POM omits surefire plugin' $singleArgsLog

    $rSurefireOverride = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $singleMavenDir, '-MavenExecutable', $mockMvnWrapper, '-SurefireVersion', '3.5.3')
    $overrideArgsLog = [System.IO.File]::ReadAllText((Join-Path $singleMavenDir 'mvn-args.log'))
    Assert-True ($rSurefireOverride.ExitCode -eq 0 -and $overrideArgsLog -match 'maven-surefire-plugin:3\.5\.3:test') 'run-jvm-tests supports -SurefireVersion override' $overrideArgsLog

    # 4a-2. 宿主 POM 已显式锁定 maven-surefire-plugin 时默认继承 surefire:test，且支持自动探测 mvnw
    $pomManagedMavenDir = Join-Path $tempRoot 'maven-pom-managed'
    [System.IO.Directory]::CreateDirectory($pomManagedMavenDir) | Out-Null
    $pomManagedXml = @'
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <groupId>org.example</groupId>
  <artifactId>managed-surefire-game</artifactId>
  <build>
    <plugins>
      <plugin>
        <groupId>org.apache.maven.plugins</groupId>
        <artifactId>maven-surefire-plugin</artifactId>
        <version>3.2.5</version>
      </plugin>
    </plugins>
  </build>
</project>
'@
    [System.IO.File]::WriteAllBytes((Join-Path $pomManagedMavenDir 'pom.xml'), $utf8NoBom.GetBytes($pomManagedXml))
    if ([System.OperatingSystem]::IsWindows()) {
        $pwshPath = (Get-Process -Id $PID).Path
        [System.IO.File]::WriteAllText((Join-Path $pomManagedMavenDir 'mvnw.cmd'), "@echo off`r`n`"$pwshPath`" -NoProfile -File `"$mockMvnScript`" %*`r`n")
    } else {
        $mw = Join-Path $pomManagedMavenDir 'mvnw'
        [System.IO.File]::WriteAllBytes($mw, $utf8NoBom.GetBytes("#!/usr/bin/env sh`npwsh -NoProfile -File `"$mockMvnScript`" `"`$@`"`n"))
        & chmod +x $mw
    }
    $rPomManaged = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $pomManagedMavenDir)
    $pomManagedArgsLog = [System.IO.File]::ReadAllText((Join-Path $pomManagedMavenDir 'mvn-args.log'))
    Assert-True ($rPomManaged.ExitCode -eq 0 -and $rPomManaged.Output -match 'surefire=pom-managed') 'run-jvm-tests auto-detects mvnw and inherits POM-managed surefire:test' $rPomManaged.Output
    Assert-True ($pomManagedArgsLog -match '(?m)^surefire:test$' -and $pomManagedArgsLog -notmatch '3\.5\.2') 'POM-managed Maven invokes surefire:test without hardcoding 3.5.2' $pomManagedArgsLog

    $rStale = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $singleMavenDir, '-MavenExecutable', $mockMvnWrapper, '-ExtraArgs', '-DmockMode=stale')
    Assert-True ($rStale.ExitCode -ne 0 -and $rStale.Output -match 'JAVA_TESTS_NOT_EXECUTED') 'run-jvm-tests fails on stale unrefreshed XML report' $rStale.Output

    $rTypo = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $singleMavenDir, '-MavenExecutable', $mockMvnWrapper, '-Test', 'NonExistentTest')
    Assert-True ($rTypo.ExitCode -ne 0 -and $rTypo.Output -match 'JAVA_TESTS_NOT_EXECUTED') 'run-jvm-tests fails on typo -Test NonExistentTest' $rTypo.Output

    # 4b. 多模块嵌套 Maven reactor（含 <skipTests>true</skipTests>）
    $multiMavenDir = Join-Path $tempRoot 'maven-multi'
    [System.IO.Directory]::CreateDirectory((Join-Path $multiMavenDir 'services/game')) | Out-Null
    $rootMultiPom = @'
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <groupId>org.example</groupId>
  <artifactId>multi-game-parent</artifactId>
  <packaging>pom</packaging>
  <properties>
    <skipTests>true</skipTests>
  </properties>
  <modules>
    <module>services</module>
  </modules>
</project>
'@
    $midPom = @'
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <artifactId>services</artifactId>
  <packaging>pom</packaging>
  <modules>
    <module>game</module>
  </modules>
</project>
'@
    $leafPom = @'
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <artifactId>game</artifactId>
</project>
'@
    [System.IO.File]::WriteAllBytes((Join-Path $multiMavenDir 'pom.xml'), $utf8NoBom.GetBytes($rootMultiPom))
    [System.IO.File]::WriteAllBytes((Join-Path $multiMavenDir 'services/pom.xml'), $utf8NoBom.GetBytes($midPom))
    [System.IO.File]::WriteAllBytes((Join-Path $multiMavenDir 'services/game/pom.xml'), $utf8NoBom.GetBytes($leafPom))

    $multiExpected = Join-Path $multiMavenDir 'expected-nested.json'
    [System.IO.File]::WriteAllBytes($multiExpected, $utf8NoBom.GetBytes('["org.example.NestedGameTest#verifyMainFlow"]'))

    $rMulti = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $multiMavenDir, '-Project', 'services/game', '-Test', 'NestedGameTest', '-ExpectedTestsFile', $multiExpected, '-MavenExecutable', $mockMvnWrapper)
    $multiArgsLog = [System.IO.File]::ReadAllText((Join-Path $multiMavenDir 'mvn-args.log'))
    Assert-True ($rMulti.ExitCode -eq 0 -and $rMulti.Output -match 'JVM_TESTS_PASS: tool=maven executed=1') 'run-jvm-tests passes on nested multi-module Maven reactor' $rMulti.Output
    Assert-True ($multiArgsLog -match '-pl' -and $multiArgsLog -match 'services/game' -and $multiArgsLog -match '-am') 'run-jvm-tests passes -pl <module> -am for multi-module Maven' $multiArgsLog

    $missingExpected = Join-Path $multiMavenDir 'expected-missing.json'
    [System.IO.File]::WriteAllBytes($missingExpected, $utf8NoBom.GetBytes('["org.example.MissingClassTest"]'))
    $rMultiMissing = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $multiMavenDir, '-Project', 'services/game', '-ExpectedTestsFile', $missingExpected, '-MavenExecutable', $mockMvnWrapper)
    Assert-True ($rMultiMissing.ExitCode -ne 0 -and $rMultiMissing.Output -match 'JAVA_EXPECTED_TEST_MISSING') 'run-jvm-tests rejects missing class in ExpectedTestsFile' $rMultiMissing.Output

    # 4c. Gradle 场景（gradlew + --rerun-tasks + 子模块）
    $gradleDir = Join-Path $tempRoot 'gradle-game'
    [System.IO.Directory]::CreateDirectory((Join-Path $gradleDir 'game')) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $gradleDir 'settings.gradle'), $utf8NoBom.GetBytes("rootProject.name = 'gradle-game'`ninclude ':game'`n"))
    [System.IO.File]::WriteAllBytes((Join-Path $gradleDir 'build.gradle'), $utf8NoBom.GetBytes("plugins { id 'java' }`n"))

    $mockGradlePs = Join-Path $gradleDir 'mock-gradle.ps1'
    $mockGradleBody = @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
$joined = $Rest -join ' '
if ($joined -match '--version') {
    Write-Output 'Gradle 8.10.2'
    exit 0
}
[System.IO.File]::WriteAllText((Join-Path (Get-Location).Path 'gradle-args.log'), ($Rest -join "`n"))
if ($joined -match 'NonExistentTest') {
    Write-Output 'BUILD SUCCESSFUL (0 tests matched)'
    exit 0
}
$resDir = Join-Path (Get-Location).Path 'game/build/test-results/test'
[System.IO.Directory]::CreateDirectory($resDir) | Out-Null
$xml = '<testsuite tests="2" skipped="0" failures="0" errors="0"><testcase classname="org.example.GameGradleTest" name="verifyFlow()"/><testcase classname="org.example.GameGradleTest" name="verifyEdge()"/></testsuite>'
[System.IO.File]::WriteAllText((Join-Path $resDir 'TEST-org.example.GameGradleTest.xml'), $xml)
Write-Output 'BUILD SUCCESSFUL'
exit 0
'@
    [System.IO.File]::WriteAllBytes($mockGradlePs, $utf8NoBom.GetBytes($mockGradleBody))
    if ([System.OperatingSystem]::IsWindows()) {
        $pwshPath = (Get-Process -Id $PID).Path
        [System.IO.File]::WriteAllText((Join-Path $gradleDir 'gradlew.bat'), "@echo off`r`n`"$pwshPath`" -NoProfile -File `"$mockGradlePs`" %*`r`n")
    } else {
        $gw = Join-Path $gradleDir 'gradlew'
        [System.IO.File]::WriteAllBytes($gw, $utf8NoBom.GetBytes("#!/usr/bin/env sh`npwsh -NoProfile -File `"$mockGradlePs`" `"`$@`"`n"))
        & chmod +x $gw
    }

    $rGradle = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $gradleDir, '-Project', 'game', '-Test', 'org.example.GameGradleTest#verifyFlow')
    $gradleArgsLog = [System.IO.File]::ReadAllText((Join-Path $gradleDir 'gradle-args.log'))
    Assert-True ($rGradle.ExitCode -eq 0 -and $rGradle.Output -match 'JVM_TESTS_PASS: tool=gradle executed=2') 'run-jvm-tests passes on Gradle wrapper with subproject' $rGradle.Output
    Assert-True ($gradleArgsLog -match ':game:test' -and $gradleArgsLog -match '--rerun-tasks' -and $gradleArgsLog -match '--tests' -and $gradleArgsLog -match 'org\.example\.GameGradleTest\.verifyFlow') 'run-jvm-tests passes --rerun-tasks and normalized --tests to Gradle' $gradleArgsLog
    Assert-True ($gradleArgsLog -match '(?m)^--init-script$' -and $gradleArgsLog -match 'ai-sop-gradle-filter-[0-9a-f]+\.gradle') 'run-jvm-tests passes temp --init-script for multi-module Gradle targeted --tests' $gradleArgsLog
    $initScriptPathMatch = [regex]::Match($gradleArgsLog, '(?m)^(.*ai-sop-gradle-filter-[0-9a-f]+\.gradle)$')
    Assert-True ($initScriptPathMatch.Success -and -not (Test-Path -LiteralPath $initScriptPathMatch.Groups[1].Value.Trim())) 'run-jvm-tests cleans up temp Gradle --init-script after run' $gradleArgsLog

    $rGradleMultiMethod = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $gradleDir, '-Project', 'game', '-Test', 'org.example.GameGradleTest#verifyFlow+verifyEdge')
    $gradleMultiArgsLog = [System.IO.File]::ReadAllText((Join-Path $gradleDir 'gradle-args.log'))
    Assert-True ($rGradleMultiMethod.ExitCode -eq 0 -and $gradleMultiArgsLog -match 'org\.example\.GameGradleTest\.verifyFlow' -and $gradleMultiArgsLog -match 'org\.example\.GameGradleTest\.verifyEdge') 'run-jvm-tests expands Class#m1+m2 into multiple Gradle --tests filters' $gradleMultiArgsLog

    $rGradleMultiTypo = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $gradleDir, '-Project', 'game', '-Test', 'org.example.GameGradleTest#verifyFlow+missingMethod')
    Assert-True ($rGradleMultiTypo.ExitCode -ne 0 -and $rGradleMultiTypo.Output -match 'JAVA_TESTS_NOT_EXECUTED') 'run-jvm-tests rejects missing method inside Class#m1+m2 multi-method selector' $rGradleMultiTypo.Output

    $rGradleTypo = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $gradleDir, '-Project', 'game', '-Test', 'NonExistentTest')
    Assert-True ($rGradleTypo.ExitCode -ne 0 -and $rGradleTypo.Output -match 'JAVA_TESTS_NOT_EXECUTED') 'run-jvm-tests fails on Gradle typo -Test NonExistentTest' $rGradleTypo.Output

    # =========================================================================
    # 5. doctor-stack.ps1 JDK 匹配/向下编译/不匹配与 mvnw/gradlew 探测行为（不强依赖宿主机 PATH 上的 javac）
    # =========================================================================
    $mockJavaHome = Join-Path $tempRoot 'mock-jdk-21'
    $mockJdkBin = Join-Path $mockJavaHome 'bin'
    [System.IO.Directory]::CreateDirectory($mockJdkBin) | Out-Null
    $mockJavaPs = Join-Path $mockJavaHome 'mock-java.ps1'
    $mockJavacPs = Join-Path $mockJavaHome 'mock-javac.ps1'
    [System.IO.File]::WriteAllBytes($mockJavaPs, $utf8NoBom.GetBytes("Write-Output 'openjdk version `"21.0.5`"'`nexit 0`n"))
    [System.IO.File]::WriteAllBytes($mockJavacPs, $utf8NoBom.GetBytes("Write-Output 'javac 21.0.5'`nexit 0`n"))
    if ([System.OperatingSystem]::IsWindows()) {
        $pwshPath = (Get-Process -Id $PID).Path
        [System.IO.File]::WriteAllText((Join-Path $mockJdkBin 'java.cmd'), "@echo off`r`n`"$pwshPath`" -NoProfile -File `"$mockJavaPs`" %*`r`n")
        [System.IO.File]::WriteAllText((Join-Path $mockJdkBin 'javac.cmd'), "@echo off`r`n`"$pwshPath`" -NoProfile -File `"$mockJavacPs`" %*`r`n")
    } else {
        $jSh = Join-Path $mockJdkBin 'java'
        $jcSh = Join-Path $mockJdkBin 'javac'
        [System.IO.File]::WriteAllBytes($jSh, $utf8NoBom.GetBytes("#!/usr/bin/env sh`npwsh -NoProfile -File `"$mockJavaPs`" `"`$@`"`n"))
        [System.IO.File]::WriteAllBytes($jcSh, $utf8NoBom.GetBytes("#!/usr/bin/env sh`npwsh -NoProfile -File `"$mockJavacPs`" `"`$@`"`n"))
        & chmod +x $jSh $jcSh
    }
    $mockJdkEnv = @{ JAVA_HOME = $mockJavaHome }

    $mockMvnVerPs = Join-Path $tempRoot 'mock-mvn-version.ps1'
    [System.IO.File]::WriteAllBytes($mockMvnVerPs, $utf8NoBom.GetBytes("Write-Output 'Apache Maven 3.9.9'`nexit 0`n"))
    function Add-MockMvnw {
        param([string]$TargetDir)
        if ([System.OperatingSystem]::IsWindows()) {
            $pwshPath = (Get-Process -Id $PID).Path
            [System.IO.File]::WriteAllText((Join-Path $TargetDir 'mvnw.cmd'), "@echo off`r`n`"$pwshPath`" -NoProfile -File `"$mockMvnVerPs`" %*`r`n")
        } else {
            $mw = Join-Path $TargetDir 'mvnw'
            [System.IO.File]::WriteAllBytes($mw, $utf8NoBom.GetBytes("#!/usr/bin/env sh`npwsh -NoProfile -File `"$mockMvnVerPs`" `"`$@`"`n"))
            & chmod +x $mw
        }
    }

    $docMatchMaven = Join-Path $tempRoot 'doctor-maven-match'
    [System.IO.Directory]::CreateDirectory($docMatchMaven) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $docMatchMaven 'pom.xml'), $utf8NoBom.GetBytes('<project xmlns="http://maven.apache.org/POM/4.0.0"><properties><maven.compiler.release>21</maven.compiler.release></properties></project>'))
    Add-MockMvnw -TargetDir $docMatchMaven
    $rDocOk = Invoke-PwshScript -ScriptPath $doctorScript -Arguments @('-WorkspaceRoot', $docMatchMaven) -EnvOverrides $mockJdkEnv
    Assert-True ($rDocOk.ExitCode -eq 0 -and $rDocOk.Output -match '\[PASS\] JDK Version Match' -and $rDocOk.Output -match 'mvnw') 'doctor-stack passes on matching Maven JDK release and detects mvnw' $rDocOk.Output

    $docDownlevelRelease = Join-Path $tempRoot 'doctor-maven-downlevel-release'
    [System.IO.Directory]::CreateDirectory($docDownlevelRelease) | Out-Null
    $pluginPom = @'
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <build>
    <plugins>
      <plugin>
        <artifactId>maven-compiler-plugin</artifactId>
        <configuration>
          <release>17</release>
        </configuration>
      </plugin>
    </plugins>
  </build>
</project>
'@
    [System.IO.File]::WriteAllBytes((Join-Path $docDownlevelRelease 'pom.xml'), $utf8NoBom.GetBytes($pluginPom))
    Add-MockMvnw -TargetDir $docDownlevelRelease
    $rDocPlugin = Invoke-PwshScript -ScriptPath $doctorScript -Arguments @('-WorkspaceRoot', $docDownlevelRelease) -EnvOverrides $mockJdkEnv
    Assert-True ($rDocPlugin.ExitCode -eq 0 -and $rDocPlugin.Output -match '\[PASS\] JDK Version Match' -and $rDocPlugin.Output -match 'maven-compiler-plugin/release') 'doctor-stack passes when newer javac (21) targets older JDK (17) via <release>' $rDocPlugin.Output

    $docDownlevelLegacy = Join-Path $tempRoot 'doctor-maven-downlevel-legacy'
    [System.IO.Directory]::CreateDirectory($docDownlevelLegacy) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $docDownlevelLegacy 'pom.xml'), $utf8NoBom.GetBytes('<project><properties><maven.compiler.source>17</maven.compiler.source></properties></project>'))
    Add-MockMvnw -TargetDir $docDownlevelLegacy
    $rDocLegacyWarn = Invoke-PwshScript -ScriptPath $doctorScript -Arguments @('-WorkspaceRoot', $docDownlevelLegacy) -EnvOverrides $mockJdkEnv
    Assert-True ($rDocLegacyWarn.ExitCode -eq 0 -and $rDocLegacyWarn.Output -match '\[WARN\] JDK Version Match') 'doctor-stack emits WARN (exit 0) when newer javac targets older legacy source/target' $rDocLegacyWarn.Output

    $docOlderJavacMaven = Join-Path $tempRoot 'doctor-maven-older-javac'
    [System.IO.Directory]::CreateDirectory($docOlderJavacMaven) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $docOlderJavacMaven 'pom.xml'), $utf8NoBom.GetBytes('<project><properties><java.version>25</java.version></properties></project>'))
    Add-MockMvnw -TargetDir $docOlderJavacMaven
    $rDocBad = Invoke-PwshScript -ScriptPath $doctorScript -Arguments @('-WorkspaceRoot', $docOlderJavacMaven) -EnvOverrides $mockJdkEnv
    Assert-True ($rDocBad.ExitCode -eq 1 -and $rDocBad.Output -match 'JDK_VERSION_MISMATCH') 'doctor-stack fails when active javac (21) is older than Maven target JDK (25)' $rDocBad.Output

    $docGradleMatch = Join-Path $tempRoot 'doctor-gradle-match'
    [System.IO.Directory]::CreateDirectory($docGradleMatch) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $docGradleMatch 'build.gradle.kts'), $utf8NoBom.GetBytes("java { toolchain { languageVersion.set(JavaLanguageVersion.of(17)) } }`n"))
    if ([System.OperatingSystem]::IsWindows()) {
        $pwshPath = (Get-Process -Id $PID).Path
        [System.IO.File]::WriteAllText((Join-Path $docGradleMatch 'gradlew.bat'), "@echo off`r`n`"$pwshPath`" -NoProfile -File `"$mockGradlePs`" %*`r`n")
    } else {
        $gw = Join-Path $docGradleMatch 'gradlew'
        [System.IO.File]::WriteAllBytes($gw, $utf8NoBom.GetBytes("#!/usr/bin/env sh`npwsh -NoProfile -File `"$mockGradlePs`" `"`$@`"`n"))
        & chmod +x $gw
    }
    $rDocGradleOk = Invoke-PwshScript -ScriptPath $doctorScript -Arguments @('-WorkspaceRoot', $docGradleMatch) -EnvOverrides $mockJdkEnv
    Assert-True ($rDocGradleOk.ExitCode -eq 0 -and $rDocGradleOk.Output -match '\[PASS\] JDK Version Match' -and $rDocGradleOk.Output -match 'Build Tool \(Gradle\)') 'doctor-stack passes when newer javac (21) compiles Gradle toolchain 17' $rDocGradleOk.Output

    $docGradleBad = Join-Path $tempRoot 'doctor-gradle-mismatch'
    [System.IO.Directory]::CreateDirectory($docGradleBad) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $docGradleBad 'build.gradle'), $utf8NoBom.GetBytes("sourceCompatibility = '25'`n"))
    if ([System.OperatingSystem]::IsWindows()) {
        $pwshPath = (Get-Process -Id $PID).Path
        [System.IO.File]::WriteAllText((Join-Path $docGradleBad 'gradlew.bat'), "@echo off`r`n`"$pwshPath`" -NoProfile -File `"$mockGradlePs`" %*`r`n")
    } else {
        $gw = Join-Path $docGradleBad 'gradlew'
        [System.IO.File]::WriteAllBytes($gw, $utf8NoBom.GetBytes("#!/usr/bin/env sh`npwsh -NoProfile -File `"$mockGradlePs`" `"`$@`"`n"))
        & chmod +x $gw
    }
    $rDocGradleBad = Invoke-PwshScript -ScriptPath $doctorScript -Arguments @('-WorkspaceRoot', $docGradleBad) -EnvOverrides $mockJdkEnv
    Assert-True ($rDocGradleBad.ExitCode -eq 1 -and $rDocGradleBad.Output -match 'JDK_VERSION_MISMATCH') 'doctor-stack fails when active javac (21) is older than Gradle target JDK (25)' $rDocGradleBad.Output

    $rDocInvalidHome = Invoke-PwshScript -ScriptPath $doctorScript -Arguments @('-WorkspaceRoot', $docMatchMaven) -EnvOverrides @{ JAVA_HOME = (Join-Path $tempRoot 'nonexistent-jdk') }
    Assert-True ($rDocInvalidHome.ExitCode -eq 1 -and $rDocInvalidHome.Output -match 'JAVA_HOME_INVALID') 'doctor-stack fails on nonexistent JAVA_HOME' $rDocInvalidHome.Output

    # =========================================================================
    # 6. init-host.ps1（Team / Solo / 幂等 / 无构建文件 / L1 联动校验）
    # =========================================================================
    # 6a. Team 模式（多模块 Maven，无 .gitmodules）
    $hostTeam = Join-Path $tempRoot 'host-team-maven'
    [System.IO.Directory]::CreateDirectory($hostTeam) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $hostTeam 'pom.xml'), $utf8NoBom.GetBytes("<project xmlns=`"http://maven.apache.org/POM/4.0.0`"><artifactId>demo-game-server</artifactId><properties><java.version>21</java.version></properties><modules><module>core</module><module>game</module></modules></project>"))

    $rTeam = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $hostTeam, '-CollaborationMode', 'Team')
    Assert-True ($rTeam.ExitCode -eq 0) 'init-host succeeds in Team mode' $rTeam.Output

    $expectedCtxFiles = @(
        'README.md',
        'project-summary.md',
        'coding-style.md',
        'business-logic-pattern.md',
        'project-tooling.md',
        'defect-checkpoints.md',
        'verification-commands.json',
        'verification-inputs.json',
        'project-policy.json'
    )
    foreach ($cf in $expectedCtxFiles) {
        Assert-True (Test-Path -LiteralPath (Join-Path $hostTeam ".ai-workspace/context/$cf") -PathType Leaf) "Team init-host generates .ai-workspace/context/$cf"
    }
    Assert-True (Test-Path -LiteralPath (Join-Path $hostTeam '.ai-specs/features') -PathType Container) 'Team init-host creates .ai-specs/features/'

    $teamPolicy = [System.IO.File]::ReadAllText((Join-Path $hostTeam '.ai-workspace/context/project-policy.json')) | ConvertFrom-Json
    Assert-True (
        $teamPolicy.vcsDeliveryPolicy.collaborationMode -eq 'team-reviewed' -and
        $teamPolicy.vcsDeliveryPolicy.hostCode -eq 'manual' -and
        $teamPolicy.vcsDeliveryPolicy.aiWorkspace -eq 'auto-push' -and
        $teamPolicy.vcsDeliveryPolicy.aiSpecs -eq 'auto-push'
    ) 'Team project-policy.json sets exact team-reviewed VCS delivery policy'

    $teamVcRaw = [System.IO.File]::ReadAllText((Join-Path $hostTeam '.ai-workspace/context/verification-commands.json'))
    Assert-True ($teamVcRaw.Contains('./.ai-stack/scripts/run-jvm-tests.ps1')) 'verification-commands.json points to ./.ai-stack/scripts/run-jvm-tests.ps1'

    $teamSummary = [System.IO.File]::ReadAllText((Join-Path $hostTeam '.ai-workspace/context/project-summary.md'))
    Assert-True ($teamSummary -match 'anchors:pom\.xml' -and $teamSummary.Contains('core') -and $teamSummary.Contains('game')) 'Team project-summary.md records pom.xml anchor and discovered Maven modules'

    $teamGitignore = [System.IO.File]::ReadAllText((Join-Path $hostTeam '.gitignore'))
    $teamIgnoreOk = $true
    foreach ($entry in @('.ai-sop/', '.ai-workspace/', '.ai-specs/', '.ai-stack/', '.agents/', '.claude/', '.codex/', '.cursor/', '.github/hooks/ai-sop.json', '.pi/')) {
        if (-not ($teamGitignore -match "(?m)^$([regex]::Escape($entry))$")) { $teamIgnoreOk = $false }
    }
    Assert-True $teamIgnoreOk 'Team .gitignore contains required ignore entries including .ai-sop/ when .gitmodules absent' $teamGitignore

    # 幂等性验证：不传 -Force 保留人工修改；传 -Force 覆盖恢复
    $readmeTarget = Join-Path $hostTeam '.ai-workspace/context/README.md'
    [System.IO.File]::WriteAllBytes($readmeTarget, $utf8NoBom.GetBytes("<!-- context-meta owner:team expiresAt:2027-06 anchors:pom.xml -->`n# Custom User Edit`n"))
    $rTeamIdem = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $hostTeam, '-CollaborationMode', 'Team')
    Assert-True ($rTeamIdem.ExitCode -eq 0 -and ([System.IO.File]::ReadAllText($readmeTarget)).Contains('Custom User Edit')) 'init-host preserves existing files without -Force'

    $rTeamForce = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $hostTeam, '-CollaborationMode', 'Team', '-Force')
    Assert-True ($rTeamForce.ExitCode -eq 0 -and -not ([System.IO.File]::ReadAllText($readmeTarget)).Contains('Custom User Edit')) 'init-host overwrites existing files with -Force'

    $teamWsGi = Join-Path $hostTeam '.ai-workspace/.gitignore'
    Assert-True (Test-Path -LiteralPath $teamWsGi -PathType Leaf) 'Team init-host generates default .ai-workspace/.gitignore'
    $teamWsGiText = [System.IO.File]::ReadAllText($teamWsGi)
    Assert-True ($teamWsGiText -match '(?m)^/\.runtime/$' -and $teamWsGiText -match '(?m)^/\.external/$' -and $teamWsGiText -match '(?m)^\*\.local\.json$') 'Team .ai-workspace/.gitignore ignores runtime, external, and local json files' $teamWsGiText

    # 6a-2. Maven Wrapper (mvnw) 宿主生成 wrapper-aware compile 命令
    $hostMvnw = Join-Path $tempRoot 'host-team-mvnw'
    [System.IO.Directory]::CreateDirectory($hostMvnw) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $hostMvnw 'pom.xml'), $utf8NoBom.GetBytes('<project><artifactId>mvnw-game</artifactId></project>'))
    [System.IO.File]::WriteAllBytes((Join-Path $hostMvnw 'mvnw.cmd'), $utf8NoBom.GetBytes("@echo off`n"))
    $rMvnwInit = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $hostMvnw, '-CollaborationMode', 'Team')
    $mvnwVcText = [System.IO.File]::ReadAllText((Join-Path $hostMvnw '.ai-workspace/context/verification-commands.json'))
    Assert-True ($rMvnwInit.ExitCode -eq 0 -and $mvnwVcText -match '\./mvnw\.cmd' -and $mvnwVcText -match '\./mvnw') 'init-host generates mvnw-aware compile commands when mvnw wrapper exists' $mvnwVcText

    # 6b. Team 模式存在 .gitmodules 声明 .ai-sop 时不应忽略 .ai-sop/
    $hostTeamSubmod = Join-Path $tempRoot 'host-team-submodule'
    [System.IO.Directory]::CreateDirectory($hostTeamSubmod) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $hostTeamSubmod '.gitmodules'), $utf8NoBom.GetBytes("[submodule `".ai-sop`"]`n`tpath = .ai-sop`n`turl = https://example.invalid/agent-sop.git`n"))
    $rTeamSub = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $hostTeamSubmod, '-CollaborationMode', 'Team')
    $subGitignore = [System.IO.File]::ReadAllText((Join-Path $hostTeamSubmod '.gitignore'))
    Assert-True ($rTeamSub.ExitCode -eq 0 -and -not ($subGitignore -match '(?m)^\.ai-sop/$')) 'Team .gitignore omits .ai-sop/ when declared in .gitmodules' $subGitignore
    $noBuildReadme = [System.IO.File]::ReadAllText((Join-Path $hostTeamSubmod '.ai-workspace/context/README.md'))
    Assert-True (-not $noBuildReadme.Contains('anchors:')) 'init-host omits dangling anchors when host has no build file' $noBuildReadme

    # 6c. Solo 模式（Gradle 多模块）
    $hostSolo = Join-Path $tempRoot 'host-solo-gradle'
    [System.IO.Directory]::CreateDirectory($hostSolo) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $hostSolo 'settings.gradle'), $utf8NoBom.GetBytes("rootProject.name = 'solo-game'`ninclude ':core', ':server'`n"))
    [System.IO.File]::WriteAllBytes((Join-Path $hostSolo 'build.gradle'), $utf8NoBom.GetBytes("plugins { id 'java' }`njava { toolchain { languageVersion = JavaLanguageVersion.of(21) } }`n"))

    $rSolo = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $hostSolo, '-CollaborationMode', 'Solo')
    Assert-True ($rSolo.ExitCode -eq 0) 'init-host succeeds in Solo mode on Gradle host' $rSolo.Output

    $soloPolicy = [System.IO.File]::ReadAllText((Join-Path $hostSolo '.ai-workspace/context/project-policy.json')) | ConvertFrom-Json
    Assert-True (
        $soloPolicy.vcsDeliveryPolicy.collaborationMode -eq 'solo-unreviewed' -and
        $soloPolicy.vcsDeliveryPolicy.hostCode -eq 'auto-push' -and
        $soloPolicy.vcsDeliveryPolicy.aiWorkspace -eq 'shared-repo' -and
        $soloPolicy.vcsDeliveryPolicy.aiSpecs -eq 'shared-repo'
    ) 'Solo project-policy.json sets exact solo-unreviewed VCS delivery policy'

    $soloGitignore = [System.IO.File]::ReadAllText((Join-Path $hostSolo '.gitignore'))
    $soloTracksSpecs = (-not ($soloGitignore -match '(?m)^\.ai-specs/$')) -and (-not ($soloGitignore -match '(?m)^\.ai-workspace/$'))
    $soloIgnoresRuntimeAndProj = $true
    foreach ($entry in @('.ai-workspace/.runtime/', '.ai-workspace/.artifacts/', '.ai-workspace/.external/', '.ai-workspace/trusted-siblings.json', '.ai-workspace/trusted-siblings.local.json', '.ai-workspace/studio-whole-review/', '.ai-specs/.runtime/', '.ai-sop/', '.ai-stack/', '.ai-sop-staging/', '.agents/', '.claude/', '.codex/', '.cursor/', '.github/hooks/ai-sop.json', '.github/hook-wrapper.ps1', '.pi/')) {
        if (-not ($soloGitignore -match "(?m)^$([regex]::Escape($entry))$")) { $soloIgnoresRuntimeAndProj = $false }
    }
    Assert-True ($soloTracksSpecs -and $soloIgnoresRuntimeAndProj) 'Solo .gitignore tracks .ai-specs/ and ignores runtime, .ai-stack/, hook-wrapper, and IDE projections' $soloGitignore
    Assert-True (Test-Path -LiteralPath (Join-Path $hostSolo '.ai-workspace/.gitignore') -PathType Leaf) 'Solo mode also generates .ai-workspace/.gitignore'
    Assert-True (Test-Path -LiteralPath (Join-Path $hostSolo '.ai-specs/.gitignore') -PathType Leaf) 'Solo mode also generates .ai-specs/.gitignore'
    $soloWsGi = [System.IO.File]::ReadAllText((Join-Path $hostSolo '.ai-workspace/.gitignore'))
    Assert-True ($soloWsGi -match '(?m)^/trusted-siblings\.json$') '.ai-workspace/.gitignore template ignores /trusted-siblings.json' $soloWsGi

    # 6c2. mvnw.bat-only host + trailing-slash root .gitignore dedup
    $hostMvnwBat = Join-Path $tempRoot 'host-mvnw-bat-only'
    [System.IO.Directory]::CreateDirectory($hostMvnwBat) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $hostMvnwBat 'pom.xml'), $utf8NoBom.GetBytes('<project><artifactId>bat-game</artifactId><properties><java.version>21</java.version></properties></project>'))
    [System.IO.File]::WriteAllBytes((Join-Path $hostMvnwBat 'mvnw.bat'), $utf8NoBom.GetBytes("@echo off`n"))
    [System.IO.File]::WriteAllBytes((Join-Path $hostMvnwBat '.gitignore'), $utf8NoBom.GetBytes(".ai-workspace`n.claude`n"))
    $rBatInit = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $hostMvnwBat, '-CollaborationMode', 'Team')
    $batVcText = [System.IO.File]::ReadAllText((Join-Path $hostMvnwBat '.ai-workspace/context/verification-commands.json'))
    $batGiText = [System.IO.File]::ReadAllText((Join-Path $hostMvnwBat '.gitignore'))
    Assert-True ($rBatInit.ExitCode -eq 0 -and $batVcText -match '\./mvnw\.bat') 'init-host supports mvnw.bat-only Maven wrapper' $batVcText
    Assert-True (($batGiText -notmatch '(?m)^\.ai-workspace/$') -and ($batGiText -notmatch '(?m)^\.claude/$') -and ($batGiText -match '(?m)^\.github/hook-wrapper\.ps1$')) 'init-host deduplicates trailing slash entries and ignores .github/hook-wrapper.ps1' $batGiText
    $batSpecsGi = [System.IO.File]::ReadAllText((Join-Path $hostMvnwBat '.ai-specs/.gitignore'))
    Assert-True (($batSpecsGi -match '(?m)^\.workflow-owner\.json$') -and ($batSpecsGi -match '(?m)^\*\.log$')) 'init-host .ai-specs/.gitignore ignores .workflow-owner.json and *.log' $batSpecsGi

    # 6c3. Test-MavenPomDeclaresSurefire precision (profile / pluginManagement / 2.x vs 3.x)
    $runnerSource = [System.IO.File]::ReadAllText($runnerScript)
    foreach ($fnName in @('Get-MavenModuleDirectories', 'Get-MavenSurefireScopeDirectories', 'Get-GradleSubprojectDirectories')) {
        $fnMatch = [regex]::Match($runnerSource, "(?ms)function $fnName\s*\{.*?\n\}")
        if ($fnMatch.Success) { . ([scriptblock]::Create($fnMatch.Value)) }
    }
    $sfMatch = [regex]::Match($runnerSource, '(?ms)function Test-MavenPomDeclaresSurefire\s*\{.*?\n\}')
    Assert-True $sfMatch.Success 'Located Test-MavenPomDeclaresSurefire helper in run-jvm-tests.ps1'
    if ($sfMatch.Success) {
        . ([scriptblock]::Create($sfMatch.Value))
        $pomProfileDir = Join-Path $tempRoot 'pom-profile-sf'
        [System.IO.Directory]::CreateDirectory($pomProfileDir) | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $pomProfileDir 'pom.xml'), $utf8NoBom.GetBytes('<project><profiles><profile><id>ci</id><build><plugins><plugin><artifactId>maven-surefire-plugin</artifactId><version>3.5.0</version></plugin></plugins></build></profile></profiles></project>'))
        Assert-True (-not (Test-MavenPomDeclaresSurefire -ModuleDirs @($pomProfileDir))) 'Surefire only inside <profiles> must not skip fallback'

        $pomPmNoVerDir = Join-Path $tempRoot 'pom-pm-nover-sf'
        [System.IO.Directory]::CreateDirectory($pomPmNoVerDir) | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $pomPmNoVerDir 'pom.xml'), $utf8NoBom.GetBytes('<project><build><pluginManagement><plugins><plugin><artifactId>maven-surefire-plugin</artifactId></plugin></plugins></pluginManagement></build></project>'))
        Assert-True (-not (Test-MavenPomDeclaresSurefire -ModuleDirs @($pomPmNoVerDir))) 'Surefire in <pluginManagement> without version must not skip fallback'

        $pomV2Dir = Join-Path $tempRoot 'pom-v2-sf'
        [System.IO.Directory]::CreateDirectory($pomV2Dir) | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $pomV2Dir 'pom.xml'), $utf8NoBom.GetBytes('<project><build><plugins><plugin><artifactId>maven-surefire-plugin</artifactId><version>2.22.2</version></plugin></plugins></build></project>'))
        Assert-True (-not (Test-MavenPomDeclaresSurefire -ModuleDirs @($pomV2Dir))) 'Surefire 2.x must fall back to JUnit-5-capable 3.5.2'

        $pomV3Dir = Join-Path $tempRoot 'pom-v3-sf'
        [System.IO.Directory]::CreateDirectory($pomV3Dir) | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $pomV3Dir 'pom.xml'), $utf8NoBom.GetBytes('<project><build><plugins><plugin><artifactId>maven-surefire-plugin</artifactId><version>3.2.5</version></plugin></plugins></build></project>'))
        Assert-True (Test-MavenPomDeclaresSurefire -ModuleDirs @($pomV3Dir)) 'Active <build>/<plugins> Surefire 3.x must be respected'

        $pomParentV2Dir = Join-Path $tempRoot 'pom-parent-v2-child-nover'
        $pomChildNoVerDir = Join-Path $pomParentV2Dir 'child'
        [System.IO.Directory]::CreateDirectory($pomChildNoVerDir) | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $pomParentV2Dir 'pom.xml'), $utf8NoBom.GetBytes('<project><build><pluginManagement><plugins><plugin><artifactId>maven-surefire-plugin</artifactId><version>2.22.2</version></plugin></plugins></pluginManagement></build></project>'))
        [System.IO.File]::WriteAllBytes((Join-Path $pomChildNoVerDir 'pom.xml'), $utf8NoBom.GetBytes('<project><build><plugins><plugin><artifactId>maven-surefire-plugin</artifactId></plugin></plugins></build></project>'))
        Assert-True (-not (Test-MavenPomDeclaresSurefire -ModuleDirs @($pomParentV2Dir, $pomChildNoVerDir))) 'Parent <pluginManagement> Surefire 2.x + child versionless plugin must fall back to 3.5.2'

        $pomParentV3Dir = Join-Path $tempRoot 'pom-parent-v3-child-nover'
        $pomChildV3Dir = Join-Path $pomParentV3Dir 'child'
        [System.IO.Directory]::CreateDirectory($pomChildV3Dir) | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $pomParentV3Dir 'pom.xml'), $utf8NoBom.GetBytes('<project><build><pluginManagement><plugins><plugin><artifactId>maven-surefire-plugin</artifactId><version>3.5.0</version></plugin></plugins></pluginManagement></build></project>'))
        [System.IO.File]::WriteAllBytes((Join-Path $pomChildV3Dir 'pom.xml'), $utf8NoBom.GetBytes('<project><build><plugins><plugin><artifactId>maven-surefire-plugin</artifactId></plugin></plugins></build></project>'))
        Assert-True (Test-MavenPomDeclaresSurefire -ModuleDirs @($pomParentV3Dir, $pomChildV3Dir)) 'Parent <pluginManagement> Surefire 3.x + child versionless plugin must be respected'

        # Versionless active Surefire plugin with NO <pluginManagement> must fall back to 3.5.2 (not Super POM 2.12.4)
        $pomNoVerNoPmDir = Join-Path $tempRoot 'pom-nover-nopm'
        [System.IO.Directory]::CreateDirectory($pomNoVerNoPmDir) | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $pomNoVerNoPmDir 'pom.xml'), $utf8NoBom.GetBytes('<project><build><plugins><plugin><artifactId>maven-surefire-plugin</artifactId><configuration><argLine>-Xmx1g</argLine></configuration></plugin></plugins></build></project>'))
        Assert-True (-not (Test-MavenPomDeclaresSurefire -ModuleDirs @($pomNoVerNoPmDir))) 'Versionless Surefire without <pluginManagement> >=3 must fall back to 3.5.2'

        # Sibling module with Surefire 3 must NOT leak into -Project target scope
        $sibRoot = Join-Path $tempRoot 'pom-sibling-scope'
        [System.IO.Directory]::CreateDirectory((Join-Path $sibRoot 'modA')) | Out-Null
        [System.IO.Directory]::CreateDirectory((Join-Path $sibRoot 'modB')) | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $sibRoot 'pom.xml'), $utf8NoBom.GetBytes('<project><modules><module>modA</module><module>modB</module></modules></project>'))
        [System.IO.File]::WriteAllBytes((Join-Path $sibRoot 'modA/pom.xml'), $utf8NoBom.GetBytes('<project><build><plugins><plugin><artifactId>maven-surefire-plugin</artifactId><version>3.5.0</version></plugin></plugins></build></project>'))
        [System.IO.File]::WriteAllBytes((Join-Path $sibRoot 'modB/pom.xml'), $utf8NoBom.GetBytes('<project></project>'))
        $allSibDirs = @(Get-MavenModuleDirectories -RootDir $sibRoot -ExplicitProject 'modB')
        $modBScope = @(Get-MavenSurefireScopeDirectories -RootDir $sibRoot -ExplicitProject 'modB' -AllModuleDirs $allSibDirs)
        Assert-True (-not (Test-MavenPomDeclaresSurefire -ModuleDirs $modBScope)) 'Unrelated sibling Surefire 3 must not affect -Project modB fallback decision'

        # Gradle multiline include(...) and comments
        $gradMultiDir = Join-Path $tempRoot 'gradle-multiline'
        [System.IO.Directory]::CreateDirectory((Join-Path $gradMultiDir 'core')) | Out-Null
        [System.IO.Directory]::CreateDirectory((Join-Path $gradMultiDir 'game')) | Out-Null
        [System.IO.Directory]::CreateDirectory((Join-Path $gradMultiDir 'commented')) | Out-Null
        $settingsMulti = @"
rootProject.name = "multi-srv"
// include(":commented")
/* include(":commented") */
include(
    ":core",
    ":game"
)
"@
        [System.IO.File]::WriteAllBytes((Join-Path $gradMultiDir 'settings.gradle.kts'), $utf8NoBom.GetBytes($settingsMulti))
        $gDirs = @(Get-GradleSubprojectDirectories -RootDir $gradMultiDir -ExplicitProject '')
        $gNames = @($gDirs | ForEach-Object { Split-Path -Leaf $_ })
        Assert-True (($gNames -contains 'core') -and ($gNames -contains 'game') -and ($gNames -notcontains 'commented')) 'Gradle multiline include(...) parsed and comments ignored' ($gNames -join ',')

        # JUnit 5 @Nested class matching (OuterTest$InnerTests)
        . (Join-Path $repoRoot 'scripts/jvm-test-evidence.ps1')
        Assert-True (Test-JvmClassNameMatch -ActualClass 'com.example.OuterTest$InnerTests' -SelectorClass 'OuterTest') '@Nested class matches simple outer selector'
        Assert-True (Test-JvmClassNameMatch -ActualClass 'com.example.OuterTest$InnerTests' -SelectorClass 'com.example.OuterTest') '@Nested class matches FQCN outer selector'
        $nestedXmlDir = Join-Path $tempRoot 'nested-xml'
        [System.IO.Directory]::CreateDirectory($nestedXmlDir) | Out-Null
        $nestedXml = Join-Path $nestedXmlDir 'TEST-com.example.OuterTest.xml'
        [System.IO.File]::WriteAllBytes($nestedXml, $utf8NoBom.GetBytes('<testsuite tests="1" failures="0" errors="0"><testcase classname="com.example.OuterTest$InnerTests" name="works()"/></testsuite>'))
        $nestedEv = Assert-JvmTestEvidence -ReportFiles @(Get-Item -LiteralPath $nestedXml) -Before @{} -ExpectedTests @('com.example.OuterTest') -RequestedTestSelector 'OuterTest'
        Assert-True ($nestedEv.Executed -eq 1) 'Assert-JvmTestEvidence accepts pure @Nested JUnit 5 test class'
    }

    # 6c4. stack-policy.json structuralConfig matches structural config diffs (Git + SVN) and leaves pure .csv to L1 numeric exemption
    $spObj = [System.IO.File]::ReadAllText($stackPolicyPath) | ConvertFrom-Json
    $structMatched = $false
    $csvBypassed = $false
    foreach ($pat in @($spObj.riskPatterns.structuralConfig)) {
        if ("+++ b/configs/item.json" -match $pat -and "+++ tables/drop.xml" -match $pat) {
            $structMatched = $true
        }
        if ("+++ b/gamedata/shop_table.csv" -match $pat) {
            $csvBypassed = $true
        }
    }
    Assert-True $structMatched 'stack-policy.json structuralConfig matches Git/SVN structural config diffs (.json/.xml)'
    Assert-True (-not $csvBypassed) 'stack-policy.json structuralConfig does not blindly match .csv so L1 numeric-only CSV exemption stays effective'

    # 6c5. Round-2/17 regressions: @Annotation in compatConcurrency, pom.xml-anchored structuralConfig, Java generics non-FP, active 2.x overrides managed 3.x
    $annPat = $spObj.riskPatterns.compatConcurrency[2]
    $xmlPat = $spObj.riskPatterns.structuralConfig[0]
    Assert-True ([regex]::IsMatch('+ @JsonProperty("gold")', $annPat)) 'compatConcurrency[2] matches @JsonProperty annotation'
    Assert-True ([regex]::IsMatch('+ @Column(name = "id")', $annPat)) 'compatConcurrency[2] matches @Column annotation'
    Assert-True (-not [regex]::IsMatch("+++ b/pom.xml`n+ private List<Module> modules;", $xmlPat)) 'structuralConfig[0] does not falsely match Java generic List<Module>'
    Assert-True (-not [regex]::IsMatch("+++ b/pom.xml`n+ Optional<Plugin> p = find();", $xmlPat)) 'structuralConfig[0] does not falsely match Optional<Plugin>'
    Assert-True ([regex]::IsMatch("+++ b/pom.xml`n+ <module>game</module>", $xmlPat)) 'structuralConfig[0] matches lowercase Maven <module> inside pom.xml diff'
    $casePat = $spObj.riskPatterns.typeExtension[1]
    Assert-True ([regex]::IsMatch('+ case RewardType.NEW -> handle();', $casePat)) 'typeExtension matches Java 14+ arrow case with enum prefix'

    # Active child Surefire 2.x overrides parent <pluginManagement> 3.x (must fall back to 3.5.2)
    $pomPm3Child2 = Join-Path $tempRoot 'pom-pm3-child2'
    $pomPm3Child2Sub = Join-Path $pomPm3Child2 'child'
    [System.IO.Directory]::CreateDirectory($pomPm3Child2Sub) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $pomPm3Child2 'pom.xml'), $utf8NoBom.GetBytes('<project><packaging>pom</packaging><build><pluginManagement><plugins><plugin><artifactId>maven-surefire-plugin</artifactId><version>3.5.0</version></plugin></plugins></pluginManagement></build></project>'))
    [System.IO.File]::WriteAllBytes((Join-Path $pomPm3Child2Sub 'pom.xml'), $utf8NoBom.GetBytes('<project><parent><groupId>g</groupId><artifactId>p</artifactId><version>1</version><relativePath>../pom.xml</relativePath></parent><build><plugins><plugin><artifactId>maven-surefire-plugin</artifactId><version>2.22.2</version></plugin></plugins></build></project>'))
    Assert-True (-not (Test-MavenPomDeclaresSurefire -ModuleDirs @($pomPm3Child2Sub))) 'Child active Surefire 2.x must override parent <pluginManagement> 3.x and fall back to 3.5.2'

    # jvm-test-evidence rejects non-numeric failures and reports JAVA_TESTS_FAILED on @BeforeAll crash (tests=0 errors=1)
    $badAttrXml = Join-Path $tempRoot 'TEST-bad-attr.xml'
    [System.IO.File]::WriteAllBytes($badAttrXml, $utf8NoBom.GetBytes('<testsuite tests="1" failures="NaN" errors="0"><testcase classname="c.T" name="m"/></testsuite>'))
    $badAttrCaught = ''
    try { $null = Assert-JvmTestEvidence -ReportFiles @(Get-Item -LiteralPath $badAttrXml) -Before @{} } catch { $badAttrCaught = $_.Exception.Message }
    Assert-True ($badAttrCaught -match 'JAVA_TEST_REPORT_INVALID') "Non-numeric failures attribute must fail closed: $badAttrCaught"
    $beforeAllXml = Join-Path $tempRoot 'TEST-beforeall.xml'
    [System.IO.File]::WriteAllBytes($beforeAllXml, $utf8NoBom.GetBytes('<testsuite tests="0" failures="0" errors="1"></testsuite>'))
    $beforeAllCaught = ''
    try { $null = Assert-JvmTestEvidence -ReportFiles @(Get-Item -LiteralPath $beforeAllXml) -Before @{} } catch { $beforeAllCaught = $_.Exception.Message }
    Assert-True ($beforeAllCaught -match 'JAVA_TESTS_FAILED') "@BeforeAll crash (tests=0 errors=1) must report JAVA_TESTS_FAILED: $beforeAllCaught"

    # 6c6. Round-4 regressions: init-host.ps1 inherits Maven <parent><relativePath> TargetJdk and detects Gradle targetCompatibility
    $initParentRoot = Join-Path $tempRoot 'init-parent-chain'
    $initParentDir = Join-Path $initParentRoot 'parent'
    $initChildDir = Join-Path $initParentRoot 'service'
    [System.IO.Directory]::CreateDirectory($initParentDir) | Out-Null
    [System.IO.Directory]::CreateDirectory($initChildDir) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $initParentDir 'pom.xml'), $utf8NoBom.GetBytes('<project><modelVersion>4.0.0</modelVersion><groupId>org.ex</groupId><artifactId>base-parent</artifactId><version>1.0</version><packaging>pom</packaging><properties><base.jdk>21</base.jdk><java.version>${base.jdk}</java.version></properties></project>'))
    [System.IO.File]::WriteAllBytes((Join-Path $initChildDir 'pom.xml'), $utf8NoBom.GetBytes('<project><modelVersion>4.0.0</modelVersion><parent><groupId>org.ex</groupId><artifactId>base-parent</artifactId><version>1.0</version><relativePath>../parent/pom.xml</relativePath></parent><artifactId>child-game</artifactId></project>'))
    $rInitParent = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $initChildDir, '-CollaborationMode', 'Solo')
    Assert-True ($rInitParent.ExitCode -eq 0) 'init-host succeeds on child POM inheriting JDK from sibling parent' $rInitParent.Output
    $initParentSummary = [System.IO.File]::ReadAllText((Join-Path $initChildDir '.ai-workspace/context/project-summary.md'))
    Assert-True ($initParentSummary -match 'JDK 21') 'init-host resolves TargetJdk via Maven <parent><relativePath> multi-hop properties' $initParentSummary

    $initGradleTargetDir = Join-Path $tempRoot 'init-gradle-target'
    [System.IO.Directory]::CreateDirectory($initGradleTargetDir) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $initGradleTargetDir 'settings.gradle'), $utf8NoBom.GetBytes("rootProject.name = 'target-compat-game'`n"))
    [System.IO.File]::WriteAllBytes((Join-Path $initGradleTargetDir 'build.gradle'), $utf8NoBom.GetBytes("java { targetCompatibility = JavaVersion.VERSION_17 }`n"))
    $rInitGradleTgt = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $initGradleTargetDir, '-CollaborationMode', 'Solo')
    Assert-True ($rInitGradleTgt.ExitCode -eq 0) 'init-host succeeds on Gradle targetCompatibility' $rInitGradleTgt.Output
    $initGradleTgtSummary = [System.IO.File]::ReadAllText((Join-Path $initGradleTargetDir '.ai-workspace/context/project-summary.md'))
    Assert-True ($initGradleTgtSummary -match 'JDK 17') 'init-host detects Gradle targetCompatibility as TargetJdk' $initGradleTgtSummary

    # Dual Gradle build files: build.gradle result must not be overwritten by build.gradle.kts
    $initDualGradleDir = Join-Path $tempRoot 'init-dual-gradle'
    [System.IO.Directory]::CreateDirectory($initDualGradleDir) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $initDualGradleDir 'build.gradle'), $utf8NoBom.GetBytes("java { toolchain { languageVersion = JavaLanguageVersion.of(21) } }`n"))
    [System.IO.File]::WriteAllBytes((Join-Path $initDualGradleDir 'build.gradle.kts'), $utf8NoBom.GetBytes("kotlin { jvmToolchain(17) }`n"))
    $rInitDualGradle = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $initDualGradleDir, '-CollaborationMode', 'Solo')
    Assert-True ($rInitDualGradle.ExitCode -eq 0) 'init-host succeeds when both build.gradle and build.gradle.kts exist' $rInitDualGradle.Output
    $initDualGradleSummary = [System.IO.File]::ReadAllText((Join-Path $initDualGradleDir '.ai-workspace/context/project-summary.md'))
    Assert-True ($initDualGradleSummary -match 'JDK 21') 'init-host breaks outer Gradle loop after first resolved TargetJdk' $initDualGradleSummary
    Assert-True ($initDualGradleSummary -match 'owner:solo') 'Solo mode init-host writes owner:solo in context-meta header' $initDualGradleSummary
    Assert-True ($initDualGradleSummary -match 'reviewedAt:\d{4}-\d{2}-\d{2}') 'Solo mode init-host writes reviewedAt in context-meta header' $initDualGradleSummary
    $teamSummaryCheck = [System.IO.File]::ReadAllText((Join-Path $hostTeam '.ai-workspace/context/project-summary.md'))
    Assert-True ($teamSummaryCheck -match 'owner:team') 'Team mode init-host writes owner:team in context-meta header' $teamSummaryCheck
    Assert-True ($teamSummaryCheck -match 'reviewedAt:\d{4}-\d{2}-\d{2}') 'Team mode init-host writes reviewedAt in context-meta header' $teamSummaryCheck

    # Mode switch mismatch without -Force fails COLLABORATION_MODE_MISMATCH with zero filesystem side effects
    $rModeSwitchFail = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $hostTeam, '-CollaborationMode', 'Solo')
    Assert-True ($rModeSwitchFail.ExitCode -ne 0 -and $rModeSwitchFail.Output -match 'COLLABORATION_MODE_MISMATCH') 'init-host rejects Team->Solo switch without -Force' $rModeSwitchFail.Output

    $hostMismatchZeroSideEffect = Join-Path $tempRoot 'init-mismatch-clean'
    [System.IO.Directory]::CreateDirectory((Join-Path $hostMismatchZeroSideEffect '.ai-workspace/context')) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $hostMismatchZeroSideEffect '.ai-workspace/context/project-policy.json'), $utf8NoBom.GetBytes('{"schemaVersion":"1.0","vcsDeliveryPolicy":{"collaborationMode":"team-reviewed"}}'))
    $rZeroSide = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $hostMismatchZeroSideEffect, '-CollaborationMode', 'Solo')
    Assert-True ($rZeroSide.ExitCode -ne 0 -and $rZeroSide.Output -match 'COLLABORATION_MODE_MISMATCH') 'init-host fails COLLABORATION_MODE_MISMATCH on minimal policy-only workspace' $rZeroSide.Output
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $hostMismatchZeroSideEffect '.ai-specs'))) 'COLLABORATION_MODE_MISMATCH must not create .ai-specs directory'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $hostMismatchZeroSideEffect '.ai-workspace/context/project-summary.md'))) 'COLLABORATION_MODE_MISMATCH must not write markdown context files'

    # Solo -> Team -Force cleans Solo-only fine-grained .gitignore entries
    $hostSoloToTeam = Join-Path $tempRoot 'init-solo-to-team'
    [System.IO.Directory]::CreateDirectory($hostSoloToTeam) | Out-Null
    $rInitSoloFirst = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $hostSoloToTeam, '-CollaborationMode', 'Solo')
    Assert-True ($rInitSoloFirst.ExitCode -eq 0) 'Solo init-host succeeds before Solo->Team switch test' $rInitSoloFirst.Output
    $rSoloToTeam = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $hostSoloToTeam, '-CollaborationMode', 'Team', '-Force')
    Assert-True ($rSoloToTeam.ExitCode -eq 0) 'Solo->Team -Force switch succeeds' $rSoloToTeam.Output
    $switchedGi = [System.IO.File]::ReadAllText((Join-Path $hostSoloToTeam '.gitignore'))
    Assert-True ($switchedGi -match '(?m)^\.ai-workspace/$' -and $switchedGi -match '(?m)^\.ai-specs/$') 'Solo->Team -Force adds top-level .ai-workspace/ and .ai-specs/' $switchedGi
    Assert-True (($switchedGi -notmatch '(?m)^\.ai-workspace/\.artifacts/?$') -and ($switchedGi -notmatch '(?m)^\.ai-workspace/studio-whole-review/?$')) 'Solo->Team -Force removes redundant Solo-only .gitignore entries' $switchedGi

    # Leading-slash root-anchored .gitignore entries (/.ai-workspace/, /.ai-stack/) must be deduplicated
    $hostAnchoredGi = Join-Path $tempRoot 'init-anchored-gitignore'
    [System.IO.Directory]::CreateDirectory($hostAnchoredGi) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $hostAnchoredGi '.gitignore'), $utf8NoBom.GetBytes("/.ai-workspace/`n/.ai-stack/`n"))
    $rAnchoredGi = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $hostAnchoredGi, '-CollaborationMode', 'Team')
    Assert-True ($rAnchoredGi.ExitCode -eq 0) 'init-host succeeds on workspace with leading-slash .gitignore entries' $rAnchoredGi.Output
    $anchoredGiText = [System.IO.File]::ReadAllText((Join-Path $hostAnchoredGi '.gitignore'))
    Assert-True (($anchoredGiText -notmatch '(?m)^\.ai-workspace/$') -and ($anchoredGiText -notmatch '(?m)^\.ai-stack/$')) 'init-host deduplicates root-anchored /.ai-workspace/ and /.ai-stack/ without re-appending' $anchoredGiText

    # Corrupted project-policy.json must fail-closed PROJECT_POLICY_INVALID without -Force, and allow recovery with -Force
    $hostCorruptPol = Join-Path $tempRoot 'init-corrupt-policy'
    [System.IO.Directory]::CreateDirectory((Join-Path $hostCorruptPol '.ai-workspace/context')) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $hostCorruptPol '.ai-workspace/context/project-policy.json'), $utf8NoBom.GetBytes('{ "schemaVersion": "1.0", broken'))
    $rCorruptFail = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $hostCorruptPol, '-CollaborationMode', 'Solo')
    Assert-True ($rCorruptFail.ExitCode -ne 0 -and $rCorruptFail.Output -match 'PROJECT_POLICY_INVALID') 'init-host fails closed PROJECT_POLICY_INVALID on corrupted project-policy.json without -Force' $rCorruptFail.Output
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $hostCorruptPol '.ai-specs'))) 'PROJECT_POLICY_INVALID must not create .ai-specs directory'
    $rCorruptForce = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $hostCorruptPol, '-CollaborationMode', 'Solo', '-Force')
    Assert-True ($rCorruptForce.ExitCode -eq 0) 'init-host -Force recovers corrupted project-policy.json' $rCorruptForce.Output

    # 6c7. Round-13 regressions: Maven -pl -am transitive upstream Surefire scope, Gradle multi-module JDK fallbacks, Team .gitignore cleanup
    # 6c7-1. Transitive upstream reactor dependency lacking Surefire 3.x must force fallback for -Project game
    $amRoot = Join-Path $tempRoot 'pom-am-upstream-sf'
    [System.IO.Directory]::CreateDirectory((Join-Path $amRoot 'common')) | Out-Null
    [System.IO.Directory]::CreateDirectory((Join-Path $amRoot 'core')) | Out-Null
    [System.IO.Directory]::CreateDirectory((Join-Path $amRoot 'game')) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $amRoot 'pom.xml'), $utf8NoBom.GetBytes('<project><groupId>org.ex</groupId><artifactId>root</artifactId><packaging>pom</packaging><modules><module>common</module><module>core</module><module>game</module></modules></project>'))
    [System.IO.File]::WriteAllBytes((Join-Path $amRoot 'common/pom.xml'), $utf8NoBom.GetBytes('<project><groupId>org.ex</groupId><artifactId>common</artifactId></project>'))
    [System.IO.File]::WriteAllBytes((Join-Path $amRoot 'core/pom.xml'), $utf8NoBom.GetBytes('<project><groupId>org.ex</groupId><artifactId>core</artifactId><dependencies><dependency><groupId>org.ex</groupId><artifactId>common</artifactId></dependency></dependencies><build><plugins><plugin><artifactId>maven-surefire-plugin</artifactId><version>3.5.0</version></plugin></plugins></build></project>'))
    [System.IO.File]::WriteAllBytes((Join-Path $amRoot 'game/pom.xml'), $utf8NoBom.GetBytes('<project><groupId>org.ex</groupId><artifactId>game</artifactId><dependencies><dependency><groupId>${project.groupId}</groupId><artifactId>core</artifactId></dependency></dependencies><build><plugins><plugin><artifactId>maven-surefire-plugin</artifactId><version>3.5.0</version></plugin></plugins></build></project>'))
    $amAllDirs = @(Get-MavenModuleDirectories -RootDir $amRoot -ExplicitProject 'game')
    $amGameScope = @(Get-MavenSurefireScopeDirectories -RootDir $amRoot -ExplicitProject 'game' -AllModuleDirs $amAllDirs)
    Assert-True ($amGameScope.Count -eq 3) 'Get-MavenSurefireScopeDirectories walks transitive upstream reactor dependencies (game -> core -> common)' ($amGameScope -join ',')
    Assert-True (-not (Test-MavenPomDeclaresSurefire -ModuleDirs $amGameScope)) 'Upstream reactor dependency missing Surefire 3.x must trigger fallback for -Project game -am'

    # 6c7-2. External dependency sharing artifactId name must NOT pull unrelated sibling into scope
    $amExtRoot = Join-Path $tempRoot 'pom-am-ext-dep'
    [System.IO.Directory]::CreateDirectory((Join-Path $amExtRoot 'common')) | Out-Null
    [System.IO.Directory]::CreateDirectory((Join-Path $amExtRoot 'game')) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $amExtRoot 'pom.xml'), $utf8NoBom.GetBytes('<project><groupId>org.ex</groupId><artifactId>root</artifactId><packaging>pom</packaging><modules><module>common</module><module>game</module></modules></project>'))
    [System.IO.File]::WriteAllBytes((Join-Path $amExtRoot 'common/pom.xml'), $utf8NoBom.GetBytes('<project><groupId>org.ex</groupId><artifactId>common</artifactId></project>'))
    [System.IO.File]::WriteAllBytes((Join-Path $amExtRoot 'game/pom.xml'), $utf8NoBom.GetBytes('<project><groupId>org.ex</groupId><artifactId>game</artifactId><dependencies><dependency><groupId>com.thirdparty</groupId><artifactId>common</artifactId></dependency></dependencies><build><plugins><plugin><artifactId>maven-surefire-plugin</artifactId><version>3.5.0</version></plugin></plugins></build></project>'))
    $amExtAll = @(Get-MavenModuleDirectories -RootDir $amExtRoot -ExplicitProject 'game')
    $amExtScope = @(Get-MavenSurefireScopeDirectories -RootDir $amExtRoot -ExplicitProject 'game' -AllModuleDirs $amExtAll)
    Assert-True ($amExtScope.Count -eq 1 -and (Test-MavenPomDeclaresSurefire -ModuleDirs $amExtScope)) 'External dependency with different groupId must not match sibling reactor module' ($amExtScope -join ',')

    # 6c7-3. Gradle multi-module JDK fallback: buildSrc convention plugin, gradle/libs.versions.toml, and subproject build.gradle.kts
    $gradConvDir = Join-Path $tempRoot 'gradle-buildsrc-jdk'
    [System.IO.Directory]::CreateDirectory((Join-Path $gradConvDir 'buildSrc/src/main/kotlin')) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $gradConvDir 'settings.gradle.kts'), $utf8NoBom.GetBytes("rootProject.name = `"conv-game`"`n"))
    [System.IO.File]::WriteAllBytes((Join-Path $gradConvDir 'build.gradle.kts'), $utf8NoBom.GetBytes("// root build script delegates toolchain to buildSrc`n"))
    [System.IO.File]::WriteAllBytes((Join-Path $gradConvDir 'buildSrc/src/main/kotlin/java-conventions.gradle.kts'), $utf8NoBom.GetBytes("java { toolchain { languageVersion.set(JavaLanguageVersion.of(21)) } }`n"))
    if ([System.OperatingSystem]::IsWindows()) {
        $pwshPath = (Get-Process -Id $PID).Path
        [System.IO.File]::WriteAllText((Join-Path $gradConvDir 'gradlew.bat'), "@echo off`r`n`"$pwshPath`" -NoProfile -File `"$mockGradlePs`" %*`r`n")
    } else {
        $gw = Join-Path $gradConvDir 'gradlew'
        [System.IO.File]::WriteAllBytes($gw, $utf8NoBom.GetBytes("#!/usr/bin/env sh`npwsh -NoProfile -File `"$mockGradlePs`" `"`$@`"`n"))
        & chmod +x $gw
    }
    $rDocConv = Invoke-PwshScript -ScriptPath $doctorScript -Arguments @('-WorkspaceRoot', $gradConvDir) -EnvOverrides $mockJdkEnv
    Assert-True ($rDocConv.ExitCode -eq 0 -and $rDocConv.Output -match '\[PASS\] JDK Version Match' -and $rDocConv.Output -match 'buildSrc/src/main/kotlin/java-conventions\.gradle\.kts') 'doctor-stack resolves Gradle target JDK from buildSrc convention plugin' $rDocConv.Output
    $rInitConv = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $gradConvDir, '-CollaborationMode', 'Solo')
    Assert-True ($rInitConv.ExitCode -eq 0 -and ([System.IO.File]::ReadAllText((Join-Path $gradConvDir '.ai-workspace/context/project-summary.md'))) -match 'JDK 21') 'init-host resolves Gradle target JDK from buildSrc convention plugin' $rInitConv.Output

    $gradTomlDir = Join-Path $tempRoot 'gradle-toml-jdk'
    [System.IO.Directory]::CreateDirectory((Join-Path $gradTomlDir 'gradle')) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $gradTomlDir 'settings.gradle.kts'), $utf8NoBom.GetBytes("rootProject.name = `"toml-game`"`n"))
    [System.IO.File]::WriteAllBytes((Join-Path $gradTomlDir 'gradle/libs.versions.toml'), $utf8NoBom.GetBytes("[versions]`njava = `"21`"`n[libraries]`nguava = `"33.0.0`"`n"))
    if ([System.OperatingSystem]::IsWindows()) {
        $pwshPath = (Get-Process -Id $PID).Path
        [System.IO.File]::WriteAllText((Join-Path $gradTomlDir 'gradlew.bat'), "@echo off`r`n`"$pwshPath`" -NoProfile -File `"$mockGradlePs`" %*`r`n")
    } else {
        $gw = Join-Path $gradTomlDir 'gradlew'
        [System.IO.File]::WriteAllBytes($gw, $utf8NoBom.GetBytes("#!/usr/bin/env sh`npwsh -NoProfile -File `"$mockGradlePs`" `"`$@`"`n"))
        & chmod +x $gw
    }
    $rDocToml = Invoke-PwshScript -ScriptPath $doctorScript -Arguments @('-WorkspaceRoot', $gradTomlDir) -EnvOverrides $mockJdkEnv
    Assert-True ($rDocToml.ExitCode -eq 0 -and $rDocToml.Output -match '\[PASS\] JDK Version Match' -and $rDocToml.Output -match 'libs\.versions\.toml') 'doctor-stack resolves Gradle target JDK from gradle/libs.versions.toml' $rDocToml.Output
    $rInitToml = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $gradTomlDir, '-CollaborationMode', 'Solo')
    Assert-True ($rInitToml.ExitCode -eq 0 -and ([System.IO.File]::ReadAllText((Join-Path $gradTomlDir '.ai-workspace/context/project-summary.md'))) -match 'JDK 21') 'init-host resolves Gradle target JDK from gradle/libs.versions.toml' $rInitToml.Output

    $gradSubDir = Join-Path $tempRoot 'gradle-submod-jdk'
    [System.IO.Directory]::CreateDirectory((Join-Path $gradSubDir 'game')) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $gradSubDir 'settings.gradle'), $utf8NoBom.GetBytes("rootProject.name = 'sub-game'`ninclude ':game'`n"))
    [System.IO.File]::WriteAllBytes((Join-Path $gradSubDir 'game/build.gradle.kts'), $utf8NoBom.GetBytes("kotlin { jvmToolchain(21) }`n"))
    if ([System.OperatingSystem]::IsWindows()) {
        $pwshPath = (Get-Process -Id $PID).Path
        [System.IO.File]::WriteAllText((Join-Path $gradSubDir 'gradlew.bat'), "@echo off`r`n`"$pwshPath`" -NoProfile -File `"$mockGradlePs`" %*`r`n")
    } else {
        $gw = Join-Path $gradSubDir 'gradlew'
        [System.IO.File]::WriteAllBytes($gw, $utf8NoBom.GetBytes("#!/usr/bin/env sh`npwsh -NoProfile -File `"$mockGradlePs`" `"`$@`"`n"))
        & chmod +x $gw
    }
    $rDocSub = Invoke-PwshScript -ScriptPath $doctorScript -Arguments @('-WorkspaceRoot', $gradSubDir) -EnvOverrides $mockJdkEnv
    Assert-True ($rDocSub.ExitCode -eq 0 -and $rDocSub.Output -match '\[PASS\] JDK Version Match' -and $rDocSub.Output -match 'game/build\.gradle\.kts') 'doctor-stack resolves Gradle target JDK from included subproject build script' $rDocSub.Output
    $rInitSub = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $gradSubDir, '-CollaborationMode', 'Solo')
    Assert-True ($rInitSub.ExitCode -eq 0 -and ([System.IO.File]::ReadAllText((Join-Path $gradSubDir '.ai-workspace/context/project-summary.md'))) -match 'JDK 21') 'init-host resolves Gradle target JDK from included subproject build script' $rInitSub.Output

    # 6c7-4. Team .gitignore omits redundant .ai-workspace/.runtime/ and .ai-specs/.runtime/, and Solo->Team -Force cleans them
    Assert-True (($teamGitignore -notmatch '(?m)^\.ai-workspace/\.runtime/?$') -and ($teamGitignore -notmatch '(?m)^\.ai-specs/\.runtime/?$')) 'Team .gitignore omits redundant .runtime sub-entries when whole dirs are ignored' $teamGitignore
    Assert-True (($switchedGi -notmatch '(?m)^\.ai-workspace/\.runtime/?$') -and ($switchedGi -notmatch '(?m)^\.ai-specs/\.runtime/?$')) 'Solo->Team -Force removes redundant .runtime sub-entries' $switchedGi

    # 6c8. Round-16 regressions: Gradle slash-path -Project normalization, Windows wrapper commands in project-tooling.md, Groovy multiline include in doctor-stack.ps1
    $gradNestedDir = Join-Path $tempRoot 'gradle-nested-slash'
    [System.IO.Directory]::CreateDirectory((Join-Path $gradNestedDir 'services/game')) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $gradNestedDir 'settings.gradle'), $utf8NoBom.GetBytes("rootProject.name = 'nested-gradle'`ninclude ':services:core',`n  ':services:game'`n"))
    [System.IO.File]::WriteAllBytes((Join-Path $gradNestedDir 'services/game/build.gradle'), $utf8NoBom.GetBytes("java { toolchain { languageVersion = JavaLanguageVersion.of(21) } }`n"))
    $mockNestedGradlePs = Join-Path $gradNestedDir 'mock-nested-gradle.ps1'
    $mockNestedGradleBody = @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
$joined = $Rest -join ' '
if ($joined -match '--version') { Write-Output 'Gradle 8.10.2'; exit 0 }
[System.IO.File]::WriteAllText((Join-Path (Get-Location).Path 'nested-gradle-args.log'), ($Rest -join "`n"))
$resDir = Join-Path (Get-Location).Path 'services/game/build/test-results/test'
[System.IO.Directory]::CreateDirectory($resDir) | Out-Null
[System.IO.File]::WriteAllText((Join-Path $resDir 'TEST-org.example.NestedTest.xml'), '<testsuite tests="1" skipped="0" failures="0" errors="0"><testcase classname="org.example.NestedTest" name="works()"/></testsuite>')
exit 0
'@
    [System.IO.File]::WriteAllBytes($mockNestedGradlePs, $utf8NoBom.GetBytes($mockNestedGradleBody))
    if ([System.OperatingSystem]::IsWindows()) {
        $pwshPath = (Get-Process -Id $PID).Path
        [System.IO.File]::WriteAllText((Join-Path $gradNestedDir 'gradlew.bat'), "@echo off`r`n`"$pwshPath`" -NoProfile -File `"$mockNestedGradlePs`" %*`r`n")
    } else {
        $gw = Join-Path $gradNestedDir 'gradlew'
        [System.IO.File]::WriteAllBytes($gw, $utf8NoBom.GetBytes("#!/usr/bin/env sh`npwsh -NoProfile -File `"$mockNestedGradlePs`" `"`$@`"`n"))
        & chmod +x $gw
    }
    $rGradSlash = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $gradNestedDir, '-Project', 'services/game')
    $nestedArgsLog = [System.IO.File]::ReadAllText((Join-Path $gradNestedDir 'nested-gradle-args.log'))
    Assert-True ($rGradSlash.ExitCode -eq 0 -and $nestedArgsLog -match '(?m)^:services:game:test$') 'run-jvm-tests normalizes slash -Project services/game to :services:game:test for Gradle' $nestedArgsLog
    $rDocGroovyMulti = Invoke-PwshScript -ScriptPath $doctorScript -Arguments @('-WorkspaceRoot', $gradNestedDir) -EnvOverrides $mockJdkEnv
    Assert-True ($rDocGroovyMulti.ExitCode -eq 0 -and $rDocGroovyMulti.Output -match '\[PASS\] JDK Version Match' -and $rDocGroovyMulti.Output -match 'services/game/build\.gradle') 'doctor-stack parses Groovy multiline unparenthesized include for subproject JDK fallback' $rDocGroovyMulti.Output
    $mvnwToolingText = [System.IO.File]::ReadAllText((Join-Path $hostMvnw '.ai-workspace/context/project-tooling.md'))
    Assert-True ($mvnwToolingText -match '\./mvnw\.cmd') 'init-host uses detected ./mvnw.cmd in project-tooling.md when mvnw.cmd is present' $mvnwToolingText
    $rInitGradBat = Invoke-PwshScript -ScriptPath $initHostScript -Arguments @('-WorkspaceRoot', $gradNestedDir, '-CollaborationMode', 'Solo')
    $gradToolingText = [System.IO.File]::ReadAllText((Join-Path $gradNestedDir '.ai-workspace/context/project-tooling.md'))
    if ([System.OperatingSystem]::IsWindows()) {
        Assert-True ($rInitGradBat.ExitCode -eq 0 -and $gradToolingText -match '\./gradlew\.bat') 'init-host uses ./gradlew.bat in project-tooling.md on Windows when gradlew.bat is present' $gradToolingText
    } else {
        Assert-True ($rInitGradBat.ExitCode -eq 0 -and $gradToolingText -match '\./gradlew') 'init-host uses ./gradlew in project-tooling.md on POSIX' $gradToolingText
    }

    # 6c9. Round-17 regressions: Gradle leading/trailing slash -Project report discovery, stack-policy structuralConfig doc isolation, Gradle classes & T4 nextSteps hint
    $gradExplicitOnlyDir = Join-Path $tempRoot 'gradle-explicit-slash-only'
    [System.IO.Directory]::CreateDirectory((Join-Path $gradExplicitOnlyDir 'services/game')) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $gradExplicitOnlyDir 'settings.gradle'), $utf8NoBom.GetBytes("rootProject.name = 'explicit-only'`n"))
    $mockExplicitGradlePs = Join-Path $gradExplicitOnlyDir 'mock-explicit-gradle.ps1'
    [System.IO.File]::WriteAllBytes($mockExplicitGradlePs, $utf8NoBom.GetBytes($mockNestedGradleBody))
    if ([System.OperatingSystem]::IsWindows()) {
        $pwshPath = (Get-Process -Id $PID).Path
        [System.IO.File]::WriteAllText((Join-Path $gradExplicitOnlyDir 'gradlew.bat'), "@echo off`r`n`"$pwshPath`" -NoProfile -File `"$mockExplicitGradlePs`" %*`r`n")
    } else {
        $gw = Join-Path $gradExplicitOnlyDir 'gradlew'
        [System.IO.File]::WriteAllBytes($gw, $utf8NoBom.GetBytes("#!/usr/bin/env sh`npwsh -NoProfile -File `"$mockExplicitGradlePs`" `"`$@`"`n"))
        & chmod +x $gw
    }
    $rGradLeadTrailSlash = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $gradExplicitOnlyDir, '-Project', '/services/game/')
    Assert-True ($rGradLeadTrailSlash.ExitCode -eq 0) 'run-jvm-tests discovers Gradle JUnit XML reports when -Project has leading/trailing slashes (/services/game/)' $rGradLeadTrailSlash.Output
    $rGradBackslash = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $gradExplicitOnlyDir, '-Project', '\services\game\')
    Assert-True ($rGradBackslash.ExitCode -eq 0) 'run-jvm-tests discovers Gradle JUnit XML reports when -Project uses backslashes (\services\game\)' $rGradBackslash.Output

    $policyObj = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($stackPolicyPath))
    $mdDocDiff = "diff --git a/docs/guide.md b/docs/guide.md`n--- a/docs/guide.md`n+++ b/docs/guide.md`n@@ -1 +1,3 @@`n+Use @Table, @Column, @JsonProperty and serialVersionUID carefully.`n+Add <dependency> and <release>21</release> in Maven.`n"
    $pomMdDiff = "diff --git a/docs/pom.xml.md b/docs/pom.xml.md`n--- a/docs/pom.xml.md`n+++ b/docs/pom.xml.md`n@@ -1 +1,2 @@`n+<dependency><artifactId>demo</artifactId></dependency>`n"
    $pomRealDiff = "diff --git a/game/pom.xml b/game/pom.xml`n--- a/game/pom.xml`n+++ b/game/pom.xml`n@@ -1 +1,2 @@`n+  <dependency><artifactId>demo</artifactId></dependency>`n"
    $javaAnnoDiff = "diff --git a/game/src/Foo.java b/game/src/Foo.java`n--- a/game/src/Foo.java`n+++ b/game/src/Foo.java`n@@ -1 +1,2 @@`n+  @Column(name = `"gold`")`n"
    $mdHitStruct = $false
    foreach ($p in @($policyObj.riskPatterns.structuralConfig)) { if ($mdDocDiff -match $p) { $mdHitStruct = $true } }
    Assert-True (-not $mdHitStruct) 'stack-policy structuralConfig must not false-trigger on Markdown docs mentioning @Table or <dependency>' ''
    $pomMdHitStruct = $false
    foreach ($p in @($policyObj.riskPatterns.structuralConfig)) { if ($pomMdDiff -match $p) { $pomMdHitStruct = $true } }
    Assert-True (-not $pomMdHitStruct) 'stack-policy structuralConfig must not false-trigger on pom.xml.md docs' ''
    $pomRealHitStruct = $false
    foreach ($p in @($policyObj.riskPatterns.structuralConfig)) { if ($pomRealDiff -match $p) { $pomRealHitStruct = $true } }
    Assert-True $pomRealHitStruct 'stack-policy structuralConfig matches real pom.xml <dependency> addition' ''
    $javaAnnoHitCompat = $false
    foreach ($p in @($policyObj.riskPatterns.compatConcurrency)) { if ($javaAnnoDiff -match $p) { $javaAnnoHitCompat = $true } }
    Assert-True $javaAnnoHitCompat 'stack-policy compatConcurrency matches JPA/Jackson annotations in code diff' ''

    $gradVcText = [System.IO.File]::ReadAllText((Join-Path $gradNestedDir '.ai-workspace/context/verification-commands.json'))
    Assert-True (($gradVcText -match '\bclasses\b') -and ($gradVcText -notmatch '\bcompileJava\b')) 'init-host generates Gradle classes task instead of compileJava in verification-commands.json' $gradVcText
    Assert-True (($gradToolingText -match '\bclasses\b') -and ($gradToolingText -notmatch '\bcompileJava\b')) 'init-host generates Gradle classes task instead of compileJava in project-tooling.md' $gradToolingText
    $initGradJson = $rInitGradBat.Output | ConvertFrom-Json
    Assert-True ((@($initGradJson.nextSteps) -join "`n") -match 'tierGates\.T4\.requiredBatches') 'init-host nextSteps reminds user about optional T4 gate configuration' ($rInitGradBat.Output)

    # 6c10. Round-18 regressions: Gradle structuralConfig rules, Gradle !ExcludeTest fail-fast, custom projectDir fallback scan, Generic JVM nextSteps hint, defect-catalog host-neutrality
    $gradleBuildDiff = "diff --git a/game/build.gradle.kts b/game/build.gradle.kts`n--- a/game/build.gradle.kts`n+++ b/game/build.gradle.kts`n@@ -1 +1,2 @@`n+implementation(`"io.netty:netty-all:4.1`")`n"
    $gradleCatalogDiff = "diff --git a/gradle/libs.versions.toml b/gradle/libs.versions.toml`n+++ b/gradle/libs.versions.toml`n+netty = `"4.1`"`n"
    $gradleDocMentionDiff = "diff --git a/docs/setup.md b/docs/setup.md`n+++ b/docs/setup.md`n+Edit build.gradle.kts or gradle.properties to set JDK 21.`n"
    $hitGradBuild = $false; $hitGradCatalog = $false; $hitGradDoc = $false
    foreach ($p in @($policyObj.riskPatterns.structuralConfig)) {
        if ($gradleBuildDiff -match $p) { $hitGradBuild = $true }
        if ($gradleCatalogDiff -match $p) { $hitGradCatalog = $true }
        if ($gradleDocMentionDiff -match $p) { $hitGradDoc = $true }
    }
    Assert-True $hitGradBuild 'stack-policy structuralConfig matches Gradle build.gradle.kts diff' ''
    Assert-True $hitGradCatalog 'stack-policy structuralConfig matches gradle/libs.versions.toml diff' ''
    Assert-True (-not $hitGradDoc) 'stack-policy structuralConfig does not false-trigger on Markdown mentioning build.gradle.kts' ''

    $rGradNeg = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $gradExplicitOnlyDir, '-Test', '!SlowTest')
    Assert-True ($rGradNeg.ExitCode -ne 0 -and $rGradNeg.Output -match 'GRADLE_EXCLUDE_SELECTOR_UNSUPPORTED') 'run-jvm-tests fails fast on unsupported Gradle !ExcludeTest selector' $rGradNeg.Output

    # Custom projectDir Gradle layout (settings.gradle maps :custom to external-sub/custom-mod) discovered via fallback scan when -Project omitted
    $gradCustomDir = Join-Path $tempRoot 'gradle-custom-projectdir'
    [System.IO.Directory]::CreateDirectory((Join-Path $gradCustomDir 'custom-layout/mod-a')) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $gradCustomDir 'settings.gradle'), $utf8NoBom.GetBytes("rootProject.name = 'custom-dir'`ninclude ':mod-a'`nproject(':mod-a').projectDir = file('custom-layout/mod-a')`n"))
    $mockCustomGradlePs = Join-Path $gradCustomDir 'mock-custom-gradle.ps1'
    $mockCustomGradleBody = @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
$resDir = Join-Path (Get-Location).Path 'custom-layout/mod-a/build/test-results/test'
[System.IO.Directory]::CreateDirectory($resDir) | Out-Null
[System.IO.File]::WriteAllText((Join-Path $resDir 'TEST-org.example.CustomDirTest.xml'), '<testsuite tests="1" skipped="0" failures="0" errors="0"><testcase classname="org.example.CustomDirTest" name="works()"/></testsuite>')
exit 0
'@
    [System.IO.File]::WriteAllBytes($mockCustomGradlePs, $utf8NoBom.GetBytes($mockCustomGradleBody))
    if ([System.OperatingSystem]::IsWindows()) {
        $pwshPath = (Get-Process -Id $PID).Path
        [System.IO.File]::WriteAllText((Join-Path $gradCustomDir 'gradlew.bat'), "@echo off`r`n`"$pwshPath`" -NoProfile -File `"$mockCustomGradlePs`" %*`r`n")
    } else {
        $gw = Join-Path $gradCustomDir 'gradlew'
        [System.IO.File]::WriteAllBytes($gw, $utf8NoBom.GetBytes("#!/usr/bin/env sh`npwsh -NoProfile -File `"$mockCustomGradlePs`" `"`$@`"`n"))
        & chmod +x $gw
    }
    $rGradCustom = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $gradCustomDir)
    Assert-True ($rGradCustom.ExitCode -eq 0 -and $rGradCustom.Output -match 'JVM_TESTS_PASS: tool=gradle') 'run-jvm-tests discovers Gradle JUnit XML in custom projectDir via fallback scan' $rGradCustom.Output

    $emptyJvmJson = $rTeamSub.Output | ConvertFrom-Json
    Assert-True ((@($emptyJvmJson.nextSteps) -join "`n") -match 'No pom\.xml or build\.gradle') 'init-host nextSteps warns when empty Generic JVM repo defaults to Maven commands' $rTeamSub.Output
    $defectCatText = [System.IO.File]::ReadAllText((Join-Path $repoRoot 'rules/defect-catalog.md'))
    Assert-True (-not $defectCatText.Contains('logic-audit-game-server.md')) 'defect-catalog.md does not reference legacy host filename logic-audit-game-server.md' ''

    # 6c11. Round-19 regressions: custom projectDir + explicit -Project, strict Gradle filename boundary in structuralConfig, doctor-stack missing javac on unversioned pom.xml
    $rGradCustomExplicit = Invoke-PwshScript -ScriptPath $runnerScript -Arguments @('-WorkspaceRoot', $gradCustomDir, '-Project', 'mod-a')
    Assert-True ($rGradCustomExplicit.ExitCode -eq 0 -and $rGradCustomExplicit.Output -match 'JVM_TESTS_PASS: tool=gradle') 'run-jvm-tests discovers Gradle JUnit XML when -Project targets custom projectDir' $rGradCustomExplicit.Output

    $sampleGradleDiff = "diff --git a/docs/sample-build.gradle b/docs/sample-build.gradle`n+++ b/docs/sample-build.gradle`n+plugins {}`n"
    $fooSettingsDiff = "diff --git a/foo-settings.gradle.kts b/foo-settings.gradle.kts`n+++ b/foo-settings.gradle.kts`n+include(`":a`")`n"
    $hitSampleGrad = $false; $hitFooSettings = $false
    foreach ($p in @($policyObj.riskPatterns.structuralConfig)) {
        if ($sampleGradleDiff -match $p) { $hitSampleGrad = $true }
        if ($fooSettingsDiff -match $p) { $hitFooSettings = $true }
    }
    Assert-True (-not $hitSampleGrad) 'stack-policy structuralConfig must not match docs/sample-build.gradle' ''
    Assert-True (-not $hitFooSettings) 'stack-policy structuralConfig must not match foo-settings.gradle.kts' ''

    $unverPomDir = Join-Path $tempRoot 'unversioned-pom-no-jdk'
    [System.IO.Directory]::CreateDirectory($unverPomDir) | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $unverPomDir 'pom.xml'), $utf8NoBom.GetBytes('<project><artifactId>no-jdk-ver</artifactId></project>'))
    $rDocNoJdk = Invoke-PwshScript -ScriptPath $doctorScript -Arguments @('-WorkspaceRoot', $unverPomDir) -EnvOverrides @{ JAVA_HOME = (Join-Path $tempRoot 'nonexistent-jdk-home') }
    Assert-True ($rDocNoJdk.ExitCode -ne 0 -and $rDocNoJdk.Output -match '\[FAIL\] JDK Version Match\s+JDK_UNAVAILABLE' -and $rDocNoJdk.Output -notmatch 'active javac=JDK\s*$') 'doctor-stack fails JDK Version Match when javac is unavailable on unversioned pom.xml' $rDocNoJdk.Output

    # 6d. 与 L1 agent-sop Schema & check-workspace-base.ps1 端到端联动校验
    if ($null -ne $l1SopRoot) {
        $checkBaseScript = Join-Path $l1SopRoot 'scripts/check-workspace-base.ps1'
        foreach ($pair in @(@{ Name = 'Team'; Dir = $hostTeam }, @{ Name = 'Solo'; Dir = $hostSolo })) {
            $stackTargetDir = Join-Path $pair.Dir '.ai-stack'
            [System.IO.Directory]::CreateDirectory($stackTargetDir) | Out-Null
            Copy-Item -LiteralPath $stackPolicyPath -Destination (Join-Path $stackTargetDir 'stack-policy.json') -Force

            $rBase = Invoke-PwshScript -ScriptPath $checkBaseScript -Arguments @('-WorkspaceRoot', $pair.Dir, '-SkipVerify')
            Assert-True ($rBase.ExitCode -eq 0) "L1 check-workspace-base.ps1 passes on $($pair.Name) host scaffold" $rBase.Output
        }
    }
    # 6e. L2 零缺陷门禁与夜间万级种子模糊编排脚本自测
    $zeroBugGatesTest = Join-Path $PSScriptRoot 'zero-bug-gates.tests.ps1'
    $rZeroBugGates = Invoke-PwshScript -ScriptPath $zeroBugGatesTest
    Assert-True ($rZeroBugGates.ExitCode -eq 0 -and $rZeroBugGates.Output -match 'L2_ZERO_BUG_GATES_TESTS_PASS') 'L2 zero-bug gate & nightly fuzzing self-tests pass' $rZeroBugGates.Output
} finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Output ""
Write-Output ("SUMMARY: passed={0} failed={1}" -f $script:Passed, $script:Failed)
if ($script:Failed -gt 0) {
    foreach ($f in $script:FailureMessages) {
        [Console]::Error.WriteLine("FAILED: $f")
    }
    exit 1
}
exit 0
