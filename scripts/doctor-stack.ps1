#requires -Version 7.0
<#
.SYNOPSIS
    第 2 层 Java 游戏服务端技术栈环境诊断脚本（由 L1 doctor.ps1 自动串联调用）。
.DESCRIPTION
    检查以下关键项：
    1. JAVA_HOME 与 java/javac 可用性，并解析当前 javac 主版本号；
    2. 解析宿主 pom.xml（<release>/<maven.compiler.release>/<java.version>/<maven.compiler.source>）
       或 build.gradle* 中的目标 JDK 版本，并与当前 javac 主版本核对匹配度；
    3. 按项目类型检查 mvn（Maven）或 gradlew/gradle（Gradle）可用性。
    全部关键项通过返回退出码 0，任一关键项失败返回退出码 1。
.PARAMETER WorkspaceRoot
    宿主项目根目录，默认当前工作目录。
#>
[CmdletBinding()]
param(
    [string]$WorkspaceRoot = (Get-Location).Path
)

$ErrorActionPreference = 'Stop'

$ws = [System.IO.Path]::GetFullPath($WorkspaceRoot, (Get-Location).Path)
if (-not (Test-Path -LiteralPath $ws -PathType Container)) {
    Write-Output "[FAIL] Workspace              WORKSPACE_MISSING: directory does not exist ($ws)"
    exit 1
}
$results = [System.Collections.Generic.List[pscustomobject]]::new()

function Add-StackCheck {
    param(
        [string]$Name,
        [bool]$Pass,
        [string]$Detail
    )
    $results.Add([pscustomobject]@{
        Name   = $Name
        Pass   = $Pass
        Detail = $Detail
    })
}

function ConvertTo-JdkMajorVersion {
    param([string]$RawVersion)
    if ([string]::IsNullOrWhiteSpace($RawVersion)) { return $null }
    $clean = $RawVersion.Trim().Trim('"', "'")
    if ($clean -match '^1[._](\d+)(?:\D|$)') {
        return [int]$Matches[1]
    }
    if ($clean -match '^(\d+)(?:\.\d+)*') {
        return [int]$Matches[1]
    }
    return $null
}

function Parse-JavacMajorVersion {
    param([string]$JavacVersionText)
    if ([string]::IsNullOrWhiteSpace($JavacVersionText)) { return $null }
    if ($JavacVersionText -match '(?i)javac\s+1\.(\d+)') {
        return [int]$Matches[1]
    }
    if ($JavacVersionText -match '(?i)javac\s+(\d+)') {
        return [int]$Matches[1]
    }
    if ($JavacVersionText -match '\b1\.(\d+)\.') {
        return [int]$Matches[1]
    }
    if ($JavacVersionText -match '\b(\d+)\.\d+') {
        return [int]$Matches[1]
    }
    return $null
}

function Resolve-MavenPropertyValue {
    param(
        [string]$Value,
        [hashtable]$Properties
    )
    $current = $Value
    for ($i = 0; $i -lt 5; $i++) {
        if ([string]::IsNullOrWhiteSpace($current)) { break }
        if ($current -match '^\$\{([^}]+)\}$') {
            $key = $Matches[1].Trim()
            if ($Properties.ContainsKey($key)) {
                $current = $Properties[$key]
                continue
            }
        }
        break
    }
    return $current
}

function Get-HostTargetJdkInfo {
    param([string]$RootDir)

    $pomPath = Join-Path $RootDir 'pom.xml'
    if (Test-Path -LiteralPath $pomPath -PathType Leaf) {
        try {
            # Walk child -> local <parent><relativePath> chain (cycle-safe, empty <relativePath/> stops local walk)
            $pomChain = [System.Collections.Generic.List[object]]::new()
            $seenPoms = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            $curPomPath = [System.IO.Path]::GetFullPath($pomPath)
            while (-not [string]::IsNullOrWhiteSpace($curPomPath) -and (Test-Path -LiteralPath $curPomPath -PathType Leaf) -and $seenPoms.Add($curPomPath)) {
                [xml]$pomXml = [System.IO.File]::ReadAllText($curPomPath)
                $localProps = @{}
                foreach ($pn in $pomXml.SelectNodes('/*[local-name()="project"]/*[local-name()="properties"]/*')) {
                    $localProps[$pn.LocalName] = ([string]$pn.InnerText).Trim()
                }
                $pomChain.Add([pscustomobject]@{ Path = $curPomPath; Pom = $pomXml; Props = $localProps })
                $parentNode = $pomXml.SelectSingleNode('/*[local-name()="project"]/*[local-name()="parent"]')
                if ($null -eq $parentNode) { break }
                $relNode = $parentNode.SelectSingleNode('*[local-name()="relativePath"]')
                $relText = if ($null -eq $relNode) { '../pom.xml' } else { ([string]$relNode.InnerText).Trim() }
                if ([string]::IsNullOrWhiteSpace($relText)) { break }
                $nextPom = [System.IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $curPomPath) $relText))
                if (Test-Path -LiteralPath $nextPom -PathType Container) { $nextPom = Join-Path $nextPom 'pom.xml' }
                $curPomPath = $nextPom
            }

            $props = @{}
            for ($i = $pomChain.Count - 1; $i -ge 0; $i--) {
                foreach ($k in $pomChain[$i].Props.Keys) { $props[$k] = $pomChain[$i].Props[$k] }
            }

            $activePlugins = '/*[local-name()="project"]/*[local-name()="build"]/*[local-name()="plugins"]/*[local-name()="plugin"][*[local-name()="artifactId" and normalize-space(text())="maven-compiler-plugin"]]/*[local-name()="configuration"]'
            $managedPlugins = '/*[local-name()="project"]/*[local-name()="build"]/*[local-name()="pluginManagement"]/*[local-name()="plugins"]/*[local-name()="plugin"][*[local-name()="artifactId" and normalize-space(text())="maven-compiler-plugin"]]/*[local-name()="configuration"]'
            $candidates = @(
                @{ Source = 'pom.xml:maven-compiler-plugin/release'; XPath = "$activePlugins/*[local-name()=`"release`"]" },
                @{ Source = 'pom.xml:pluginManagement/maven-compiler-plugin/release'; XPath = "$managedPlugins/*[local-name()=`"release`"]" },
                @{ Source = 'pom.xml:maven.compiler.release';        XPath = '/*[local-name()="project"]/*[local-name()="properties"]/*[local-name()="maven.compiler.release"]' },
                @{ Source = 'pom.xml:java.version';                  XPath = '/*[local-name()="project"]/*[local-name()="properties"]/*[local-name()="java.version"]' },
                @{ Source = 'pom.xml:maven-compiler-plugin/source';  XPath = "$activePlugins/*[local-name()=`"source`"]" },
                @{ Source = 'pom.xml:pluginManagement/maven-compiler-plugin/source'; XPath = "$managedPlugins/*[local-name()=`"source`"]" },
                @{ Source = 'pom.xml:maven.compiler.source';         XPath = '/*[local-name()="project"]/*[local-name()="properties"]/*[local-name()="maven.compiler.source"]' },
                @{ Source = 'pom.xml:maven-compiler-plugin/target';  XPath = "$activePlugins/*[local-name()=`"target`"]" },
                @{ Source = 'pom.xml:pluginManagement/maven-compiler-plugin/target'; XPath = "$managedPlugins/*[local-name()=`"target`"]" },
                @{ Source = 'pom.xml:maven.compiler.target';         XPath = '/*[local-name()="project"]/*[local-name()="properties"]/*[local-name()="maven.compiler.target"]' }
            )

            foreach ($entry in $pomChain) {
                foreach ($cand in $candidates) {
                    $node = $entry.Pom.SelectSingleNode($cand.XPath)
                    if ($null -eq $node) { continue }
                    $resolved = Resolve-MavenPropertyValue -Value ([string]$node.InnerText).Trim() -Properties $props
                    $major = ConvertTo-JdkMajorVersion -RawVersion $resolved
                    if ($null -ne $major) {
                        return [pscustomobject]@{
                            BuildTool = 'Maven'
                            Major     = $major
                            Raw       = $resolved
                            Source    = $cand.Source
                        }
                    }
                }
            }
            return [pscustomobject]@{ BuildTool = 'Maven'; Major = $null; Raw = ''; Source = 'pom.xml'; ParseError = '' }
        } catch {
            return [pscustomobject]@{ BuildTool = 'Maven'; Major = $null; Raw = ''; Source = "pom.xml (parse error: $($_.Exception.Message))"; ParseError = $_.Exception.Message }
        }
    }

    $hasRootGradle = $false
    $firstGradleSource = ''
    $gradlePatterns = @(
        @{ Label = 'JavaLanguageVersion.of'; Regex = 'JavaLanguageVersion\.of\(\s*[''"]?(\d+)[''"]?\s*\)' },
        @{ Label = 'jvmToolchain';           Regex = 'jvmToolchain\(\s*[''"]?(\d+)[''"]?\s*\)' },
        @{ Label = 'options.release';        Regex = 'options\.release(?:\s*=\s*|\.set\(\s*)(\d+)' },
        @{ Label = 'sourceCompatibility';    Regex = 'sourceCompatibility\s*=\s*(?:JavaVersion\.VERSION_|[''"])?(1[._]\d+|\d+)' },
        @{ Label = 'targetCompatibility';    Regex = 'targetCompatibility\s*=\s*(?:JavaVersion\.VERSION_|[''"])?(1[._]\d+|\d+)' }
    )
    $scanGradleBuildFile = {
        param([string]$FilePath, [string]$DisplayRel)
        if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { return $null }
        $raw = [regex]::Replace([System.IO.File]::ReadAllText($FilePath), '(?s)("(?:\\.|[^"\\])*"|''(?:\\.|[^''\\])*'')|/\*.*?\*/|//[^\r\n]*', '$1')
        foreach ($pat in $gradlePatterns) {
            $m = [regex]::Match($raw, $pat.Regex)
            if ($m.Success) {
                $major = ConvertTo-JdkMajorVersion -RawVersion $m.Groups[1].Value
                if ($null -ne $major) {
                    return [pscustomobject]@{
                        BuildTool = 'Gradle'
                        Major     = $major
                        Raw       = $m.Groups[1].Value
                        Source    = "${DisplayRel}:$($pat.Label)"
                    }
                }
            }
        }
        return $null
    }

    foreach ($gradleFile in @('build.gradle', 'build.gradle.kts')) {
        $gradlePath = Join-Path $RootDir $gradleFile
        if (-not (Test-Path -LiteralPath $gradlePath -PathType Leaf)) { continue }
        $hasRootGradle = $true
        if ([string]::IsNullOrWhiteSpace($firstGradleSource)) { $firstGradleSource = $gradleFile }
        $hit = & $scanGradleBuildFile $gradlePath $gradleFile
        if ($null -ne $hit) { return $hit }
    }

    $hasGradleProject = $hasRootGradle -or
        (Test-Path -LiteralPath (Join-Path $RootDir 'settings.gradle') -PathType Leaf) -or
        (Test-Path -LiteralPath (Join-Path $RootDir 'settings.gradle.kts') -PathType Leaf) -or
        (Test-Path -LiteralPath (Join-Path $RootDir 'gradlew.bat') -PathType Leaf) -or
        (Test-Path -LiteralPath (Join-Path $RootDir 'gradlew') -PathType Leaf)

    if ($hasGradleProject) {
        # Fallback 1: buildSrc build scripts and convention plugins
        $buildSrcDir = Join-Path $RootDir 'buildSrc'
        if (Test-Path -LiteralPath $buildSrcDir -PathType Container) {
            foreach ($bsf in @('build.gradle', 'build.gradle.kts')) {
                $hit = & $scanGradleBuildFile (Join-Path $buildSrcDir $bsf) "buildSrc/$bsf"
                if ($null -ne $hit) { return $hit }
            }
            $buildSrcMain = Join-Path $buildSrcDir 'src/main'
            if (Test-Path -LiteralPath $buildSrcMain -PathType Container) {
                $convFiles = @(Get-ChildItem -LiteralPath $buildSrcMain -Recurse -File -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -like '*.gradle' -or $_.Name -like '*.gradle.kts' } |
                    Sort-Object FullName)
                foreach ($cf in $convFiles) {
                    $relCf = [System.IO.Path]::GetRelativePath($RootDir, $cf.FullName).Replace('\', '/')
                    $hit = & $scanGradleBuildFile $cf.FullName $relCf
                    if ($null -ne $hit) { return $hit }
                }
            }
        }

        # Fallback 2: gradle/libs.versions.toml ([versions] section explicit java/jdk/jvm key)
        $tomlPath = Join-Path $RootDir 'gradle/libs.versions.toml'
        if (Test-Path -LiteralPath $tomlPath -PathType Leaf) {
            $inVersions = $false
            foreach ($line in ([System.IO.File]::ReadAllText($tomlPath) -split "\r?\n")) {
                $trimLine = ($line -replace '#.*$', '').Trim()
                if ([string]::IsNullOrWhiteSpace($trimLine)) { continue }
                if ($trimLine -match '^\[([^\]]+)\]$') {
                    $inVersions = ($Matches[1].Trim() -eq 'versions')
                    continue
                }
                if ($inVersions -and $trimLine -match '^(java|jdk|jvm|java[-_]?version|jdk[-_]?version|jvm[-_]?toolchain)\s*=\s*[''"]?(1[._]\d+|\d+)[''"]?\s*$') {
                    $major = ConvertTo-JdkMajorVersion -RawVersion $Matches[2]
                    if ($null -ne $major) {
                        return [pscustomobject]@{
                            BuildTool = 'Gradle'
                            Major     = $major
                            Raw       = $Matches[2]
                            Source    = "gradle/libs.versions.toml:$($Matches[1])"
                        }
                    }
                }
            }
        }

        # Fallback 3: first-level subproject build.gradle(.kts) declared in settings.gradle(.kts)
        $subModules = [System.Collections.Generic.List[string]]::new()
        foreach ($sf in @('settings.gradle', 'settings.gradle.kts')) {
            $sp = Join-Path $RootDir $sf
            if (-not (Test-Path -LiteralPath $sp -PathType Leaf)) { continue }
            $cleanSettings = [regex]::Replace([System.IO.File]::ReadAllText($sp), '(?s)("(?:\\.|[^"\\])*"|''(?:\\.|[^''\\])*'')|/\*.*?\*/|//[^\r\n]*', '$1')
            $argLists = [System.Collections.Generic.List[string]]::new()
            foreach ($im in [regex]::Matches($cleanSettings, '(?s)\binclude\s*\(([^)]+)\)')) {
                $argLists.Add($im.Groups[1].Value)
            }
            foreach ($im in [regex]::Matches($cleanSettings, '(?m)\binclude(?!\s*\()\s+((?:[^\r\n]*,\s*\r?\n\s*)*[^\r\n]+)')) {
                $argLists.Add($im.Groups[1].Value)
            }
            foreach ($argBlock in $argLists) {
                foreach ($sm in [regex]::Matches($argBlock, '[''"]([^''"]+)[''"]')) {
                    $modRel = $sm.Groups[1].Value.Trim().TrimStart(':').Replace(':', '/')
                    if (-not [string]::IsNullOrWhiteSpace($modRel) -and -not $subModules.Contains($modRel)) {
                        $subModules.Add($modRel)
                    }
                }
            }
        }
        foreach ($modRel in ($subModules | Sort-Object)) {
            $modDir = Join-Path $RootDir $modRel
            if (-not (Test-Path -LiteralPath $modDir -PathType Container)) { continue }
            foreach ($bf in @('build.gradle', 'build.gradle.kts')) {
                $hit = & $scanGradleBuildFile (Join-Path $modDir $bf) "$modRel/$bf"
                if ($null -ne $hit) { return $hit }
            }
        }

        return [pscustomobject]@{ BuildTool = 'Gradle'; Major = $null; Raw = ''; Source = $(if ($firstGradleSource) { $firstGradleSource } else { 'settings.gradle' }) }
    }

    return [pscustomobject]@{ BuildTool = 'None'; Major = $null; Raw = ''; Source = '' }
}

function Resolve-JdkBinary {
    param(
        [string]$JavaHomeDir,
        [string]$ToolName
    )
    $exeNames = if ([System.OperatingSystem]::IsWindows()) {
        @("$ToolName.exe", "$ToolName.cmd", "$ToolName.bat", $ToolName)
    } else {
        @($ToolName)
    }
    if (-not [string]::IsNullOrWhiteSpace($JavaHomeDir)) {
        $binDir = Join-Path $JavaHomeDir 'bin'
        foreach ($name in $exeNames) {
            $candidate = Join-Path $binDir $name
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                return $candidate
            }
        }
        return $null
    }
    $cmd = Get-Command $ToolName -ErrorAction SilentlyContinue
    if ($null -ne $cmd) { return $cmd.Source }
    return $null
}

# --- 1. JAVA_HOME / java / javac 可用性检查 ---
$javaHome = [string]$env:JAVA_HOME
$javacMajor = $null
$jdkOk = $false
$jdkDetail = ''

if (-not [string]::IsNullOrWhiteSpace($javaHome) -and -not (Test-Path -LiteralPath $javaHome -PathType Container)) {
    $jdkOk = $false
    $jdkDetail = "JAVA_HOME_INVALID: directory does not exist ($javaHome)"
} else {
    $javaBin = Resolve-JdkBinary -JavaHomeDir $javaHome -ToolName 'java'
    $javacBin = Resolve-JdkBinary -JavaHomeDir $javaHome -ToolName 'javac'
    if ([string]::IsNullOrWhiteSpace($javaBin) -or [string]::IsNullOrWhiteSpace($javacBin)) {
        $jdkOk = $false
        if ([string]::IsNullOrWhiteSpace($javaHome)) {
            $jdkDetail = 'JDK_UNAVAILABLE: JAVA_HOME is not set and java/javac not found on PATH'
        } else {
            $jdkDetail = "JDK_UNAVAILABLE: java or javac missing under JAVA_HOME/bin ($javaHome)"
        }
    } else {
        try {
            $javaOut = (& $javaBin -version 2>&1) | Out-String
            $javaCode = $LASTEXITCODE
            $javacOut = (& $javacBin -version 2>&1) | Out-String
            $javacCode = $LASTEXITCODE
            if ($javaCode -ne 0 -or $javacCode -ne 0) {
                $jdkOk = $false
                $jdkDetail = "JDK_EXEC_FAILED: java(exit=$javaCode) javac(exit=$javacCode)"
            } else {
                $javacMajor = Parse-JavacMajorVersion -JavacVersionText $javacOut
                if ($null -eq $javacMajor) {
                    $jdkOk = $false
                    $jdkDetail = "JAVAC_VERSION_UNPARSEABLE: $($javacOut.Trim())"
                } else {
                    $jdkOk = $true
                    $firstJavacLine = (($javacOut -replace "`r`n", "`n") -split "`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1)
                    if ([string]::IsNullOrWhiteSpace($javaHome)) {
                        $jdkDetail = "WARN: JAVA_HOME unset (using PATH); $firstJavacLine (JDK $javacMajor)"
                    } else {
                        $jdkDetail = "$firstJavacLine (JDK $javacMajor, JAVA_HOME=$javaHome)"
                    }
                }
            }
        } catch {
            $jdkOk = $false
            $jdkDetail = "JDK_EXEC_ERROR: $($_.Exception.Message)"
        }
    }
}
Add-StackCheck -Name 'JDK Toolchain' -Pass $jdkOk -Detail $jdkDetail

# --- 2. 宿主目标 JDK 版本解析与匹配度核对 ---
$hostJdk = Get-HostTargetJdkInfo -RootDir $ws
if ($null -ne $hostJdk.Major) {
    if ($null -eq $javacMajor) {
        Add-StackCheck -Name 'JDK Version Match' -Pass $false "Cannot verify target JDK $($hostJdk.Major) ($($hostJdk.Source)) because javac is unavailable"
    } elseif ($javacMajor -eq $hostJdk.Major) {
        Add-StackCheck -Name 'JDK Version Match' -Pass $true "target=JDK $($hostJdk.Major) ($($hostJdk.Source)) matches javac=JDK $javacMajor"
    } elseif ($javacMajor -lt $hostJdk.Major) {
        Add-StackCheck -Name 'JDK Version Match' -Pass $false "JDK_VERSION_MISMATCH: project requires JDK $($hostJdk.Major) ($($hostJdk.Source)), active javac is older JDK $javacMajor"
    } else {
        $supportsDownlevel = $hostJdk.Source -match '(?i)(?:release|JavaLanguageVersion|jvmToolchain)'
        if ($supportsDownlevel) {
            Add-StackCheck -Name 'JDK Version Match' -Pass $true "active javac=JDK $javacMajor supports target=JDK $($hostJdk.Major) via $($hostJdk.Source)"
        } else {
            Add-StackCheck -Name 'JDK Version Match' -Pass $true "WARN: active javac=JDK $javacMajor is newer than legacy target=JDK $($hostJdk.Major) ($($hostJdk.Source)); prefer --release or toolchain to avoid newer stdlib API leaks"
        }
    }
} else {
    if ($hostJdk.PSObject.Properties['ParseError'] -and -not [string]::IsNullOrWhiteSpace([string]$hostJdk.ParseError)) {
        Add-StackCheck -Name 'JDK Version Match' -Pass $false "POM_PARSE_ERROR: failed to parse pom.xml: $($hostJdk.ParseError)"
    } else {
        if ($hostJdk.BuildTool -eq 'None') {
            Add-StackCheck -Name 'JDK Version Match' -Pass $true "WARN: no pom.xml or build.gradle* found in $ws"
        } elseif ($null -eq $javacMajor) {
            Add-StackCheck -Name 'JDK Version Match' -Pass $false "JDK_UNAVAILABLE: no explicit target JDK declared in $($hostJdk.Source), and javac is unavailable"
        } else {
            Add-StackCheck -Name 'JDK Version Match' -Pass $true "no explicit target JDK declared in $($hostJdk.Source); active javac=JDK $javacMajor"
        }
    }
}

# --- 3. 构建工具可用性（Maven / Gradle） ---
if ($hostJdk.BuildTool -eq 'Maven') {
    $mvnwNames = if ([System.OperatingSystem]::IsWindows()) { @('mvnw.cmd', 'mvnw.bat') } else { @('mvnw') }
    $mvnExec = $null
    $mvnOrigin = ''
    foreach ($mn in $mvnwNames) {
        $cand = Join-Path $ws $mn
        if (Test-Path -LiteralPath $cand -PathType Leaf) {
            $mvnExec = $cand
            $mvnOrigin = $mn
            break
        }
    }
    if ([string]::IsNullOrWhiteSpace($mvnExec)) {
        $mvnCmd = Get-Command 'mvn' -ErrorAction SilentlyContinue
        if ($null -ne $mvnCmd) {
            $mvnExec = $mvnCmd.Source
            $mvnOrigin = 'mvn'
        }
    }
    if ([string]::IsNullOrWhiteSpace($mvnExec)) {
        Add-StackCheck -Name 'Build Tool (Maven)' -Pass $false 'MAVEN_UNAVAILABLE: neither mvnw/mvnw.cmd nor mvn found on PATH'
    } else {
        Push-Location $ws
        try {
            $mvnOut = (& $mvnExec -version 2>&1) | Out-String
            $mvnCode = $LASTEXITCODE
            if ($mvnCode -eq 0) {
                $firstMvn = (($mvnOut -replace "`r`n", "`n") -split "`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1)
                Add-StackCheck -Name 'Build Tool (Maven)' -Pass $true "$mvnOrigin ($firstMvn)"
            } else {
                Add-StackCheck -Name 'Build Tool (Maven)' -Pass $false "MAVEN_EXEC_FAILED: $mvnOrigin -version exited with $mvnCode"
            }
        } catch {
            Add-StackCheck -Name 'Build Tool (Maven)' -Pass $false "MAVEN_EXEC_ERROR: $($_.Exception.Message)"
        } finally {
            Pop-Location
        }
    }
} elseif ($hostJdk.BuildTool -eq 'Gradle') {
    $gradlewNames = if ([System.OperatingSystem]::IsWindows()) { @('gradlew.bat') } else { @('gradlew') }
    $gradleExec = $null
    $gradleOrigin = ''
    foreach ($gn in $gradlewNames) {
        $cand = Join-Path $ws $gn
        if (Test-Path -LiteralPath $cand -PathType Leaf) {
            $gradleExec = $cand
            $gradleOrigin = $gn
            break
        }
    }
    if ([string]::IsNullOrWhiteSpace($gradleExec)) {
        $gCmd = Get-Command 'gradle' -ErrorAction SilentlyContinue
        if ($null -ne $gCmd) {
            $gradleExec = $gCmd.Source
            $gradleOrigin = 'gradle'
        }
    }
    if ([string]::IsNullOrWhiteSpace($gradleExec)) {
        Add-StackCheck -Name 'Build Tool (Gradle)' -Pass $false 'GRADLE_UNAVAILABLE: neither gradlew/gradlew.bat nor gradle found'
    } else {
        Push-Location $ws
        try {
            $gOut = (& $gradleExec --version 2>&1) | Out-String
            $gCode = $LASTEXITCODE
            if ($gCode -eq 0) {
                $gLine = (($gOut -replace "`r`n", "`n") -split "`n" | Where-Object { $_ -match 'Gradle\s+\d' } | Select-Object -First 1)
                if ([string]::IsNullOrWhiteSpace($gLine)) {
                    $gLine = (($gOut -replace "`r`n", "`n") -split "`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1)
                }
                Add-StackCheck -Name 'Build Tool (Gradle)' -Pass $true "$gradleOrigin ($gLine)"
            } else {
                Add-StackCheck -Name 'Build Tool (Gradle)' -Pass $false "GRADLE_EXEC_FAILED: $gradleOrigin --version exited with $gCode"
            }
        } catch {
            Add-StackCheck -Name 'Build Tool (Gradle)' -Pass $false "GRADLE_EXEC_ERROR: $($_.Exception.Message)"
        } finally {
            Pop-Location
        }
    }
} else {
    Add-StackCheck -Name 'Build Tool' -Pass $true 'WARN: no Maven or Gradle build file detected'
}

# --- 输出与退出码（FAIL 与 WARN 置前，防止 L1 摘要截断吞掉失败或告警信息） ---
$failCount = 0
$orderedResults = @(
    @($results | Where-Object { -not $_.Pass }) +
    @($results | Where-Object { $_.Pass -and $_.Detail -match '^WARN:' }) +
    @($results | Where-Object { $_.Pass -and $_.Detail -notmatch '^WARN:' })
)
foreach ($r in $orderedResults) {
    if (-not $r.Pass) { $failCount++ }
    $tag = if (-not $r.Pass) { 'FAIL' } elseif ($r.Detail -match '^WARN:') { 'WARN' } else { 'PASS' }
    Write-Output ("[{0}] {1,-22} {2}" -f $tag, $r.Name, $r.Detail)
}

if ($failCount -gt 0) {
    exit 1
}
exit 0
