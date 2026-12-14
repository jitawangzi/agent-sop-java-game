#requires -Version 7.0
<#
.SYNOPSIS
    通用 JVM（Maven 单/多模块 & Gradle）测试执行器与防假绿门禁。
.DESCRIPTION
    1. 自动识别单模块 Maven、多模块嵌套 Maven reactor 与 Gradle（优先使用 gradlew/gradlew.bat）；
    2. Maven 模式自动优先探测宿主 mvnw.cmd/mvnw（回退 PATH 中的 mvn），强制破除 pom.xml 中的 <skipTests>true</skipTests>
       （传递 -DskipTests=false -Dmaven.test.skip=false）；若宿主 POM 已显式声明 maven-surefire-plugin 则默认继承宿主配置
       （执行 surefire:test），未声明时自动回退至支持 JUnit 5 的 Surefire 3.5.2，亦可随时通过 -SurefireVersion 显式指定；
    3. Gradle 模式强制传递 --rerun-tasks，避免 UP-TO-DATE / 缓存命中造成的假绿；
    4. 构建前后快照报告时间戳，严格拒绝零执行、过期报告、跳过用例、清单缺失与拼错的 -Test 选择器。
.PARAMETER WorkspaceRoot
    宿主项目根目录；默认在 .ai-stack/scripts 下自动解析为宿主根，否则取当前工作目录。
.PARAMETER BuildTool
    构建工具选择：Auto（默认自动探测）、Maven 或 Gradle。
.PARAMETER Project
    可选子模块名（Maven 传给 -pl <module> -am；Gradle 映射为 :<module>:test）。
.PARAMETER Test
    可选测试选择器（Maven 传给 -Dtest=...；Gradle 拆分为 --tests ...）。
.PARAMETER ExpectedTestsFile
    可选 JSON 预期测试清单路径，逐项校验完整类名或完整类名#方法名在本轮真实执行且未跳过。
.PARAMETER SurefireVersion
    可选 Maven Surefire 插件版本；留空时若宿主 POM 已声明 maven-surefire-plugin 则沿用宿主配置（surefire:test），否则回退 3.5.2。
.PARAMETER MavenExecutable
    可选 Maven 可执行程序路径；留空时自动优先使用宿主根目录 mvnw.cmd / mvnw，回退到 PATH 中的 mvn。
.PARAMETER GradleExecutable
    可选 Gradle 可执行程序路径；省略时自动优先使用宿主根目录 gradlew.bat / gradlew，回退到 PATH 中的 gradle。
.PARAMETER ExtraArgs
    可选透传给 Maven 或 Gradle 的附加参数数组。
#>
[CmdletBinding()]
param(
    [string]$WorkspaceRoot = '',

    [ValidateSet('Auto', 'Maven', 'Gradle')]
    [string]$BuildTool = 'Auto',

    [string]$Project = '',

    [string]$Test = '',

    [string]$ExpectedTestsFile = '',

    [string]$SurefireVersion = '',

    [string]$MavenExecutable = '',

    [string]$GradleExecutable = '',

    [string[]]$ExtraArgs = @()
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'jvm-test-evidence.ps1')

function Resolve-JvmWorkspaceRoot {
    param([string]$ExplicitRoot)
    if (-not [string]::IsNullOrWhiteSpace($ExplicitRoot)) {
        return [System.IO.Path]::GetFullPath($ExplicitRoot)
    }
    $stackCandidate = Split-Path -Parent $PSScriptRoot
    if ((Split-Path -Leaf $stackCandidate) -ieq '.ai-stack') {
        return [System.IO.Path]::GetFullPath((Split-Path -Parent $stackCandidate))
    }
    return [System.IO.Path]::GetFullPath((Get-Location).Path)
}

function Resolve-JvmBuildTool {
    param(
        [string]$RootDir,
        [string]$RequestedTool
    )
    if ($RequestedTool -ne 'Auto') {
        return $RequestedTool
    }
    if (Test-Path -LiteralPath (Join-Path $RootDir 'pom.xml') -PathType Leaf) {
        return 'Maven'
    }
    foreach ($marker in @('build.gradle', 'build.gradle.kts', 'settings.gradle', 'settings.gradle.kts', 'gradlew.bat', 'gradlew')) {
        if (Test-Path -LiteralPath (Join-Path $RootDir $marker) -PathType Leaf) {
            return 'Gradle'
        }
    }
    throw "JVM_BUILD_TOOL_NOT_FOUND: 在 '$RootDir' 未找到 pom.xml 或 Gradle 构建文件。"
}

function Get-MavenModuleDirectories {
    param(
        [string]$RootDir,
        [string]$ExplicitProject
    )
    $visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $queue = [System.Collections.Generic.Queue[string]]::new()
    $ordered = [System.Collections.Generic.List[string]]::new()

    $normRoot = [System.IO.Path]::GetFullPath($RootDir)
    [void]$visited.Add($normRoot)
    $queue.Enqueue($normRoot)

    # 显式 -Project 可能指向未在默认 profile 声明的子模块，一并纳入报告扫描范围。
    if (-not [string]::IsNullOrWhiteSpace($ExplicitProject)) {
        foreach ($projToken in ($ExplicitProject -split ',')) {
            $trimmed = $projToken.Trim().TrimStart(':')
            if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith('!')) { continue }
            $projDir = [System.IO.Path]::GetFullPath((Join-Path $normRoot $trimmed))
            if ((Test-Path -LiteralPath $projDir -PathType Container) -and $visited.Add($projDir)) {
                $queue.Enqueue($projDir)
            }
        }
    }

    while ($queue.Count -gt 0) {
        $dir = $queue.Dequeue()
        $ordered.Add($dir)
        $pomPath = Join-Path $dir 'pom.xml'
        if (-not (Test-Path -LiteralPath $pomPath -PathType Leaf)) { continue }
        try {
            [xml]$pom = [System.IO.File]::ReadAllText($pomPath)
        } catch {
            Write-Warning "无法解析 $pomPath 中的嵌套模块声明: $($_.Exception.Message)"
            continue
        }
        $moduleNodes = $pom.SelectNodes('//*[local-name()="modules"]/*[local-name()="module"]')
        foreach ($node in $moduleNodes) {
            $relMod = ([string]$node.InnerText).Trim()
            if ([string]::IsNullOrWhiteSpace($relMod)) { continue }
            $childDir = [System.IO.Path]::GetFullPath((Join-Path $dir $relMod))
            if ((Test-Path -LiteralPath $childDir -PathType Container) -and $visited.Add($childDir)) {
                $queue.Enqueue($childDir)
            }
        }
    }

    return $ordered.ToArray()
}

function Resolve-MavenExecutablePath {
    param(
        [string]$RootDir,
        [string]$ExplicitExecutable
    )
    if (-not [string]::IsNullOrWhiteSpace($ExplicitExecutable)) {
        return $ExplicitExecutable
    }
    $wrapperNames = if ([System.OperatingSystem]::IsWindows()) {
        @('mvnw.cmd', 'mvnw.bat')
    } else {
        @('mvnw')
    }
    foreach ($name in $wrapperNames) {
        $candidate = Join-Path $RootDir $name
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }
    $cmd = Get-Command 'mvn' -ErrorAction SilentlyContinue
    if ($null -ne $cmd) {
        return $cmd.Source
    }
    return 'mvn'
}

function Get-MavenSurefireScopeDirectories {
    param(
        [string]$RootDir,
        [string]$ExplicitProject,
        [string[]]$AllModuleDirs
    )
    $normRoot = [System.IO.Path]::GetFullPath($RootDir)
    if ([string]::IsNullOrWhiteSpace($ExplicitProject)) {
        return $AllModuleDirs
    }
    $scope = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if ($seen.Add($normRoot)) { $scope.Add($normRoot) }
    foreach ($projToken in ($ExplicitProject -split ',')) {
        $trimmed = $projToken.Trim().TrimStart(':')
        if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith('!')) { continue }
        $projDir = [System.IO.Path]::GetFullPath((Join-Path $normRoot $trimmed))
        if (Test-Path -LiteralPath $projDir -PathType Container) {
            # Walk up from target module to RootDir so intermediate parent POMs are included, excluding unrelated siblings.
            $cur = $projDir
            while ($cur -and $cur.StartsWith($normRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
                if ($seen.Add($cur)) { $scope.Add($cur) }
                if ($cur.Equals($normRoot, [System.StringComparison]::OrdinalIgnoreCase)) { break }
                $parent = Split-Path -Parent $cur
                if ($parent -eq $cur) { break }
                $cur = $parent
            }
        }
    }
    return $scope.ToArray()
}

function Test-MavenPomDeclaresSurefire {
    param([string[]]$ModuleDirs)
    $parsedPoms = [System.Collections.Generic.List[object]]::new()
    $mergedProps = @{}
    $managedMajors = [System.Collections.Generic.List[int]]::new()

    $pmXPath = '/*[local-name()="project"]/*[local-name()="build"]/*[local-name()="pluginManagement"]/*[local-name()="plugins"]/*[local-name()="plugin"][*[local-name()="artifactId" and normalize-space(text())="maven-surefire-plugin"]]'
    $activeXPath = '/*[local-name()="project"]/*[local-name()="build"]/*[local-name()="plugins"]/*[local-name()="plugin"][*[local-name()="artifactId" and normalize-space(text())="maven-surefire-plugin"]]'

    foreach ($dir in $ModuleDirs) {
        $pomPath = Join-Path $dir 'pom.xml'
        if (-not (Test-Path -LiteralPath $pomPath -PathType Leaf)) { continue }
        try {
            [xml]$pom = [System.IO.File]::ReadAllText($pomPath)
            $props = @{}
            foreach ($pn in $pom.SelectNodes('/*[local-name()="project"]/*[local-name()="properties"]/*')) {
                $val = ([string]$pn.InnerText).Trim()
                $props[$pn.LocalName] = $val
                if (-not $mergedProps.ContainsKey($pn.LocalName)) {
                    $mergedProps[$pn.LocalName] = $val
                }
            }
            $parsedPoms.Add([pscustomobject]@{ Pom = $pom; Props = $props })
        } catch {
            continue
        }
    }

    # Pass 1: collect explicit <pluginManagement> Surefire major versions across parent/module POMs.
    $hasUnresolvedManaged = $false
    foreach ($entry in $parsedPoms) {
        $pmNodes = $entry.Pom.SelectNodes($pmXPath)
        if ($null -eq $pmNodes) { continue }
        foreach ($node in $pmNodes) {
            $verNode = $node.SelectSingleNode('*[local-name()="version"]')
            $verText = if ($null -ne $verNode) { ([string]$verNode.InnerText).Trim() } else { '' }
            if ($verText -match '^\$\{([^}]+)\}$') {
                $propKey = $Matches[1]
                if ($entry.Props.ContainsKey($propKey)) { $verText = $entry.Props[$propKey] }
                elseif ($mergedProps.ContainsKey($propKey)) { $verText = $mergedProps[$propKey] }
            }
            if ($verText -match '^(\d+)(?:\.|$)') {
                $managedMajors.Add([int]$Matches[1])
            } elseif (-not [string]::IsNullOrWhiteSpace($verText)) {
                $hasUnresolvedManaged = $true
            }
        }
    }
    $hasManagedV3Plus = (@($managedMajors | Where-Object { $_ -ge 3 }).Count -gt 0) -or $hasUnresolvedManaged

    # Pass 2: check active <build>/<plugins> first, then <build>/<pluginManagement>/<plugins>.
    # Do NOT match unactivated <profiles>, legacy Surefire 2.x, or versionless <plugin> without managed >= 3
    # (which would silently fall back to Maven 3 Super POM Surefire 2.12.4 and break JUnit 5).
    foreach ($entry in $parsedPoms) {
        $activeNodes = $entry.Pom.SelectNodes($activeXPath)
        if ($null -eq $activeNodes) { continue }
        foreach ($node in $activeNodes) {
            $verNode = $node.SelectSingleNode('*[local-name()="version"]')
            $verText = if ($null -ne $verNode) { ([string]$verNode.InnerText).Trim() } else { '' }
            if ($verText -match '^\$\{([^}]+)\}$') {
                $propKey = $Matches[1]
                if ($entry.Props.ContainsKey($propKey)) { $verText = $entry.Props[$propKey] }
                elseif ($mergedProps.ContainsKey($propKey)) { $verText = $mergedProps[$propKey] }
            }
            if ([string]::IsNullOrWhiteSpace($verText)) {
                if ($hasManagedV3Plus) {
                    return $true
                }
                continue
            }
            if ($verText -match '^(\d+)(?:\.|$)') {
                if ([int]$Matches[1] -ge 3) { return $true }
                continue
            }
            # Unresolved property expression in version: assume host/parent manages it.
            return $true
        }
    }

    if ($hasManagedV3Plus) {
        return $true
    }
    return $false
}

function Get-MavenSurefireReports {
    param([string[]]$ModuleDirs)
    $files = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
    foreach ($dir in $ModuleDirs) {
        $reportDir = Join-Path $dir 'target/surefire-reports'
        if (Test-Path -LiteralPath $reportDir -PathType Container) {
            foreach ($f in (Get-ChildItem -LiteralPath $reportDir -File -Filter 'TEST-*.xml' -ErrorAction SilentlyContinue)) {
                $files.Add($f)
            }
        }
    }
    return $files.ToArray()
}

function Resolve-GradleExecutablePath {
    param(
        [string]$RootDir,
        [string]$ExplicitExecutable
    )
    if (-not [string]::IsNullOrWhiteSpace($ExplicitExecutable)) {
        return $ExplicitExecutable
    }
    $wrapperNames = if ([System.OperatingSystem]::IsWindows()) {
        @('gradlew.bat')
    } else {
        @('gradlew')
    }
    foreach ($name in $wrapperNames) {
        $candidate = Join-Path $RootDir $name
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }
    $cmd = Get-Command 'gradle' -ErrorAction SilentlyContinue
    if ($null -ne $cmd) {
        return $cmd.Source
    }
    throw "GRADLE_EXECUTABLE_NOT_FOUND: 未在 '$RootDir' 找到 gradlew/gradlew.bat，且 PATH 中无 gradle。"
}

function Get-GradleSubprojectDirectories {
    param(
        [string]$RootDir,
        [string]$ExplicitProject
    )
    $dirs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $normRoot = [System.IO.Path]::GetFullPath($RootDir)
    [void]$dirs.Add($normRoot)

    foreach ($settingsName in @('settings.gradle', 'settings.gradle.kts')) {
        $settingsPath = Join-Path $normRoot $settingsName
        if (-not (Test-Path -LiteralPath $settingsPath -PathType Leaf)) { continue }
        $raw = [System.IO.File]::ReadAllText($settingsPath)
        # Strip block comments (/* ... */) and line comments (// ...) before parsing include statements.
        $noComments = [regex]::Replace($raw, '(?s)/\*.*?\*/', '')
        $noComments = [regex]::Replace($noComments, '(?m)//[^\r\n]*', '')
        $argLists = [System.Collections.Generic.List[string]]::new()
        foreach ($m in [regex]::Matches($noComments, '(?s)\binclude\s*\(([^)]+)\)')) {
            $argLists.Add($m.Groups[1].Value)
        }
        foreach ($m in [regex]::Matches($noComments, '(?m)\binclude(?!\s*\()\s+([^\r\n]+)')) {
            $argLists.Add($m.Groups[1].Value)
        }
        foreach ($argList in $argLists) {
            foreach ($tokenMatch in [regex]::Matches($argList, '[''"]([^''"]+)[''"]')) {
                $subName = $tokenMatch.Groups[1].Value.Trim().TrimStart(':')
                if ([string]::IsNullOrWhiteSpace($subName)) { continue }
                $relPath = $subName -replace ':', [System.IO.Path]::DirectorySeparatorChar
                $subDir = [System.IO.Path]::GetFullPath((Join-Path $normRoot $relPath))
                if (Test-Path -LiteralPath $subDir -PathType Container) {
                    [void]$dirs.Add($subDir)
                }
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($ExplicitProject)) {
        foreach ($p in ($ExplicitProject -split ',')) {
            $clean = $p.Trim().TrimStart(':')
            if ([string]::IsNullOrWhiteSpace($clean)) { continue }
            $relPath = $clean -replace ':', [System.IO.Path]::DirectorySeparatorChar
            $subDir = [System.IO.Path]::GetFullPath((Join-Path $normRoot $relPath))
            if (Test-Path -LiteralPath $subDir -PathType Container) {
                [void]$dirs.Add($subDir)
            }
        }
    }

    return @($dirs)
}

function Get-GradleTestReports {
    param([string[]]$ProjectDirs)
    $files = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($dir in $ProjectDirs) {
        $resultsRoot = Join-Path $dir 'build/test-results'
        if (-not (Test-Path -LiteralPath $resultsRoot -PathType Container)) { continue }
        foreach ($f in (Get-ChildItem -LiteralPath $resultsRoot -Recurse -File -Filter 'TEST-*.xml' -ErrorAction SilentlyContinue)) {
            if ($seen.Add($f.FullName)) {
                $files.Add($f)
            }
        }
    }
    return $files.ToArray()
}

$hostRoot = Resolve-JvmWorkspaceRoot -ExplicitRoot $WorkspaceRoot
if (-not (Test-Path -LiteralPath $hostRoot -PathType Container)) {
    throw "JVM_WORKSPACE_MISSING: 宿主目录不存在: $hostRoot"
}

$resolvedExpectedTestsFile = $ExpectedTestsFile
if (-not [string]::IsNullOrWhiteSpace($resolvedExpectedTestsFile) -and -not [System.IO.Path]::IsPathRooted($resolvedExpectedTestsFile)) {
    $candidateInHost = Join-Path $hostRoot $resolvedExpectedTestsFile
    if (Test-Path -LiteralPath $candidateInHost -PathType Leaf) {
        $resolvedExpectedTestsFile = $candidateInHost
    }
}
$expectedTests = @(Read-ExpectedJvmTests -Path $resolvedExpectedTestsFile)
$tool = Resolve-JvmBuildTool -RootDir $hostRoot -RequestedTool $BuildTool

if ($tool -eq 'Maven') {
    $mavenCmd = Resolve-MavenExecutablePath -RootDir $hostRoot -ExplicitExecutable $MavenExecutable
    $moduleDirs = @(Get-MavenModuleDirectories -RootDir $hostRoot -ExplicitProject $Project)
    $surefireScopeDirs = @(Get-MavenSurefireScopeDirectories -RootDir $hostRoot -ExplicitProject $Project -AllModuleDirs $moduleDirs)
    $before = @{}
    foreach ($file in (Get-MavenSurefireReports -ModuleDirs $moduleDirs)) {
        $before[$file.FullName] = $file.LastWriteTimeUtc.Ticks
    }

    $surefireGoal = ''
    $surefireDisplay = ''
    if (-not [string]::IsNullOrWhiteSpace($SurefireVersion)) {
        $surefireGoal = "org.apache.maven.plugins:maven-surefire-plugin:${SurefireVersion}:test"
        $surefireDisplay = $SurefireVersion
    } elseif (Test-MavenPomDeclaresSurefire -ModuleDirs $surefireScopeDirs) {
        $surefireGoal = 'surefire:test'
        $surefireDisplay = 'pom-managed'
    } else {
        $fallbackSurefire = '3.5.2'
        $surefireGoal = "org.apache.maven.plugins:maven-surefire-plugin:${fallbackSurefire}:test"
        $surefireDisplay = "$fallbackSurefire(fallback)"
    }

    $mavenArgs = [System.Collections.Generic.List[string]]::new()
    foreach ($a in @(
        '-B',
        '-DskipTests=false',
        '-Dmaven.test.skip=false',
        '-Dsurefire.skip=false',
        '-Dsurefire.skipExec=false',
        '-Dsurefire.failIfNoSpecifiedTests=false',
        '-DfailIfNoTests=false'
    )) {
        $mavenArgs.Add($a)
    }
    if (-not [string]::IsNullOrWhiteSpace($Project)) {
        $mavenArgs.Add('-pl')
        $mavenArgs.Add($Project)
        $mavenArgs.Add('-am')
    }
    if (-not [string]::IsNullOrWhiteSpace($Test)) {
        $mavenArgs.Add("-Dtest=$Test")
    }
    $mavenArgs.Add('test-compile')
    $mavenArgs.Add($surefireGoal)
    foreach ($extra in $ExtraArgs) {
        if (-not [string]::IsNullOrWhiteSpace($extra)) {
            $mavenArgs.Add($extra)
        }
    }

    Push-Location $hostRoot
    try {
        & $mavenCmd @mavenArgs
        $exitCode = $LASTEXITCODE
        if ($null -eq $exitCode) { $exitCode = 0 }
        if ($exitCode -ne 0) {
            exit $exitCode
        }
        $afterReports = @(Get-MavenSurefireReports -ModuleDirs $moduleDirs)
        $evidence = Assert-JvmTestEvidence `
            -ReportFiles $afterReports `
            -Before $before `
            -ExpectedTests $expectedTests `
            -RequestedTestSelector $Test
        Write-Output ("JVM_TESTS_PASS: tool=maven executed={0} reports={1} expected={2} surefire={3} selector={4} project={5}" -f `
            $evidence.Executed, $evidence.Reports, $evidence.Expected, $surefireDisplay, $Test, $Project)
    } finally {
        Pop-Location
    }
} else {
    $gradleCmd = Resolve-GradleExecutablePath -RootDir $hostRoot -ExplicitExecutable $GradleExecutable
    $projectDirs = @(Get-GradleSubprojectDirectories -RootDir $hostRoot -ExplicitProject $Project)
    $before = @{}
    foreach ($file in (Get-GradleTestReports -ProjectDirs $projectDirs)) {
        $before[$file.FullName] = $file.LastWriteTimeUtc.Ticks
    }

    $gradleArgs = [System.Collections.Generic.List[string]]::new()
    if (-not [string]::IsNullOrWhiteSpace($Project)) {
        foreach ($p in ($Project -split ',')) {
            $clean = $p.Trim().TrimStart(':')
            if ([string]::IsNullOrWhiteSpace($clean)) { continue }
            $gradleArgs.Add(":${clean}:test")
        }
    } else {
        $gradleArgs.Add('test')
    }
    $gradleArgs.Add('--rerun-tasks')
    if (-not [string]::IsNullOrWhiteSpace($Test)) {
        foreach ($rawToken in ($Test -split ',')) {
            $token = $rawToken.Trim()
            if ([string]::IsNullOrWhiteSpace($token)) { continue }
            if ($token.Contains('#')) {
                $parts = $token -split '#', 2
                $classPart = $parts[0].Trim()
                $methodSpec = $parts[1].Trim()
                foreach ($methodName in ($methodSpec -split '\+')) {
                    $m = $methodName.Trim()
                    if ([string]::IsNullOrWhiteSpace($m)) { continue }
                    $gradleArgs.Add('--tests')
                    $gradleArgs.Add("$classPart.$m")
                }
            } else {
                $gradleArgs.Add('--tests')
                $gradleArgs.Add($token)
            }
        }
    }
    foreach ($extra in $ExtraArgs) {
        if (-not [string]::IsNullOrWhiteSpace($extra)) {
            $gradleArgs.Add($extra)
        }
    }

    Push-Location $hostRoot
    try {
        & $gradleCmd @gradleArgs
        $exitCode = $LASTEXITCODE
        if ($null -eq $exitCode) { $exitCode = 0 }
        if ($exitCode -ne 0) {
            exit $exitCode
        }
        $afterReports = @(Get-GradleTestReports -ProjectDirs $projectDirs)
        $evidence = Assert-JvmTestEvidence `
            -ReportFiles $afterReports `
            -Before $before `
            -ExpectedTests $expectedTests `
            -RequestedTestSelector $Test
        Write-Output ("JVM_TESTS_PASS: tool=gradle executed={0} reports={1} expected={2} selector={3} project={4}" -f `
            $evidence.Executed, $evidence.Reports, $evidence.Expected, $Test, $Project)
    } finally {
        Pop-Location
    }
}
