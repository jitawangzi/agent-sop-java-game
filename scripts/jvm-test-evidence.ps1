#requires -Version 7.0
# JVM 测试报告核验库：将 JUnit XML 报告校验与 Maven/Gradle 调用分离，
# 严格拦截零执行、过期报告、跳过用例、目标清单缺失以及拼写错误的测试选择器。

function Read-ExpectedJvmTests {
    <#
    .SYNOPSIS
        读取可选的预期测试目标清单，在构建前拒绝空清单或格式非法条目。
    .PARAMETER Path
        JSON 字符串数组文件路径；条目为完整类名或完整类名#方法名，空路径表示不启用额外清单校验。
    .OUTPUTS
        已校验的预期目标字符串数组；方法名支持 Surefire/Gradle 报告名或不带参数的方法名。
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string]$Path = ''
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return
    }
    $resolvedPath = [System.IO.Path]::GetFullPath($Path, (Get-Location).Path)
    if (-not (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
        throw "JAVA_EXPECTATIONS_INVALID: 目标清单文件不存在: $Path"
    }

    try {
        $items = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($resolvedPath)) -NoEnumerate
    } catch {
        throw "JAVA_EXPECTATIONS_INVALID: 目标清单 JSON 解析失败 ($Path): $($_.Exception.Message)"
    }

    if ($items -isnot [array] -or $items.Count -eq 0) {
        throw 'JAVA_EXPECTATIONS_INVALID: 目标清单必须为非空 JSON 字符串数组。'
    }

    foreach ($item in $items) {
        if (
            $item -isnot [string] -or
            $item -notmatch '^[A-Za-z_$][\w$]*(?:\.[A-Za-z_$][\w$]*)+(?:#[^#\r\n]+)?$' -or
            $item -cne $item.Trim()
        ) {
            throw "JAVA_EXPECTATIONS_INVALID: 无效目标 '$item'"
        }
        $item
    }
}

function Test-JvmClassNameMatch {
    param(
        [string]$ActualClass,
        [string]$SelectorClass
    )
    if ([string]::IsNullOrWhiteSpace($ActualClass) -or [string]::IsNullOrWhiteSpace($SelectorClass)) {
        return $false
    }
    if ($ActualClass -ceq $SelectorClass) { return $true }
    if ($ActualClass.EndsWith(".$SelectorClass", [System.StringComparison]::Ordinal)) { return $true }
    if ($ActualClass.EndsWith("`$$SelectorClass", [System.StringComparison]::Ordinal)) { return $true }
    # Support JUnit 5 @Nested inner test classes: OuterTest$InnerTests
    if ($ActualClass.StartsWith("$SelectorClass`$", [System.StringComparison]::Ordinal)) { return $true }
    if ($ActualClass.Contains(".$SelectorClass`$", [System.StringComparison]::Ordinal)) { return $true }
    if ($ActualClass.Contains("`$$SelectorClass`$", [System.StringComparison]::Ordinal)) { return $true }
    return $false
}

function Test-JvmMethodNameMatch {
    param(
        [string]$ActualMethod,
        [string]$SelectorMethod
    )
    if ([string]::IsNullOrWhiteSpace($ActualMethod) -or [string]::IsNullOrWhiteSpace($SelectorMethod)) {
        return $false
    }
    if ($ActualMethod -ceq $SelectorMethod) { return $true }
    # 不带括号的方法名兼容 JUnit 5 参数化调用 name(Type)[1] 与 Gradle JUnit 5 的 name() 格式。
    if ($SelectorMethod -notmatch '[\(\[]') {
        $normalized = $ActualMethod -replace '[\(\[].*$', ''
        if ($normalized -ceq $SelectorMethod) { return $true }
    }
    return $false
}

function Test-JvmSelectorTokenMatched {
    param(
        [object[]]$ExecutedCases,
        [string]$Token
    )

    if ($Token.Contains('#')) {
        $parts = $Token -split '#', 2
        $classPart = $parts[0]
        $methodPart = $parts[1]
        foreach ($c in $ExecutedCases) {
            if (
                (Test-JvmClassNameMatch -ActualClass $c.Class -SelectorClass $classPart) -and
                (Test-JvmMethodNameMatch -ActualMethod $c.Name -SelectorMethod $methodPart)
            ) {
                return $true
            }
        }
        return $false
    }

    foreach ($c in $ExecutedCases) {
        if (Test-JvmClassNameMatch -ActualClass $c.Class -SelectorClass $Token) {
            return $true
        }
    }

    # 兼容 Gradle `--tests com.example.FooTest.barMethod` 点号分隔的方法选择器。
    $lastDot = $Token.LastIndexOf('.')
    if ($lastDot -gt 0 -and $lastDot -lt ($Token.Length - 1)) {
        $maybeClass = $Token.Substring(0, $lastDot)
        $maybeMethod = $Token.Substring($lastDot + 1)
        foreach ($c in $ExecutedCases) {
            if (
                (Test-JvmClassNameMatch -ActualClass $c.Class -SelectorClass $maybeClass) -and
                (Test-JvmMethodNameMatch -ActualMethod $c.Name -SelectorMethod $maybeMethod)
            ) {
                return $true
            }
        }
    }

    return $false
}

function Assert-JvmTestEvidence {
    <#
    .SYNOPSIS
        核对本轮新生成的 JUnit XML 报告，拦截零执行、过期报告、失败、指定/预期用例跳过与缺失预期目标。
    .PARAMETER ReportFiles
        构建完成后的 JUnit/Surefire XML 文件集合。
    .PARAMETER Before
        构建前按绝对路径记录的 LastWriteTimeUtc.Ticks 字典，用于剔除未刷新的过期报告。
    .PARAMETER ExpectedTests
        可选预期目标清单（完整类名或完整类名#方法名）。
    .PARAMETER RequestedTestSelector
        可选测试选择器（如 -Test 参数），用于拦截拼写错误导致零匹配的场景。
    .OUTPUTS
        包含 Executed、Reports、Expected 字段的核验摘要对象。
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()]
        [System.IO.FileInfo[]]$ReportFiles = @(),

        [System.Collections.IDictionary]$Before = @{},

        [AllowEmptyCollection()]
        [string[]]$ExpectedTests = @(),

        [AllowEmptyString()]
        [string]$RequestedTestSelector = ''
    )

    $cases = [System.Collections.Generic.List[object]]::new()
    $reports = 0
    $suiteFailures = 0

    foreach ($file in $ReportFiles) {
        if ($null -eq $file) { continue }
        # 文件存在且时间戳未变化视为历史遗留的过期报告，不得充当本轮执行证据。
        if ($Before.Contains($file.FullName) -and $Before[$file.FullName] -eq $file.LastWriteTimeUtc.Ticks) {
            continue
        }
        try {
            $xmlSettings = [System.Xml.XmlReaderSettings]::new()
            $xmlSettings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
            $xmlSettings.XmlResolver = $null
            $report = [System.Xml.XmlDocument]::new()
            $report.XmlResolver = $null
            $sr = [System.IO.StringReader]::new([System.IO.File]::ReadAllText($file.FullName))
            try {
                $xr = [System.Xml.XmlReader]::Create($sr, $xmlSettings)
                try {
                    $report.Load($xr)
                } finally {
                    $xr.Dispose()
                }
            } finally {
                $sr.Dispose()
            }
        } catch {
            throw "JAVA_TEST_REPORT_INVALID: 无法解析测试报告 '$($file.FullName)': $($_.Exception.Message)"
        }

        foreach ($suite in $report.SelectNodes('//*[local-name()="testsuite"]')) {
            $failAttr = $suite.GetAttribute('failures')
            $errAttr = $suite.GetAttribute('errors')
            $failVal = 0
            $errVal = 0
            if (-not [string]::IsNullOrWhiteSpace($failAttr)) {
                if (-not [int]::TryParse($failAttr.Trim(), [ref]$failVal) -or $failVal -lt 0) {
                    throw "JAVA_TEST_REPORT_INVALID: 测试报告 '$($file.FullName)' 的 testsuite/@failures 非法: '$failAttr'"
                }
            }
            if (-not [string]::IsNullOrWhiteSpace($errAttr)) {
                if (-not [int]::TryParse($errAttr.Trim(), [ref]$errVal) -or $errVal -lt 0) {
                    throw "JAVA_TEST_REPORT_INVALID: 测试报告 '$($file.FullName)' 的 testsuite/@errors 非法: '$errAttr'"
                }
            }
            $suiteFailures += ($failVal + $errVal)
        }

        foreach ($case in $report.SelectNodes('//*[local-name()="testcase"]')) {
            $statusAttr = ([string]$case.GetAttribute('status')).Trim().ToLowerInvariant()
            $isSkipped = ($null -ne $case.SelectSingleNode('*[local-name()="skipped"]')) -or ($statusAttr -in @('skipped', 'disabled'))
            $isFailed = $null -ne $case.SelectSingleNode('*[local-name()="failure" or local-name()="error"]')
            $cases.Add([pscustomobject]@{
                Class   = $case.GetAttribute('classname')
                Name    = $case.GetAttribute('name')
                Skipped = $isSkipped
                Failed  = $isFailed
            })
        }
        $reports++
    }

    if ($suiteFailures -gt 0 -or @($cases | Where-Object { $_.Failed }).Count -gt 0) {
        throw 'JAVA_TESTS_FAILED: 本轮测试报告包含失败或错误用例。'
    }

    $executedCases = @($cases | Where-Object { -not $_.Skipped })
    $executed = $executedCases.Count
    if ($executed -le 0 -or $reports -le 0) {
        $selectorHint = if ([string]::IsNullOrWhiteSpace($RequestedTestSelector)) { '' } else { " (selector=$RequestedTestSelector)" }
        throw "JAVA_TESTS_NOT_EXECUTED: 本轮没有新的实际执行用例${selectorHint}，禁止以 BUILD SUCCESS 冒充测试通过。"
    }

    if (-not [string]::IsNullOrWhiteSpace($RequestedTestSelector)) {
        $skippedCases = @($cases | Where-Object { $_.Skipped })
        foreach ($rawToken in ($RequestedTestSelector -split ',')) {
            $token = $rawToken.Trim()
            if ([string]::IsNullOrWhiteSpace($token)) { continue }
            if ($token.StartsWith('!')) { continue }
            $toWildRegex = {
                param([string]$pat)
                $esc = [regex]::Escape($pat)
                $esc = $esc -replace '\\\*', '.*' -replace '\\\?', '.' -replace '%', '.*'
                return '^' + $esc + '$'
            }
            $testWildMatch = {
                param([object[]]$Pool, [string]$ClassPattern, [string]$MethodPattern)
                $clsIsWild = ($ClassPattern -match '[\*\?%]')
                $clsRx = if ($clsIsWild) { & $toWildRegex $ClassPattern } else { '' }
                $hasMethod = -not [string]::IsNullOrWhiteSpace($MethodPattern)
                $mIsWild = $hasMethod -and ($MethodPattern -match '[\*\?%]')
                $mRx = if ($mIsWild) { & $toWildRegex $MethodPattern } else { '' }
                foreach ($c in $Pool) {
                    $cls = [string]$c.Class
                    $clsOk = if ($clsIsWild) {
                        $simpleCls = if ($cls.Contains('.')) { $cls.Substring($cls.LastIndexOf('.') + 1) } else { $cls }
                        $outerCls = if ($cls.Contains('$')) { $cls.Substring(0, $cls.IndexOf('$')) } else { $cls }
                        $outerSimple = if ($outerCls.Contains('.')) { $outerCls.Substring($outerCls.LastIndexOf('.') + 1) } else { $outerCls }
                        ($cls -cmatch $clsRx) -or ($simpleCls -cmatch $clsRx) -or ($outerCls -cmatch $clsRx) -or ($outerSimple -cmatch $clsRx)
                    } else {
                        Test-JvmClassNameMatch -ActualClass $cls -SelectorClass $ClassPattern
                    }
                    if (-not $clsOk) { continue }
                    if (-not $hasMethod) { return $true }
                    $mName = [string]$c.Name
                    $mOk = if ($mIsWild) {
                        $baseM = ($mName -replace '(\(.*|\[\d+\].*)$', '')
                        ($mName -cmatch $mRx) -or ($baseM -cmatch $mRx)
                    } else {
                        Test-JvmMethodNameMatch -ActualMethod $mName -SelectorMethod $MethodPattern
                    }
                    if ($mOk) { return $true }
                }
                return $false
            }
            if ($token.Contains('#')) {
                $parts = $token -split '#', 2
                $classPart = $parts[0].Trim()
                $methodSpec = $parts[1].Trim()
                $methodTokens = @($methodSpec -split '\+' | ForEach-Object { $_.Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                $positiveMethodCount = 0
                foreach ($m in $methodTokens) {
                    if ($m.StartsWith('!')) { continue }
                    $positiveMethodCount++
                    $expanded = "$classPart#$m"
                    if (-not (& $testWildMatch $executedCases $classPart $m)) {
                        throw "JAVA_TESTS_NOT_EXECUTED: 测试选择器 '$expanded' 在本轮新报告中匹配 0 个实际执行用例，请检查类名或方法名拼写。"
                    }
                    if ($skippedCases.Count -gt 0 -and (& $testWildMatch $skippedCases $classPart $m)) {
                        throw "JAVA_TESTS_SKIPPED: 测试选择器 '$expanded' 存在被跳过(@Disabled)用例，禁止部分跳过洗绿。"
                    }
                }
                if ($positiveMethodCount -eq 0) {
                    if (-not (& $testWildMatch $executedCases $classPart '')) {
                        throw "JAVA_TESTS_NOT_EXECUTED: 测试选择器 '$token' 在本轮新报告中匹配 0 个实际执行用例，请检查类名或方法名拼写。"
                    }
                }
                continue
            }
            if ($token -match '[\*\?%]') {
                if (-not (& $testWildMatch $executedCases $token '')) {
                    throw "JAVA_TESTS_NOT_EXECUTED: 通配符测试选择器 '$token' 在本轮新报告中匹配 0 个实际执行用例，请检查类名或方法名拼写。"
                }
                if ($skippedCases.Count -gt 0 -and (& $testWildMatch $skippedCases $token '')) {
                    throw "JAVA_TESTS_SKIPPED: 通配符测试选择器 '$token' 存在被跳过(@Disabled)用例，禁止部分跳过洗绿。"
                }
                continue
            }
            if (-not (Test-JvmSelectorTokenMatched -ExecutedCases $executedCases -Token $token)) {
                throw "JAVA_TESTS_NOT_EXECUTED: 测试选择器 '$token' 在本轮新报告中匹配 0 个实际执行用例，请检查类名或方法名拼写。"
            }
            if ($skippedCases.Count -gt 0 -and (Test-JvmSelectorTokenMatched -ExecutedCases $skippedCases -Token $token)) {
                throw "JAVA_TESTS_SKIPPED: 测试选择器 '$token' 存在被跳过(@Disabled)用例，禁止部分跳过洗绿。"
            }
        }
    }

    foreach ($expected in $ExpectedTests) {
        $parts = $expected -split '#', 2
        $matched = @($cases | Where-Object {
            $_.Class -ceq $parts[0] -or
            $_.Class.StartsWith("$($parts[0])`$", [System.StringComparison]::Ordinal)
        })
        if ($parts.Count -eq 2) {
            $matched = @($matched | Where-Object {
                Test-JvmMethodNameMatch -ActualMethod $_.Name -SelectorMethod $parts[1]
            })
        }
        if ($matched.Count -eq 0) {
            throw "JAVA_EXPECTED_TEST_MISSING: $expected"
        }
        $nonSkippedCount = @($matched | Where-Object { -not $_.Skipped }).Count
        $skippedCount = @($matched | Where-Object { $_.Skipped }).Count
        if ($nonSkippedCount -eq 0 -or $skippedCount -gt 0) {
            throw "JAVA_EXPECTED_TEST_SKIPPED: $expected"
        }
    }

    return [pscustomobject]@{
        Executed = $executed
        Reports  = $reports
        Expected = $ExpectedTests.Count
    }
}
