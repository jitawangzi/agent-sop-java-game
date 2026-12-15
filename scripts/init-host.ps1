#requires -Version 7.0
<#
.SYNOPSIS
    第 2 层 Java 游戏服务端技术栈宿主初始化脚本（与 L1 ai-sop.ps1 InitHost 对接）。
.DESCRIPTION
    自动探测宿主 Maven（单/多模块 pom.xml）或 Gradle（build.gradle*/settings.gradle*）工程结构，
    幂等生成第 3 层最小宿主骨架（.ai-workspace/context/* 与 .ai-specs/features/）并更新根 .gitignore。
.PARAMETER WorkspaceRoot
    宿主项目根目录（必填）。
.PARAMETER CollaborationMode
    协作模式：Team（默认，.ai-workspace 与 .ai-specs 独立仓库协作）或 Solo（共享单仓协作）。
.PARAMETER Force
    强制覆盖已存在的骨架文件。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$WorkspaceRoot,

    [ValidateSet('Team', 'Solo')]
    [string]$CollaborationMode = 'Team',

    [switch]$Force
)

$ErrorActionPreference = 'Stop'

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$ws = [System.IO.Path]::GetFullPath($WorkspaceRoot, (Get-Location).Path)
if (-not (Test-Path -LiteralPath $ws -PathType Container)) {
    throw "INIT_HOST_WORKSPACE_MISSING: workspace directory does not exist: $ws"
}

$stackRoot = Split-Path -Parent $PSScriptRoot
$templateContextDir = Join-Path $stackRoot 'templates/ai-workspace/context'
if (-not (Test-Path -LiteralPath $templateContextDir -PathType Container)) {
    throw "INIT_HOST_TEMPLATES_MISSING: template directory not found: $templateContextDir"
}

function Write-Utf8LfFile {
    param(
        [string]$Path,
        [string]$Content,
        [switch]$Overwrite
    )
    if ((Test-Path -LiteralPath $Path -PathType Leaf) -and -not $Overwrite) {
        return $false
    }
    $dir = Split-Path -Parent $Path
    if (-not [string]::IsNullOrWhiteSpace($dir) -and -not (Test-Path -LiteralPath $dir -PathType Container)) {
        [System.IO.Directory]::CreateDirectory($dir) | Out-Null
    }
    $lf = ($Content -replace "`r`n", "`n")
    if (-not $lf.EndsWith("`n")) {
        $lf += "`n"
    }
    [System.IO.File]::WriteAllBytes($Path, $utf8NoBom.GetBytes($lf))
    return $true
}

function Remove-GradleComments {
    param([string]$Text)
    # String-preserving single-pass replacement so URLs and Ant globs inside quotes are never stripped.
    return [regex]::Replace($Text, '(?s)("(?:\\.|[^"\\])*"|''(?:\\.|[^''\\])*'')|/\*.*?\*/|//[^\r\n]*', '$1')
}

function Get-GradleIncludedModules {
    param([string]$SettingsText)
    $clean = Remove-GradleComments -Text $SettingsText
    $found = [System.Collections.Generic.List[string]]::new()
    $argLists = [System.Collections.Generic.List[string]]::new()
    foreach ($m in [regex]::Matches($clean, '(?s)\binclude\s*\(([^)]+)\)')) {
        $argLists.Add($m.Groups[1].Value)
    }
    foreach ($m in [regex]::Matches($clean, '(?m)\binclude(?!\s*\()\s+((?:[^\r\n]*,\s*\r?\n\s*)*[^\r\n]+)')) {
        $argLists.Add($m.Groups[1].Value)
    }
    foreach ($argList in $argLists) {
        foreach ($tok in [regex]::Matches($argList, '[''"]([^''"]+)[''"]')) {
            $sub = $tok.Groups[1].Value.Trim().TrimStart(':')
            if (-not [string]::IsNullOrWhiteSpace($sub) -and -not $found.Contains($sub)) {
                $found.Add($sub)
            }
        }
    }
    return $found.ToArray()
}

function Resolve-InitMavenPropertyValue {
    param([string]$Value, [hashtable]$Properties)
    $current = ([string]$Value).Trim()
    for ($depth = 0; $depth -lt 10; $depth++) {
        if ($current -match '^\$\{([^}]+)\}$') {
            $key = $Matches[1]
            if ($Properties.ContainsKey($key) -and -not [string]::IsNullOrWhiteSpace([string]$Properties[$key])) {
                $current = ([string]$Properties[$key]).Trim()
                continue
            }
        }
        break
    }
    return $current
}

function Get-HostProjectMetadata {
    param([string]$RootDir)

    $projectName = Split-Path -Leaf $RootDir
    $buildTool = 'Generic JVM'
    $targetJdk = '待确认（请检查构建配置）'
    $modules = [System.Collections.Generic.List[string]]::new()
    $anchors = [System.Collections.Generic.List[string]]::new()
    $usesGradleWrapper = $false
    $gradleWindowsWrapper = ''
    $usesMavenWrapper = $false
    $mavenWindowsWrapper = ''

    $pomPath = Join-Path $RootDir 'pom.xml'
    if (Test-Path -LiteralPath $pomPath -PathType Leaf) {
        $buildTool = 'Maven'
        if (Test-Path -LiteralPath (Join-Path $RootDir 'mvnw.cmd') -PathType Leaf) {
            $usesMavenWrapper = $true
            $mavenWindowsWrapper = './mvnw.cmd'
        } elseif (Test-Path -LiteralPath (Join-Path $RootDir 'mvnw.bat') -PathType Leaf) {
            $usesMavenWrapper = $true
            $mavenWindowsWrapper = './mvnw.bat'
        } elseif (Test-Path -LiteralPath (Join-Path $RootDir 'mvnw') -PathType Leaf) {
            $usesMavenWrapper = $true
            $mavenWindowsWrapper = ''
        }
        $anchors.Add('pom.xml')
        try {
            [xml]$pom = [System.IO.File]::ReadAllText($pomPath)
            $nameNode = $pom.SelectSingleNode('/*[local-name()="project"]/*[local-name()="name"]')
            $artifactNode = $pom.SelectSingleNode('/*[local-name()="project"]/*[local-name()="artifactId"]')
            if ($null -ne $nameNode -and -not [string]::IsNullOrWhiteSpace($nameNode.InnerText)) {
                $projectName = $nameNode.InnerText.Trim()
            } elseif ($null -ne $artifactNode -and -not [string]::IsNullOrWhiteSpace($artifactNode.InnerText)) {
                $projectName = $artifactNode.InnerText.Trim()
            }

            # Walk child -> local <parent><relativePath> chain (cycle-safe, empty <relativePath/> stops local walk)
            $pomChain = [System.Collections.Generic.List[object]]::new()
            $seenPoms = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            $curPomPath = [System.IO.Path]::GetFullPath($pomPath)
            while (-not [string]::IsNullOrWhiteSpace($curPomPath) -and (Test-Path -LiteralPath $curPomPath -PathType Leaf) -and $seenPoms.Add($curPomPath)) {
                [xml]$chainPom = if ($pomChain.Count -eq 0) { $pom } else { [System.IO.File]::ReadAllText($curPomPath) }
                $localProps = @{}
                foreach ($pn in $chainPom.SelectNodes('/*[local-name()="project"]/*[local-name()="properties"]/*')) {
                    $localProps[$pn.LocalName] = ([string]$pn.InnerText).Trim()
                }
                $pomChain.Add([pscustomobject]@{ Path = $curPomPath; Pom = $chainPom; Props = $localProps })
                $parentNode = $chainPom.SelectSingleNode('/*[local-name()="project"]/*[local-name()="parent"]')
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
            $jdkXPaths = @(
                "$activePlugins/*[local-name()=`"release`"]",
                "$managedPlugins/*[local-name()=`"release`"]",
                '/*[local-name()="project"]/*[local-name()="properties"]/*[local-name()="maven.compiler.release"]',
                '/*[local-name()="project"]/*[local-name()="properties"]/*[local-name()="java.version"]',
                "$activePlugins/*[local-name()=`"source`"]",
                "$managedPlugins/*[local-name()=`"source`"]",
                '/*[local-name()="project"]/*[local-name()="properties"]/*[local-name()="maven.compiler.source"]',
                "$activePlugins/*[local-name()=`"target`"]",
                "$managedPlugins/*[local-name()=`"target`"]",
                '/*[local-name()="project"]/*[local-name()="properties"]/*[local-name()="maven.compiler.target"]'
            )
            $resolvedJdk = ''
            foreach ($entry in $pomChain) {
                foreach ($xp in $jdkXPaths) {
                    $node = $entry.Pom.SelectSingleNode($xp)
                    if ($null -eq $node) { continue }
                    $val = Resolve-InitMavenPropertyValue -Value ([string]$node.InnerText) -Properties $props
                    if ($val -match '^(?:1[._])?\d+(?:\.\d+)?$' -and $val -notmatch '^\$\{') {
                        $resolvedJdk = $val
                        break
                    }
                }
                if (-not [string]::IsNullOrWhiteSpace($resolvedJdk)) { break }
            }
            if (-not [string]::IsNullOrWhiteSpace($resolvedJdk)) {
                $targetJdk = "JDK $resolvedJdk"
            }

            foreach ($modNode in $pom.SelectNodes('//*[local-name()="modules"]/*[local-name()="module"]')) {
                $m = ([string]$modNode.InnerText).Trim()
                if (-not [string]::IsNullOrWhiteSpace($m) -and -not $modules.Contains($m)) {
                    $modules.Add($m)
                }
            }
        } catch {
            Write-Warning "解析 $pomPath 失败，将使用默认宿主元数据: $($_.Exception.Message)"
        }
    } else {
        $gradleFiles = @('build.gradle', 'build.gradle.kts', 'settings.gradle', 'settings.gradle.kts')
        $hasGradle = $false
        foreach ($gf in $gradleFiles) {
            if (Test-Path -LiteralPath (Join-Path $RootDir $gf) -PathType Leaf) {
                $hasGradle = $true
                $anchors.Add($gf)
            }
        }
        if ($hasGradle -or (Test-Path -LiteralPath (Join-Path $RootDir 'gradlew.bat') -PathType Leaf) -or (Test-Path -LiteralPath (Join-Path $RootDir 'gradlew') -PathType Leaf)) {
            $buildTool = 'Gradle'
            if (Test-Path -LiteralPath (Join-Path $RootDir 'gradlew.bat') -PathType Leaf) {
                $usesGradleWrapper = $true
                $gradleWindowsWrapper = './gradlew.bat'
            } elseif (Test-Path -LiteralPath (Join-Path $RootDir 'gradlew') -PathType Leaf) {
                $usesGradleWrapper = $true
            }
            foreach ($sf in @('settings.gradle', 'settings.gradle.kts')) {
                $sp = Join-Path $RootDir $sf
                if (-not (Test-Path -LiteralPath $sp -PathType Leaf)) { continue }
                $raw = [System.IO.File]::ReadAllText($sp)
                $noComments = Remove-GradleComments -Text $raw
                $rn = [regex]::Match($noComments, '(?m)rootProject\.name\s*=\s*[''"]([^''"]+)[''"]')
                if ($rn.Success) { $projectName = $rn.Groups[1].Value.Trim() }
                foreach ($m in (Get-GradleIncludedModules -SettingsText $raw)) {
                    if (-not $modules.Contains($m)) {
                        $modules.Add($m)
                    }
                }
            }
            $gradleJdkPatterns = @(
                'JavaLanguageVersion\.of\(\s*[''"]?(\d+)[''"]?\s*\)',
                'jvmToolchain\(\s*[''"]?(\d+)[''"]?\s*\)',
                'options\.release(?:\s*=\s*|\.set\(\s*)(\d+)',
                'sourceCompatibility\s*=\s*(?:JavaVersion\.VERSION_|[''"])?(1[._]\d+|\d+)',
                'targetCompatibility\s*=\s*(?:JavaVersion\.VERSION_|[''"])?(1[._]\d+|\d+)'
            )
            $tryGradleJdkInFile = {
                param([string]$FilePath)
                if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { return $null }
                $rawText = Remove-GradleComments -Text ([System.IO.File]::ReadAllText($FilePath))
                foreach ($pat in $gradleJdkPatterns) {
                    $jm = [regex]::Match($rawText, $pat)
                    if ($jm.Success) { return "JDK $($jm.Groups[1].Value)" }
                }
                return $null
            }
            $foundGradleJdk = $false
            foreach ($bf in @('build.gradle', 'build.gradle.kts')) {
                $hitJdk = & $tryGradleJdkInFile (Join-Path $RootDir $bf)
                if ($null -ne $hitJdk) {
                    $targetJdk = $hitJdk
                    $foundGradleJdk = $true
                    break
                }
            }
            if (-not $foundGradleJdk) {
                $buildSrcDir = Join-Path $RootDir 'buildSrc'
                if (Test-Path -LiteralPath $buildSrcDir -PathType Container) {
                    foreach ($bsf in @('build.gradle', 'build.gradle.kts')) {
                        $hitJdk = & $tryGradleJdkInFile (Join-Path $buildSrcDir $bsf)
                        if ($null -ne $hitJdk) { $targetJdk = $hitJdk; $foundGradleJdk = $true; break }
                    }
                    if (-not $foundGradleJdk) {
                        $buildSrcMain = Join-Path $buildSrcDir 'src/main'
                        if (Test-Path -LiteralPath $buildSrcMain -PathType Container) {
                            $convFiles = @(Get-ChildItem -LiteralPath $buildSrcMain -Recurse -File -ErrorAction SilentlyContinue |
                                Where-Object { $_.Name -like '*.gradle' -or $_.Name -like '*.gradle.kts' } |
                                Sort-Object FullName)
                            foreach ($cf in $convFiles) {
                                $hitJdk = & $tryGradleJdkInFile $cf.FullName
                                if ($null -ne $hitJdk) { $targetJdk = $hitJdk; $foundGradleJdk = $true; break }
                            }
                        }
                    }
                }
            }
            if (-not $foundGradleJdk) {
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
                            $targetJdk = "JDK $($Matches[2])"
                            $foundGradleJdk = $true
                            break
                        }
                    }
                }
            }
            if (-not $foundGradleJdk -and $modules.Count -gt 0) {
                foreach ($modName in ($modules | Sort-Object)) {
                    $modRel = $modName.TrimStart(':').Replace(':', '/')
                    $modDir = Join-Path $RootDir $modRel
                    if (-not (Test-Path -LiteralPath $modDir -PathType Container)) { continue }
                    foreach ($bf in @('build.gradle', 'build.gradle.kts')) {
                        $hitJdk = & $tryGradleJdkInFile (Join-Path $modDir $bf)
                        if ($null -ne $hitJdk) { $targetJdk = $hitJdk; $foundGradleJdk = $true; break }
                    }
                    if ($foundGradleJdk) { break }
                }
            }
        }
    }

    return [pscustomobject]@{
        ProjectName         = $projectName
        BuildTool           = $buildTool
        TargetJdk           = $targetJdk
        Modules             = $modules.ToArray()
        Anchors             = $anchors.ToArray()
        UsesGradleWrapper    = $usesGradleWrapper
        GradleWindowsWrapper = $gradleWindowsWrapper
        UsesMavenWrapper     = $usesMavenWrapper
        MavenWindowsWrapper  = $mavenWindowsWrapper
    }
}

function Render-TemplateContent {
    param(
        [string]$TemplateFileName,
        [hashtable]$Tokens
    )
    $tplPath = Join-Path $templateContextDir $TemplateFileName
    if (-not (Test-Path -LiteralPath $tplPath -PathType Leaf)) {
        throw "INIT_HOST_TEMPLATE_MISSING: $tplPath"
    }
    $text = [System.IO.File]::ReadAllText($tplPath)
    foreach ($k in $Tokens.Keys) {
        $text = $text.Replace("{{$k}}", [string]$Tokens[$k])
    }
    return $text
}

# 0. 前置只读预检：避免模式冲突拦截前创建目录或写入任何文件
$specsFeaturesDir = Join-Path $ws '.ai-specs/features'
$contextDir = Join-Path $ws '.ai-workspace/context'
$policyPath = Join-Path $contextDir 'project-policy.json'
if (-not $Force -and (Test-Path -LiteralPath $policyPath -PathType Leaf)) {
    try {
        $existingPolicyObj = [System.IO.File]::ReadAllText($policyPath) | ConvertFrom-Json
        $existingMode = if ($existingPolicyObj.PSObject.Properties['vcsDeliveryPolicy'] -and $null -ne $existingPolicyObj.vcsDeliveryPolicy -and $existingPolicyObj.vcsDeliveryPolicy.PSObject.Properties['collaborationMode']) {
            [string]$existingPolicyObj.vcsDeliveryPolicy.collaborationMode
        } else { '' }
        $existingIsSolo = $existingMode -in @('solo-unreviewed', 'Solo')
        $existingIsTeam = $existingMode -in @('team-reviewed', 'Team')
        if (($CollaborationMode -eq 'Solo' -and $existingIsTeam) -or ($CollaborationMode -eq 'Team' -and $existingIsSolo)) {
            [Console]::Error.WriteLine("COLLABORATION_MODE_MISMATCH: existing .ai-workspace/context/project-policy.json uses '$existingMode', which conflicts with requested -CollaborationMode '$CollaborationMode'. Pass -Force to switch collaboration mode.")
            exit 1
        }
    } catch {
        [Console]::Error.WriteLine("PROJECT_POLICY_INVALID: failed to parse existing .ai-workspace/context/project-policy.json: $($_.Exception.Message). Fix the JSON or pass -Force to overwrite.")
        exit 1
    }
}

# 1. 创建目标目录
[System.IO.Directory]::CreateDirectory($specsFeaturesDir) | Out-Null
[System.IO.Directory]::CreateDirectory($contextDir) | Out-Null

# 2. 探测宿主项目元数据
$meta = Get-HostProjectMetadata -RootDir $ws
$reviewedAt = ([DateTimeOffset]::UtcNow).ToString('yyyy-MM-dd')
$expiresAt = ([DateTimeOffset]::UtcNow.AddMonths(6)).ToString('yyyy-MM')
$metaOwner = if ($CollaborationMode -eq 'Solo') { 'solo' } else { 'team' }
$contextMetaHeader = if ($meta.Anchors.Count -gt 0) {
    "<!-- context-meta owner:$metaOwner reviewedAt:$reviewedAt expiresAt:$expiresAt anchors:$($meta.Anchors -join ',') -->"
} else {
    "<!-- context-meta owner:$metaOwner reviewedAt:$reviewedAt expiresAt:$expiresAt -->"
}

$modulesMarkdown = if ($meta.Modules.Count -gt 0) {
    ($meta.Modules | ForEach-Object { "- ``$_``：待补充职责与核心入口" }) -join "`n"
} else {
    "- 单模块结构（根目录）：待补充核心包路径与启动入口"
}

$gradleWrapperBin = if ($meta.UsesGradleWrapper) {
    if (([System.OperatingSystem]::IsWindows() -or -not (Test-Path -LiteralPath (Join-Path $ws 'gradlew') -PathType Leaf)) -and -not [string]::IsNullOrWhiteSpace($meta.GradleWindowsWrapper)) {
        $meta.GradleWindowsWrapper
    } else {
        './gradlew'
    }
} else { '' }
$mavenWrapperBin = if ($meta.UsesMavenWrapper) {
    if (([System.OperatingSystem]::IsWindows() -or -not (Test-Path -LiteralPath (Join-Path $ws 'mvnw') -PathType Leaf)) -and -not [string]::IsNullOrWhiteSpace($meta.MavenWindowsWrapper)) {
        $meta.MavenWindowsWrapper
    } else {
        './mvnw'
    }
} else { '' }

$compileCmdText = if ($meta.BuildTool -eq 'Gradle') {
    if ($meta.UsesGradleWrapper) { "$gradleWrapperBin classes" } else { 'gradle classes' }
} elseif ($meta.UsesMavenWrapper) {
    "$mavenWrapperBin -B -DskipTests compile"
} else {
    'mvn -B -DskipTests compile'
}

$compileTestsCmdText = if ($meta.BuildTool -eq 'Gradle') {
    if ($meta.UsesGradleWrapper) { "$gradleWrapperBin testClasses" } else { 'gradle testClasses' }
} elseif ($meta.UsesMavenWrapper) {
    "$mavenWrapperBin -B -DskipTests test-compile"
} else {
    'mvn -B -DskipTests test-compile'
}

$tokens = @{
    CONTEXT_META      = $contextMetaHeader
    PROJECT_NAME      = $meta.ProjectName
    BUILD_TOOL        = $meta.BuildTool
    TARGET_JDK        = $meta.TargetJdk
    MODULES_MARKDOWN  = $modulesMarkdown
    COMPILE_CMD       = $compileCmdText
    COMPILE_TESTS_CMD = $compileTestsCmdText
    TEST_RUNNER_CMD   = 'pwsh -NoProfile -File ./.ai-stack/scripts/run-jvm-tests.ps1'
}

$createdFiles = [System.Collections.Generic.List[string]]::new()

# 3. 幂等渲染 Markdown 上下文骨架
$markdownFiles = @(
    'README.md',
    'project-summary.md',
    'coding-style.md',
    'business-logic-pattern.md',
    'project-tooling.md',
    'defect-checkpoints.md'
)
foreach ($mf in $markdownFiles) {
    $rendered = Render-TemplateContent -TemplateFileName $mf -Tokens $tokens
    $destPath = Join-Path $contextDir $mf
    if (Write-Utf8LfFile -Path $destPath -Content $rendered -Overwrite:$Force) {
        $createdFiles.Add(".ai-workspace/context/$mf")
    }
}

# 4. 幂等生成 project-policy.json（基于 templates/ai-workspace/context/project-policy.json 单一真源，严格满足 project-policy.schema.json）
$policyTemplateRaw = Render-TemplateContent -TemplateFileName 'project-policy.json' -Tokens $tokens
$policyDoc = $policyTemplateRaw | ConvertFrom-Json
if ($CollaborationMode -eq 'Solo') {
    $policyDoc.vcsDeliveryPolicy = [pscustomobject][ordered]@{
        collaborationMode = 'solo-unreviewed'
        hostCode          = 'auto-push'
        aiWorkspace       = 'shared-repo'
        aiSpecs           = 'shared-repo'
    }
}
if (Write-Utf8LfFile -Path $policyPath -Content ($policyDoc | ConvertTo-Json -Depth 10) -Overwrite:$Force) {
    $createdFiles.Add('.ai-workspace/context/project-policy.json')
}

# 5. 幂等生成 verification-commands.json（基于 templates/ai-workspace/context/verification-commands.json 单一真源，按构建工具适配）
$vcTemplateRaw = Render-TemplateContent -TemplateFileName 'verification-commands.json' -Tokens $tokens
$verificationCommandsDoc = $vcTemplateRaw | ConvertFrom-Json
if ($meta.BuildTool -eq 'Gradle') {
    $compileCmdLine = if ($meta.UsesGradleWrapper) {
        "`$ErrorActionPreference='Stop'; `$g = if ([System.OperatingSystem]::IsWindows()) { if (Test-Path -LiteralPath './gradlew.bat' -PathType Leaf) { './gradlew.bat' } else { 'gradle' } } else { if (Test-Path -LiteralPath './gradlew' -PathType Leaf) { './gradlew' } else { 'gradle' } }; & `$g classes; exit `$LASTEXITCODE"
    } else {
        "`$ErrorActionPreference='Stop'; & gradle classes; exit `$LASTEXITCODE"
    }
    $compileTestsCmdLine = if ($meta.UsesGradleWrapper) {
        "`$ErrorActionPreference='Stop'; `$g = if ([System.OperatingSystem]::IsWindows()) { if (Test-Path -LiteralPath './gradlew.bat' -PathType Leaf) { './gradlew.bat' } else { 'gradle' } } else { if (Test-Path -LiteralPath './gradlew' -PathType Leaf) { './gradlew' } else { 'gradle' } }; & `$g testClasses; exit `$LASTEXITCODE"
    } else {
        "`$ErrorActionPreference='Stop'; & gradle testClasses; exit `$LASTEXITCODE"
    }
    $verificationCommandsDoc.commands.compile.arguments = @('-NoProfile', '-Command', $compileCmdLine)
    $verificationCommandsDoc.commands.'compile-tests'.arguments = @('-NoProfile', '-Command', $compileTestsCmdLine)
} elseif ($meta.BuildTool -eq 'Maven' -and $meta.UsesMavenWrapper) {
    $compileCmdLine = "`$ErrorActionPreference='Stop'; `$m = if ([System.OperatingSystem]::IsWindows()) { if (Test-Path -LiteralPath './mvnw.cmd' -PathType Leaf) { './mvnw.cmd' } elseif (Test-Path -LiteralPath './mvnw.bat' -PathType Leaf) { './mvnw.bat' } else { 'mvn' } } else { if (Test-Path -LiteralPath './mvnw' -PathType Leaf) { './mvnw' } else { 'mvn' } }; & `$m -B '-DskipTests' compile; exit `$LASTEXITCODE"
    $compileTestsCmdLine = "`$ErrorActionPreference='Stop'; `$m = if ([System.OperatingSystem]::IsWindows()) { if (Test-Path -LiteralPath './mvnw.cmd' -PathType Leaf) { './mvnw.cmd' } elseif (Test-Path -LiteralPath './mvnw.bat' -PathType Leaf) { './mvnw.bat' } else { 'mvn' } } else { if (Test-Path -LiteralPath './mvnw' -PathType Leaf) { './mvnw' } else { 'mvn' } }; & `$m -B '-DskipTests' test-compile; exit `$LASTEXITCODE"
    $verificationCommandsDoc.commands.compile.arguments = @('-NoProfile', '-Command', $compileCmdLine)
    $verificationCommandsDoc.commands.'compile-tests'.arguments = @('-NoProfile', '-Command', $compileTestsCmdLine)
}
$vcPath = Join-Path $contextDir 'verification-commands.json'
if (Write-Utf8LfFile -Path $vcPath -Content ($verificationCommandsDoc | ConvertTo-Json -Depth 10) -Overwrite:$Force) {
    $createdFiles.Add('.ai-workspace/context/verification-commands.json')
}

# 6. 幂等生成 verification-inputs.json（严格满足 verification-inputs.schema.json）
$viTemplate = Render-TemplateContent -TemplateFileName 'verification-inputs.json' -Tokens $tokens
$viPath = Join-Path $contextDir 'verification-inputs.json'
if (Write-Utf8LfFile -Path $viPath -Content $viTemplate -Overwrite:$Force) {
    $createdFiles.Add('.ai-workspace/context/verification-inputs.json')
}

# 6b. 幂等生成默认 .ai-workspace/.gitignore 与 .ai-specs/.gitignore（Team 与 Solo 均忽略本地运行与锁产物）
$wsGitignoreTpl = Join-Path $stackRoot 'templates/ai-workspace/.gitignore'
if (Test-Path -LiteralPath $wsGitignoreTpl -PathType Leaf) {
    $wsGitignorePath = Join-Path $ws '.ai-workspace/.gitignore'
    $wsGitignoreContent = [System.IO.File]::ReadAllText($wsGitignoreTpl)
    if (Write-Utf8LfFile -Path $wsGitignorePath -Content $wsGitignoreContent -Overwrite:$Force) {
        $createdFiles.Add('.ai-workspace/.gitignore')
    }
}
$specsGitignorePath = Join-Path $ws '.ai-specs/.gitignore'
$specsGitignoreContent = @(
    '# AI SOP specs runtime & lock files',
    '/.runtime/',
    '.workflow-owner.json',
    '*.lock',
    '.workflow-mutation.lock',
    '*.log',
    '*.tmp'
) -join "`n"
if (Write-Utf8LfFile -Path $specsGitignorePath -Content $specsGitignoreContent -Overwrite:$Force) {
    $createdFiles.Add('.ai-specs/.gitignore')
}

# 7. 幂等更新根 .gitignore
$gitignorePath = Join-Path $ws '.gitignore'
$gitmodulesPath = Join-Path $ws '.gitmodules'
$hasAiSopSubmodule = $false
$hasAiStackSubmodule = $false
if (Test-Path -LiteralPath $gitmodulesPath -PathType Leaf) {
    $gmText = [System.IO.File]::ReadAllText($gitmodulesPath)
    if ($gmText -match '(?m)^\s*path\s*=\s*\.ai-sop\s*$') {
        $hasAiSopSubmodule = $true
    }
    if ($gmText -match '(?m)^\s*path\s*=\s*\.ai-stack\s*$') {
        $hasAiStackSubmodule = $true
    }
}

$requiredIgnoreEntries = if ($CollaborationMode -eq 'Solo') {
    $soloEntries = [System.Collections.Generic.List[string]]::new()
    if (-not $hasAiSopSubmodule) {
        $soloEntries.Add('.ai-sop/')
    }
    if (-not $hasAiStackSubmodule) {
        $soloEntries.Add('.ai-stack/')
    }
    foreach ($entry in @(
        '.ai-workspace/.runtime/',
        '.ai-workspace/.artifacts/',
        '.ai-workspace/.external/',
        '.ai-workspace/trusted-siblings.json',
        '.ai-workspace/trusted-siblings.local.json',
        '.ai-workspace/studio-whole-review/',
        '.ai-specs/.runtime/',
        '.ai-sop-staging/',
        '.agents/',
        '.claude/',
        '.codex/',
        '.cursor/',
        '.github/hooks/ai-sop.json',
        '.github/hook-wrapper.ps1',
        '.pi/'
    )) {
        $soloEntries.Add($entry)
    }
    $soloEntries.ToArray()
} else {
    $teamEntries = [System.Collections.Generic.List[string]]::new()
    if (-not $hasAiSopSubmodule) {
        $teamEntries.Add('.ai-sop/')
    }
    if (-not $hasAiStackSubmodule) {
        $teamEntries.Add('.ai-stack/')
    }
    foreach ($entry in @(
        '.ai-workspace/',
        '.ai-specs/',
        '.ai-sop-staging/',
        '.agents/',
        '.claude/',
        '.codex/',
        '.cursor/',
        '.github/hooks/ai-sop.json',
        '.github/hook-wrapper.ps1',
        '.pi/'
    )) {
        $teamEntries.Add($entry)
    }
    $teamEntries.ToArray()
}

$existingLines = if (Test-Path -LiteralPath $gitignorePath -PathType Leaf) {
    @(([System.IO.File]::ReadAllText($gitignorePath) -replace "`r`n", "`n") -split "`n")
} else {
    @()
}
$gitignoreUpdated = $false
if ($Force -and $CollaborationMode -eq 'Solo' -and $existingLines.Count -gt 0) {
    # Team -> Solo -Force: remove top-level .ai-workspace/.ai-specs ignores so Solo can commit them.
    $filtered = [System.Collections.Generic.List[string]]::new()
    $removedAny = $false
    foreach ($line in $existingLines) {
        $normLine = $line.Trim().Trim('/')
        if ($normLine -in @('.ai-workspace', '.ai-specs')) {
            $removedAny = $true
            continue
        }
        $filtered.Add($line)
    }
    if ($removedAny) {
        $existingLines = $filtered.ToArray()
        [System.IO.File]::WriteAllBytes($gitignorePath, $utf8NoBom.GetBytes((($existingLines -join "`n").TrimEnd("`n") + "`n")))
        $gitignoreUpdated = $true
    }
} elseif ($Force -and $CollaborationMode -eq 'Team' -and $existingLines.Count -gt 0) {
    # Solo -> Team -Force: remove redundant Solo-only fine-grained .ai-workspace entries.
    $soloOnlyEntries = @(
        '.ai-workspace/.runtime',
        '.ai-workspace/.artifacts',
        '.ai-workspace/.external',
        '.ai-workspace/trusted-siblings.json',
        '.ai-workspace/trusted-siblings.local.json',
        '.ai-workspace/studio-whole-review',
        '.ai-specs/.runtime'
    )
    $filtered = [System.Collections.Generic.List[string]]::new()
    $removedAny = $false
    foreach ($line in $existingLines) {
        $normLine = $line.Trim().Trim('/')
        if ($normLine -in $soloOnlyEntries) {
            $removedAny = $true
            continue
        }
        $filtered.Add($line)
    }
    if ($removedAny) {
        $existingLines = $filtered.ToArray()
        [System.IO.File]::WriteAllBytes($gitignorePath, $utf8NoBom.GetBytes((($existingLines -join "`n").TrimEnd("`n") + "`n")))
        $gitignoreUpdated = $true
    }
}
$existingSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
foreach ($line in $existingLines) {
    $trimmed = $line.Trim()
    if (-not [string]::IsNullOrEmpty($trimmed)) {
        [void]$existingSet.Add($trimmed.Trim('/'))
    }
}
$missingEntries = [System.Collections.Generic.List[string]]::new()
foreach ($entry in $requiredIgnoreEntries) {
    if (-not $existingSet.Contains($entry.Trim('/'))) {
        $missingEntries.Add($entry)
    }
}

if ($missingEntries.Count -gt 0) {
    $baseContent = if (Test-Path -LiteralPath $gitignorePath -PathType Leaf) {
        ([System.IO.File]::ReadAllText($gitignorePath) -replace "`r`n", "`n").TrimEnd("`n")
    } else {
        ''
    }
    $appendBlock = @("# AI SOP ($CollaborationMode mode)") + $missingEntries.ToArray()
    $newContent = if ([string]::IsNullOrEmpty($baseContent)) {
        ($appendBlock -join "`n") + "`n"
    } else {
        $baseContent + "`n`n" + ($appendBlock -join "`n") + "`n"
    }
    [System.IO.File]::WriteAllBytes($gitignorePath, $utf8NoBom.GetBytes($newContent))
    $gitignoreUpdated = $true
}

$nextSteps = @()
if ($CollaborationMode -eq 'Team') {
    if (Test-Path -LiteralPath (Join-Path $ws '.git')) {
        $trackedLayered = @(& git -C $ws ls-files -- .ai-workspace .ai-specs 2>$null | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($LASTEXITCODE -eq 0 -and $trackedLayered.Count -gt 0) {
            $warnMsg = "SOLO_TO_TEAM_TRACKED_FILES: Host Git still tracks $($trackedLayered.Count) file(s) under .ai-workspace/ or .ai-specs/; run 'git rm -r --cached .ai-workspace .ai-specs' so .gitignore takes effect."
            $nextSteps += $warnMsg
            [Console]::Error.WriteLine("[WARN] $warnMsg")
        }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $ws '.ai-workspace/.git'))) {
        $nextSteps += 'Initialize or clone the team L3 workspace repository into .ai-workspace/'
    }
    if (-not (Test-Path -LiteralPath (Join-Path $ws '.ai-specs/.git'))) {
        $nextSteps += 'Initialize or clone the team specs repository into .ai-specs/ (resolves Doctor SPECS_IGNORED warning)'
    }
}
$hasT4Batches = $false
if (Test-Path -LiteralPath $vcPath -PathType Leaf) {
    try {
        $existingVc = Get-Content -LiteralPath $vcPath -Raw | ConvertFrom-Json -ErrorAction Stop
        if ($null -ne $existingVc -and $null -ne $existingVc.tierGates -and $null -ne $existingVc.tierGates.T4 -and @($existingVc.tierGates.T4.requiredBatches).Count -gt 0) {
            $hasT4Batches = $true
        }
    } catch {}
}
if (-not $hasT4Batches) {
    $nextSteps += 'Optional T4 gate: configure tierGates.T4.requiredBatches in .ai-workspace/context/verification-commands.json before running T4 tasks (otherwise T4 Complete fails closed with T4_HOST_GATES_UNCONFIGURED; see .ai-stack/README.md)'
}
if ($meta.BuildTool -eq 'Generic JVM') {
    $nextSteps += 'No pom.xml or build.gradle(.kts) detected yet; verification-commands.json defaulted to Maven commands. Once you add a build descriptor, update compile/compile-tests or re-run InitHost -Force.'
}

Write-Output ([ordered]@{
    status              = 'OK'
    stack               = 'agent-sop-java-game'
    workspaceRoot       = $ws
    projectName         = $meta.ProjectName
    buildTool           = $meta.BuildTool
    targetJdk           = $meta.TargetJdk
    modules             = $meta.Modules
    collaborationMode   = $CollaborationMode
    specsDirectory      = $specsFeaturesDir
    createdFiles        = $createdFiles.ToArray()
    gitignoreUpdated    = $gitignoreUpdated
    gitignoreAddedCount = $missingEntries.Count
    nextSteps           = $nextSteps
} | ConvertTo-Json -Depth 6)
exit 0
