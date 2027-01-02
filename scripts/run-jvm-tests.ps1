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
        return [System.IO.Path]::GetFullPath($ExplicitRoot, (Get-Location).Path)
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
    $artifactMap = @{}
    $reactorByGav = @{}
    $reactorByArtNoGroup = @{}
    $pomInfoByDir = @{}
    foreach ($dir in $AllModuleDirs) {
        $pomPath = Join-Path $dir 'pom.xml'
        if (-not (Test-Path -LiteralPath $pomPath -PathType Leaf)) { continue }
        try {
            [xml]$pXml = [System.IO.File]::ReadAllText($pomPath)
            $art = $pXml.SelectSingleNode('/*[local-name()="project"]/*[local-name()="artifactId"]')
            $grp = $pXml.SelectSingleNode('/*[local-name()="project"]/*[local-name()="groupId"]')
            if ($null -eq $grp) { $grp = $pXml.SelectSingleNode('/*[local-name()="project"]/*[local-name()="parent"]/*[local-name()="groupId"]') }
            $grpText = if ($null -ne $grp -and -not [string]::IsNullOrWhiteSpace($grp.InnerText)) { $grp.InnerText.Trim() } else { '' }
            $pomInfoByDir[$dir] = [pscustomobject]@{ Xml = $pXml; GroupId = $grpText }
            if ($null -ne $art -and -not [string]::IsNullOrWhiteSpace($art.InnerText)) {
                $aName = $art.InnerText.Trim()
                if (-not $artifactMap.ContainsKey(":$aName")) { $artifactMap[":$aName"] = $dir }
                if (-not $artifactMap.ContainsKey($aName)) { $artifactMap[$aName] = $dir }
                if (-not [string]::IsNullOrWhiteSpace($grpText)) {
                    $artifactMap["$grpText`:$aName"] = $dir
                    $reactorByGav["$grpText`:$aName"] = $dir
                } else {
                    if (-not $reactorByArtNoGroup.ContainsKey($aName)) { $reactorByArtNoGroup[$aName] = $dir }
                }
            }
        } catch {}
    }

    $scope = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $bfsQueue = [System.Collections.Generic.Queue[string]]::new()
    foreach ($projToken in ($ExplicitProject -split ',')) {
        $rawTok = $projToken.Trim()
        if ([string]::IsNullOrWhiteSpace($rawTok) -or $rawTok.StartsWith('!')) { continue }
        $projDir = $null
        $trimmed = $rawTok.TrimStart(':')
        if ($rawTok.StartsWith(':') -and $artifactMap.ContainsKey($rawTok)) {
            $projDir = $artifactMap[$rawTok]
        } elseif (-not [string]::IsNullOrWhiteSpace($trimmed) -and -not $trimmed.Contains(':')) {
            $candDir = [System.IO.Path]::GetFullPath((Join-Path $normRoot $trimmed))
            if (Test-Path -LiteralPath $candDir -PathType Container) { $projDir = $candDir }
        }
        if ($null -eq $projDir -and $artifactMap.ContainsKey($rawTok)) {
            $projDir = $artifactMap[$rawTok]
        } elseif ($null -eq $projDir -and $artifactMap.ContainsKey($trimmed)) {
            $projDir = $artifactMap[$trimmed]
        }
        if ($null -ne $projDir -and $seen.Add($projDir)) {
            $scope.Add($projDir)
            $bfsQueue.Enqueue($projDir)
        }
    }
    # Maven -pl <Project> -am also executes surefire:test on transitive upstream reactor dependencies.
    # Walk declared <dependencies> that resolve to sibling reactor modules so Surefire version probing
    # covers every module that -am will actually execute, while still ignoring unrelated sibling modules.
    while ($bfsQueue.Count -gt 0) {
        $curDir = $bfsQueue.Dequeue()
        if (-not $pomInfoByDir.ContainsKey($curDir)) { continue }
        $info = $pomInfoByDir[$curDir]
        $depNodes = $info.Xml.SelectNodes('/*[local-name()="project"]/*[local-name()="dependencies"]/*[local-name()="dependency"]')
        if ($null -eq $depNodes) { continue }
        foreach ($dep in $depNodes) {
            $dArtNode = $dep.SelectSingleNode('*[local-name()="artifactId"]')
            if ($null -eq $dArtNode -or [string]::IsNullOrWhiteSpace($dArtNode.InnerText)) { continue }
            $dArt = $dArtNode.InnerText.Trim()
            $dGrpNode = $dep.SelectSingleNode('*[local-name()="groupId"]')
            $dGrp = if ($null -ne $dGrpNode) { ([string]$dGrpNode.InnerText).Trim() } else { '' }
            if ($dGrp -eq '${project.groupId}' -or $dGrp -eq '${pom.groupId}') {
                $dGrp = $info.GroupId
            }
            $upstreamDir = $null
            if (-not [string]::IsNullOrWhiteSpace($dGrp) -and $reactorByGav.ContainsKey("$dGrp`:$dArt")) {
                $upstreamDir = $reactorByGav["$dGrp`:$dArt"]
            } elseif ($reactorByArtNoGroup.ContainsKey($dArt)) {
                $upstreamDir = $reactorByArtNoGroup[$dArt]
            }
            if ($null -ne $upstreamDir -and $seen.Add($upstreamDir)) {
                $scope.Add($upstreamDir)
                $bfsQueue.Enqueue($upstreamDir)
            }
        }
    }
    if ($scope.Count -eq 0) {
        if ($seen.Add($normRoot)) { $scope.Add($normRoot) }
    }
    return $scope.ToArray()
}

function Test-MavenPomDeclaresSurefire {
    param([string[]]$ModuleDirs)
    if ($null -eq $ModuleDirs -or $ModuleDirs.Count -eq 0) { return $false }

    $pmXPath = '/*[local-name()="project"]/*[local-name()="build"]/*[local-name()="pluginManagement"]/*[local-name()="plugins"]/*[local-name()="plugin"][*[local-name()="artifactId" and normalize-space(text())="maven-surefire-plugin"]]'
    $activeXPath = '/*[local-name()="project"]/*[local-name()="build"]/*[local-name()="plugins"]/*[local-name()="plugin"][*[local-name()="artifactId" and normalize-space(text())="maven-surefire-plugin"]]'

    $pomCache = @{}
    $loadPomEntry = {
        param([string]$PomPath)
        $normP = [System.IO.Path]::GetFullPath($PomPath)
        if ($pomCache.ContainsKey($normP)) { return $pomCache[$normP] }
        if (-not (Test-Path -LiteralPath $normP -PathType Leaf)) { return $null }
        try {
            [xml]$pom = [System.IO.File]::ReadAllText($normP)
            $props = @{}
            foreach ($pn in $pom.SelectNodes('/*[local-name()="project"]/*[local-name()="properties"]/*')) {
                $props[$pn.LocalName] = ([string]$pn.InnerText).Trim()
            }
            $packagingNode = $pom.SelectSingleNode('/*[local-name()="project"]/*[local-name()="packaging"]')
            $packaging = if ($null -ne $packagingNode -and -not [string]::IsNullOrWhiteSpace($packagingNode.InnerText)) { $packagingNode.InnerText.Trim().ToLowerInvariant() } else { 'jar' }
            $parentNode = $pom.SelectSingleNode('/*[local-name()="project"]/*[local-name()="parent"]')
            $parentPomPath = $null
            if ($null -ne $parentNode) {
                $relNode = $parentNode.SelectSingleNode('*[local-name()="relativePath"]')
                $relPath = if ($null -eq $relNode) { '../pom.xml' } else { ([string]$relNode.InnerText).Trim() }
                if (-not [string]::IsNullOrWhiteSpace($relPath)) {
                    $cand = [System.IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $normP) $relPath))
                    if (Test-Path -LiteralPath $cand -PathType Container) { $cand = Join-Path $cand 'pom.xml' }
                    if (Test-Path -LiteralPath $cand -PathType Leaf) { $parentPomPath = $cand }
                }
            }
            $entry = [pscustomobject]@{ Path = $normP; Dir = (Split-Path -Parent $normP); Pom = $pom; Props = $props; Packaging = $packaging; HasParent = ($null -ne $parentNode); ParentPomPath = $parentPomPath }
            $pomCache[$normP] = $entry
            return $entry
        } catch {
            return $null
        }
    }

    $resolvePropValue = {
        param([string]$Val, [hashtable]$Props)
        $cur = $Val
        for ($hop = 0; $hop -lt 8; $hop++) {
            if ($cur -match '^\$\{([^}]+)\}$') {
                $k = $Matches[1]
                if ($Props.ContainsKey($k) -and $Props[$k] -cne $cur) {
                    $cur = $Props[$k]
                    continue
                }
            }
            break
        }
        return $cur
    }

    # Build normalized list of target POMs. When multiple directories are passed (e.g. root + child modules),
    # ignore pure aggregator 'pom' parents if concrete child modules are present, EXCEPT when every entry is a pom
    # or no child modules exist (so passing @(parentDir, childDir) evaluates childDir with parentDir in its chain).
    $loadedEntries = [System.Collections.Generic.List[object]]::new()
    foreach ($dir in $ModuleDirs) {
        $e = & $loadPomEntry (Join-Path $dir 'pom.xml')
        if ($null -ne $e) { $loadedEntries.Add($e) }
    }
    if ($loadedEntries.Count -eq 0) { return $false }

    $nonPomTargets = @($loadedEntries | Where-Object { $_.Packaging -ne 'pom' })
    $evalTargets = if ($nonPomTargets.Count -gt 0) { $nonPomTargets } else { $loadedEntries.ToArray() }

    foreach ($target in $evalTargets) {
        # Build child -> parent -> grandparent chain (plus implicit parent dir fallback if <parent> omitted in synthetic tests)
        $chain = [System.Collections.Generic.List[object]]::new()
        $seenChain = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $curEntry = $target
        while ($null -ne $curEntry -and $seenChain.Add($curEntry.Path)) {
            $chain.Add($curEntry)
            if (-not [string]::IsNullOrWhiteSpace($curEntry.ParentPomPath)) {
                $curEntry = & $loadPomEntry $curEntry.ParentPomPath
            } elseif (-not $curEntry.HasParent) {
                # Synthetic fixtures without <parent> tag: check immediate parent dir if it was passed in ModuleDirs
                # (Do NOT fall back when <parent> is declared with empty <relativePath/> targeting an external parent POM.)
                $parentDir = Split-Path -Parent $curEntry.Dir
                $fallbackParent = $null
                if (-not [string]::IsNullOrWhiteSpace($parentDir)) {
                    foreach ($other in $loadedEntries) {
                        if ($other.Dir.Equals($parentDir, [System.StringComparison]::OrdinalIgnoreCase) -and -not $seenChain.Contains($other.Path)) {
                            $fallbackParent = $other
                            break
                        }
                    }
                }
                $curEntry = $fallbackParent
            } else {
                $curEntry = $null
            }
        }

        # Merge properties child-wins over parent
        $mergedProps = @{}
        for ($i = $chain.Count - 1; $i -ge 0; $i--) {
            foreach ($k in $chain[$i].Props.Keys) { $mergedProps[$k] = $chain[$i].Props[$k] }
        }

        # Determine effective <pluginManagement> version (nearest child wins)
        $managedVer = ''
        foreach ($ce in $chain) {
            $pmNodes = $ce.Pom.SelectNodes($pmXPath)
            if ($null -eq $pmNodes) { continue }
            foreach ($node in $pmNodes) {
                $verNode = $node.SelectSingleNode('*[local-name()="version"]')
                $v = if ($null -ne $verNode) { & $resolvePropValue ([string]$verNode.InnerText).Trim() $mergedProps } else { '' }
                if (-not [string]::IsNullOrWhiteSpace($v)) {
                    $managedVer = $v
                    break
                }
            }
            if (-not [string]::IsNullOrWhiteSpace($managedVer)) { break }
        }

        # Determine effective active <build>/<plugins> version (nearest child wins; explicit 2.x overrides managed 3.x!)
        $activeDeclared = $false
        $activeVer = ''
        foreach ($ce in $chain) {
            $activeNodes = $ce.Pom.SelectNodes($activeXPath)
            if ($null -eq $activeNodes -or $activeNodes.Count -eq 0) { continue }
            $activeDeclared = $true
            foreach ($node in $activeNodes) {
                $verNode = $node.SelectSingleNode('*[local-name()="version"]')
                $v = if ($null -ne $verNode) { & $resolvePropValue ([string]$verNode.InnerText).Trim() $mergedProps } else { '' }
                if (-not [string]::IsNullOrWhiteSpace($v)) {
                    $activeVer = $v
                    break
                }
            }
            if (-not [string]::IsNullOrWhiteSpace($activeVer)) { break }
        }

        $effectiveVer = if (-not [string]::IsNullOrWhiteSpace($activeVer)) { $activeVer } else { $managedVer }
        if ([string]::IsNullOrWhiteSpace($effectiveVer)) {
            return $false
        }
        if ($effectiveVer -match '\$\{' -or $effectiveVer -notmatch '^(\d+)(?:\.|-|$)' -or [int]$Matches[1] -lt 3) {
            return $false
        }
    }

    return $true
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

    $customProjectDirs = @{}
    foreach ($settingsName in @('settings.gradle', 'settings.gradle.kts')) {
        $settingsPath = Join-Path $normRoot $settingsName
        if (-not (Test-Path -LiteralPath $settingsPath -PathType Leaf)) { continue }
        $raw = [System.IO.File]::ReadAllText($settingsPath)
        # String-preserving single-pass strip of /* ... */ and // ... comments (preserves URLs & Ant globs in quotes).
        $noComments = [regex]::Replace($raw, '(?s)("(?:\\.|[^"\\])*"|''(?:\\.|[^''\\])*'')|/\*.*?\*/|//[^\r\n]*', '$1')
        # Parse custom projectDir remappings (e.g. project(':mod-a').projectDir = file('custom/mod-a') or File(rootDir, 'custom/mod-a')).
        foreach ($pdMatch in [regex]::Matches($noComments, '(?m)project\s*\(\s*[''"]([^''"]+)[''"]\s*\)\s*\.projectDir\s*=\s*(?:(?:new\s+)?File\s*\(\s*[^,)]+,\s*|file\s*\(\s*)[''"]([^''"]+)[''"]\s*\)')) {
            $projKey = ($pdMatch.Groups[1].Value.Trim() -replace '[/\\]+', ':').Trim(':')
            $mappedRel = $pdMatch.Groups[2].Value.Trim()
            if (-not [string]::IsNullOrWhiteSpace($projKey) -and -not [string]::IsNullOrWhiteSpace($mappedRel)) {
                $mappedDir = if ([System.IO.Path]::IsPathRooted($mappedRel)) { [System.IO.Path]::GetFullPath($mappedRel) } else { [System.IO.Path]::GetFullPath((Join-Path $normRoot $mappedRel)) }
                $customProjectDirs[$projKey] = $mappedDir
                if (Test-Path -LiteralPath $mappedDir -PathType Container) {
                    [void]$dirs.Add($mappedDir)
                }
            }
        }
        $argLists = [System.Collections.Generic.List[string]]::new()
        foreach ($m in [regex]::Matches($noComments, '(?s)\binclude\s*\(([^)]+)\)')) {
            $argLists.Add($m.Groups[1].Value)
        }
        foreach ($m in [regex]::Matches($noComments, '(?m)\binclude(?!\s*\()\s+((?:[^\r\n]*,\s*\r?\n\s*)*[^\r\n]+)')) {
            $argLists.Add($m.Groups[1].Value)
        }
        foreach ($argList in $argLists) {
            foreach ($tokenMatch in [regex]::Matches($argList, '[''"]([^''"]+)[''"]')) {
                $subName = ($tokenMatch.Groups[1].Value.Trim() -replace '[/\\]+', ':').Trim(':')
                if ([string]::IsNullOrWhiteSpace($subName)) { continue }
                $subDir = if ($customProjectDirs.ContainsKey($subName)) {
                    $customProjectDirs[$subName]
                } else {
                    $relPath = $subName -replace ':', [System.IO.Path]::DirectorySeparatorChar
                    [System.IO.Path]::GetFullPath((Join-Path $normRoot $relPath))
                }
                if (Test-Path -LiteralPath $subDir -PathType Container) {
                    [void]$dirs.Add($subDir)
                }
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($ExplicitProject)) {
        foreach ($p in ($ExplicitProject -split ',')) {
            $clean = ($p.Trim() -replace '[/\\]+', ':').Trim(':')
            if ([string]::IsNullOrWhiteSpace($clean)) { continue }
            $subDir = if ($customProjectDirs.ContainsKey($clean)) {
                $customProjectDirs[$clean]
            } else {
                $relPath = $clean -replace ':', [System.IO.Path]::DirectorySeparatorChar
                [System.IO.Path]::GetFullPath((Join-Path $normRoot $relPath))
            }
            if (Test-Path -LiteralPath $subDir -PathType Container) {
                [void]$dirs.Add($subDir)
            }
        }
    }

    return @($dirs)
}

function Get-GradleTestReports {
    param(
        [string[]]$ProjectDirs,
        [string]$RootDir = '',
        [switch]$IncludeFallbackScan
    )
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
    if ($IncludeFallbackScan -and -not [string]::IsNullOrWhiteSpace($RootDir) -and (Test-Path -LiteralPath $RootDir -PathType Container)) {
        $normRoot = [System.IO.Path]::GetFullPath($RootDir)
        foreach ($f in (Get-ChildItem -LiteralPath $normRoot -Recurse -File -Filter 'TEST-*.xml' -ErrorAction SilentlyContinue)) {
            $rel = [System.IO.Path]::GetRelativePath($normRoot, $f.FullName).Replace('\', '/')
            if ($rel -match '(^|/)(\.git|\.gradle|\.ai-sop|\.ai-stack|\.ai-workspace|\.ai-specs|buildSrc)/') { continue }
            if ($rel -match '(^|/)build/test-results/') {
                if ($seen.Add($f.FullName)) {
                    $files.Add($f)
                }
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
    } else {
        $resolvedExpectedTestsFile = [System.IO.Path]::GetFullPath($resolvedExpectedTestsFile, (Get-Location).Path)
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
    $useGradleFallbackScan = [string]::IsNullOrWhiteSpace($Project)
    if (-not $useGradleFallbackScan) {
        # If an explicitly specified -Project does not resolve to a conventional subproject dir (e.g. dynamic projectDir remapping),
        # enable recursive fallback scan so JUnit XML reports are never silently missed.
        foreach ($p in ($Project -split ',')) {
            $clean = ($p.Trim() -replace '[/\\]+', ':').Trim(':')
            if ([string]::IsNullOrWhiteSpace($clean)) { continue }
            $defaultCandidate = [System.IO.Path]::GetFullPath((Join-Path $hostRoot ($clean -replace ':', [System.IO.Path]::DirectorySeparatorChar)))
            if (-not (Test-Path -LiteralPath $defaultCandidate -PathType Container) -and $projectDirs.Count -le 1) {
                $useGradleFallbackScan = $true
                break
            }
        }
    }
    $before = @{}
    foreach ($file in (Get-GradleTestReports -ProjectDirs $projectDirs -RootDir $hostRoot -IncludeFallbackScan:$useGradleFallbackScan)) {
        $before[$file.FullName] = $file.LastWriteTimeUtc.Ticks
    }

    $gradleTestFilters = [System.Collections.Generic.List[string]]::new()
    if (-not [string]::IsNullOrWhiteSpace($Test)) {
        foreach ($rawToken in ($Test -split ',')) {
            $token = $rawToken.Trim()
            if ([string]::IsNullOrWhiteSpace($token)) { continue }
            if ($token.StartsWith('!')) {
                throw "GRADLE_EXCLUDE_SELECTOR_UNSUPPORTED: Gradle --tests does not support Surefire negation selector '$token'. Use positive class/method patterns or configure exclude filters in build.gradle."
            }
            if ($token.Contains('#')) {
                $parts = $token -split '#', 2
                $classPart = $parts[0].Trim()
                $methodSpec = $parts[1].Trim()
                foreach ($methodName in ($methodSpec -split '\+')) {
                    $m = $methodName.Trim()
                    if ([string]::IsNullOrWhiteSpace($m)) { continue }
                    if ($m.StartsWith('!')) {
                        throw "GRADLE_EXCLUDE_SELECTOR_UNSUPPORTED: Gradle --tests does not support method-level negation selector '$token'. Use positive method patterns or configure exclude filters in build.gradle."
                    }
                    $gradleTestFilters.Add("$classPart.$m")
                }
            } else {
                $gradleTestFilters.Add($token)
            }
        }
    }

    $gradleTasks = [System.Collections.Generic.List[string]]::new()
    if (-not [string]::IsNullOrWhiteSpace($Project)) {
        foreach ($p in ($Project -split ',')) {
            $clean = ($p.Trim() -replace '[/\\]+', ':').Trim(':')
            if ([string]::IsNullOrWhiteSpace($clean)) { continue }
            $gradleTasks.Add(":${clean}:test")
        }
    }
    if ($gradleTasks.Count -eq 0) {
        $gradleTasks.Add('test')
    }

    $gradleArgs = [System.Collections.Generic.List[string]]::new()
    $tempGradleInitScript = $null
    if ($gradleTestFilters.Count -gt 0) {
        # Allow multi-module Gradle builds to run targeted --tests selectors without failing subprojects that do not contain the class;
        # Assert-JvmTestEvidence still enforces non-zero executed tests and exact selector matching (zero false-green risk).
        $tempGradleInitScript = Join-Path ([System.IO.Path]::GetTempPath()) ("ai-sop-gradle-filter-" + [guid]::NewGuid().ToString('N') + ".gradle")
        $initScriptBody = "allprojects { tasks.withType(Test).configureEach { filter { isFailOnNoMatchingTests = false } } }`n"
        [System.IO.File]::WriteAllText($tempGradleInitScript, $initScriptBody, [System.Text.UTF8Encoding]::new($false))
        $gradleArgs.Add('--init-script')
        $gradleArgs.Add($tempGradleInitScript)
    }
    # Gradle binds --tests only to the immediately preceding Test task; attach filters after each task.
    foreach ($taskName in $gradleTasks) {
        $gradleArgs.Add($taskName)
        foreach ($filter in $gradleTestFilters) {
            $gradleArgs.Add('--tests')
            $gradleArgs.Add($filter)
        }
    }
    $gradleArgs.Add('--rerun-tasks')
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
        $afterReports = @(Get-GradleTestReports -ProjectDirs $projectDirs -RootDir $hostRoot -IncludeFallbackScan:$useGradleFallbackScan)
        $evidence = Assert-JvmTestEvidence `
            -ReportFiles $afterReports `
            -Before $before `
            -ExpectedTests $expectedTests `
            -RequestedTestSelector $Test
        Write-Output ("JVM_TESTS_PASS: tool=gradle executed={0} reports={1} expected={2} selector={3} project={4}" -f `
            $evidence.Executed, $evidence.Reports, $evidence.Expected, $Test, $Project)
    } finally {
        Pop-Location
        if (-not [string]::IsNullOrWhiteSpace($tempGradleInitScript) -and (Test-Path -LiteralPath $tempGradleInitScript -PathType Leaf)) {
            Remove-Item -LiteralPath $tempGradleInitScript -Force -ErrorAction SilentlyContinue
        }
    }
}
