#requires -Version 7.0
<#
.SYNOPSIS
    静态校验 06_design_contract.md 的可执行结构化设计契约三表（STM-* / INV-* / PFS-*，含客户端同步契约列）
    以及可选的 mutation-target、dst-target、quint-spec、pbt-target、exploit-target、spec-grill 元数据块。
.PARAMETER ContractPath
    待校验的单个 06_design_contract.md 文件路径；未传时扫描 .ai-specs/features/*/06_design_contract.md。
.PARAMETER StrictStructuredTables
    强制要求目标契约包含非空的三张核心结构化契约表（STM-*、INV-*、PFS-*）且不含 TODO_CONTRACT_ 占位符。
    注：凡声明了 mutation-target / dst-target / quint-spec / pbt-target / exploit-target 或启用 RequireClientSyncContract 的契约会自动启用三表完整性核验。
.PARAMETER RequireClientSyncContract
    强制要求表 3（PFS-*）声明「客户端同步契约」列且每条 PFS-* 记录均明确写出合法客户端同步口径。
.PARAMETER RequireSpecGrill
    强制要求目标契约包含状态为 PASSED 且 checkedItems == 10 的 <!-- spec-grill: {...} --> 留痕块。
#>
[CmdletBinding()]
param(
    [string]$ContractPath = '',
    [string]$HostRoot = '',
    [switch]$StrictStructuredTables,
    [switch]$RequireClientSyncContract,
    [switch]$RequireSpecGrill,
    [switch]$RequireAtLeastOne
)

$ErrorActionPreference = 'Stop'
$stackRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = if (-not [string]::IsNullOrWhiteSpace($HostRoot)) { [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($HostRoot)) } else { Split-Path -Parent $stackRoot }

$allowedExploitVectors = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
foreach ($vec in @('EXP-01', 'EXP-02', 'EXP-03', 'EXP-04', 'EXP-05', 'EXP-06', 'EXP-07', 'EXP-08')) {
    [void]$allowedExploitVectors.Add($vec)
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
                # CommonMark: backtick fence info string cannot contain backticks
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
            $closePattern = '^\s{0,3}' + [regex]::Escape($fenceChar) + '{' + $fenceLen + ',}\s*$'
            if ($line -match $closePattern) {
                $inFence = $false
                $fenceChar = ''
                $fenceLen = 0
            }
        }
    }
    if ($inFence) {
        throw "DESIGN_CONTRACT_UNCLOSED_MARKDOWN_FENCE: Unclosed Markdown code fence detected in design contract"
    }
    return $cleanLines
}

function Strip-HtmlComments([string]$Text) {
    return [regex]::Replace($Text, '(?s)<!--.*?-->', '')
}

function Strip-MarkdownCodeBlocksAndSpans([string]$Text) {
    $cleanLines = Strip-MarkdownFencesOnly -Text $Text
    $joined = $cleanLines -join "`n"
    return [regex]::Replace($joined, '(?<!`)(`+)(?!`)(?:[^`\r\n]+|(?!\1(?!`))(?>`+))*?(?<!`)\1(?!`)', '')
}

function Split-MarkdownTableRow([string]$Line) {
    $trimmed = $Line.Trim()
    if ($trimmed.StartsWith('|')) { $trimmed = $trimmed.Substring(1) }
    if ($trimmed.EndsWith('|')) { $trimmed = $trimmed.Substring(0, $trimmed.Length - 1) }
    $cells = [System.Collections.Generic.List[string]]::new()
    $sb = [System.Text.StringBuilder]::new()
    $escaped = $false
    $codeFenceLen = 0
    $i = 0
    while ($i -lt $trimmed.Length) {
        $ch = $trimmed[$i]
        if ($codeFenceLen -gt 0) {
            if ($ch -eq '`') {
                $runLen = 0
                while (($i + $runLen) -lt $trimmed.Length -and $trimmed[$i + $runLen] -eq '`') {
                    $runLen++
                }
                [void]$sb.Append($trimmed.Substring($i, $runLen))
                if ($runLen -eq $codeFenceLen) {
                    $codeFenceLen = 0
                }
                $i += $runLen
                continue
            }
            [void]$sb.Append($ch)
            $i++
            continue
        }
        if ($escaped) {
            [void]$sb.Append($ch)
            $escaped = $false
            $i++
            continue
        }
        if ($ch -eq '\') {
            $escaped = $true
            [void]$sb.Append($ch)
            $i++
            continue
        }
        if ($ch -eq '`') {
            $runLen = 0
            while (($i + $runLen) -lt $trimmed.Length -and $trimmed[$i + $runLen] -eq '`') {
                $runLen++
            }
            [void]$sb.Append($trimmed.Substring($i, $runLen))
            $codeFenceLen = $runLen
            $i += $runLen
            continue
        }
        if ($ch -eq '|') {
            $cells.Add($sb.ToString().Trim())
            [void]$sb.Clear()
            $i++
            continue
        }
        [void]$sb.Append($ch)
        $i++
    }
    $cells.Add($sb.ToString().Trim())
    return $cells.ToArray()
}

function Test-MarkdownSeparatorRow([string]$Line) {
    return ($Line -match '^\s*\|?(?:\s*:?-{2,}:?\s*\|)+\s*:?-{2,}:?\s*\|?\s*$')
}

function Test-JavaClassName([string]$Name) {
    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    return ($Name -match '^[A-Za-z_$][A-Za-z0-9_$]*(\.[A-Za-z_$][A-Za-z0-9_$]*)+$')
}

function Test-HexModuleId([string]$Value) {
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    return ($Value -match '^0x[0-9a-fA-F]+$')
}

function Test-JsonNumber([object]$Value) {
    if ($null -eq $Value) { return $false }
    return ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal] -or $Value -is [float])
}

function Test-PositiveInt([object]$Value) {
    if ($null -eq $Value) { return $false }
    if ($Value -is [int] -or $Value -is [long]) {
        return ([long]$Value -gt 0)
    }
    return $false
}

function Test-NonNegativeInt([object]$Value) {
    if ($null -eq $Value) { return $false }
    if ($Value -is [int] -or $Value -is [long]) {
        return ([long]$Value -ge 0)
    }
    return $false
}

function Assert-ValidPfsClientSyncContract([System.Collections.Generic.List[string]]$UnfencedLines, [string]$FilePath, [bool]$MustRequireSyncColumn) {
    $foundPfsTable = $false
    $foundSyncColumn = $false
    $totalPfsRows = 0
    foreach ($scanLine in $UnfencedLines) {
        if ($scanLine -match '^\s*\|\s*(?:[*_~`]+\s*)?PFS-\d+(?:\s*[*_~`]+)?(?:\s+[^|\r\n]+)?\s*\|') {
            $totalPfsRows++
        }
    }
    $validatedPfsRows = 0
    $idx = 0

    while ($idx -lt $UnfencedLines.Count) {
        $line = $UnfencedLines[$idx]
        if ($line -match '^\s*\|' -and ($idx + 1 -lt $UnfencedLines.Count) -and (Test-MarkdownSeparatorRow $UnfencedLines[$idx + 1])) {
            $headers = Split-MarkdownTableRow $line
            $dataRows = [System.Collections.Generic.List[string]]::new()
            $rowIdx = $idx + 2
            while ($rowIdx -lt $UnfencedLines.Count -and $UnfencedLines[$rowIdx] -match '^\s*\|') {
                $dataRows.Add($UnfencedLines[$rowIdx])
                $rowIdx++
            }

            $pfsRows = [System.Collections.Generic.List[string]]::new()
            foreach ($dr in $dataRows) {
                $rowCells = Split-MarkdownTableRow $dr
                if ($rowCells.Count -gt 0) {
                    $firstCellClean = ($rowCells[0] -replace '[*_~`]', '').Trim()
                    if ($firstCellClean -match '^PFS-\d+\b') {
                        $pfsRows.Add($dr)
                    }
                }
            }

            if ($pfsRows.Count -gt 0) {
                $foundPfsTable = $true
                $syncColIdx = -1
                for ($h = 0; $h -lt $headers.Count; $h++) {
                    if ($headers[$h] -match '客户端同步契约|同步契约') {
                        $syncColIdx = $h
                        break
                    }
                }

                if ($syncColIdx -ge 0) {
                    $foundSyncColumn = $true
                    foreach ($pfsRow in $pfsRows) {
                        $validatedPfsRows++
                        $cells = Split-MarkdownTableRow $pfsRow
                        $pfsId = if ($cells.Count -gt 0) { ($cells[0] -replace '[*_~`]', '').Trim() } else { 'PFS-?' }
                        if ($syncColIdx -ge $cells.Count) {
                            throw "INVALID_PFS_CLIENT_SYNC_CELL: Row '$pfsId' is missing the client sync contract column cell in $FilePath"
                        }
                        $syncCell = $cells[$syncColIdx].Trim(' ', '`', '*', '_')
                        if ([string]::IsNullOrWhiteSpace($syncCell) -or
                            $syncCell -match '^(?:-+|N/A|TBD|TODO|无|待定|空)$' -or
                            $syncCell -match 'TODO_CONTRACT_') {
                            throw "INVALID_PFS_CLIENT_SYNC_CELL: Row '$pfsId' has empty or placeholder client sync contract '$syncCell' in $FilePath"
                        }
                        if ($syncCell -notmatch '(LoginResponse|FullSync|全量|Response|Push|无前端视图)') {
                            throw "INVALID_PFS_CLIENT_SYNC_CELL: Row '$pfsId' client sync contract '$syncCell' must specify explicit sync mode (LoginResponse/FullSync/全量/Response/Push/无前端视图) in $FilePath"
                        }
                    }
                } elseif ($MustRequireSyncColumn) {
                    throw "MISSING_PFS_CLIENT_SYNC_COLUMN: Table PFS-* must declare a '客户端同步契约' column in $FilePath"
                }
            }

            $idx = $rowIdx
            continue
        }
        $idx++
    }

    if (($MustRequireSyncColumn -or $foundSyncColumn) -and ($validatedPfsRows -lt $totalPfsRows)) {
        throw "INVALID_PFS_CLIENT_SYNC_CELL: Found $($totalPfsRows - $validatedPfsRows) orphan PFS-* row(s) detached from a valid header+separator table (e.g. split by blank lines) in $FilePath"
    }
    if ($MustRequireSyncColumn -and (-not $foundPfsTable -or -not $foundSyncColumn)) {
        throw "MISSING_PFS_CLIENT_SYNC_COLUMN: Structured contract must include a PFS-* table with a valid '客户端同步契约' column in $FilePath"
    }
    return $foundSyncColumn
}

function Assert-ValidDesignContract([string]$FilePath, [bool]$RequireTables, [bool]$ForceClientSync, [bool]$ForceSpecGrill) {
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        throw "DESIGN_CONTRACT_NOT_FOUND: $FilePath"
    }
    $rawContent = [IO.File]::ReadAllText($FilePath, [Text.Encoding]::UTF8)
    $unFencedLines = Strip-MarkdownFencesOnly -Text $rawContent
    $unFencedText = $unFencedLines -join "`n"
    $stripped = Strip-MarkdownCodeBlocksAndSpans -Text $rawContent

    # 1. 可选 mutation-target 元数据校验
    $mutMatches = [regex]::Matches($stripped, '(?s)<!--\s*mutation-target:(.*?)-->')
    if ($mutMatches.Count -gt 1) {
        throw "DUPLICATE_MUTATION_TARGET: Found $($mutMatches.Count) mutation-target blocks in $FilePath (at most 1 allowed)"
    }

    $hasMutationTarget = ($mutMatches.Count -eq 1)
    if ($hasMutationTarget) {
        $rawInner = $mutMatches[0].Groups[1].Value.Trim()
        if (($rawInner -match '[\r\n]') -or -not ($rawInner.StartsWith('{') -and $rawInner.EndsWith('}'))) {
            throw "INVALID_MUTATION_TARGET_FORMAT: mutation-target must be a single-line JSON object in $FilePath"
        }
        $parsed = $null
        try {
            $parsed = ConvertFrom-Json -InputObject $rawInner -ErrorAction Stop
        } catch {
            throw "INVALID_MUTATION_TARGET_JSON: $FilePath -> $($_.Exception.Message)"
        }
        if ($null -eq $parsed.PSObject.Properties['targetClasses'] -or -not ($parsed.targetClasses -is [array]) -or $parsed.targetClasses.Count -eq 0) {
            throw "INVALID_MUTATION_TARGET_CLASSES: targetClasses must be a non-empty string array of Java FQCNs in $FilePath"
        }
        foreach ($cls in $parsed.targetClasses) {
            if (-not ($cls -is [string]) -or -not (Test-JavaClassName $cls) -or $cls -match 'TODO_CONTRACT_') {
                throw "INVALID_MUTATION_TARGET_CLASS_ITEM: '$cls' is not a valid concrete Java FQCN in $FilePath"
            }
        }
        if ($null -eq $parsed.PSObject.Properties['testClasses'] -or -not ($parsed.testClasses -is [array])) {
            throw "INVALID_MUTATION_TEST_CLASSES: testClasses must be a string array in $FilePath"
        }
        foreach ($tcls in $parsed.testClasses) {
            if (-not ($tcls -is [string]) -or -not (Test-JavaClassName $tcls) -or $tcls -match 'TODO_CONTRACT_') {
                throw "INVALID_MUTATION_TEST_CLASS_ITEM: '$tcls' is not a valid concrete Java FQCN in $FilePath"
            }
        }
        $hasAcceptanceIds = ($null -ne $parsed.PSObject.Properties['acceptanceModuleIds'] -and ($parsed.acceptanceModuleIds -is [array]) -and $parsed.acceptanceModuleIds.Count -gt 0)
        if ($parsed.testClasses.Count -eq 0 -and -not $hasAcceptanceIds) {
            throw "EMPTY_MUTATION_PROBES: mutation-target must specify at least one testClasses entry or non-empty acceptanceModuleIds in $FilePath"
        }
        if ($null -ne $parsed.PSObject.Properties['acceptanceModuleIds']) {
            if (-not ($parsed.acceptanceModuleIds -is [array])) {
                throw "INVALID_MUTATION_ACCEPTANCE_IDS: acceptanceModuleIds must be a string array in $FilePath"
            }
            foreach ($mid in $parsed.acceptanceModuleIds) {
                if (-not ($mid -is [string]) -or [string]::IsNullOrWhiteSpace($mid)) {
                    throw "INVALID_MUTATION_ACCEPTANCE_ID_ITEM: '$mid' in $FilePath"
                }
            }
        }
        if ($null -eq $parsed.PSObject.Properties['minMutationScore']) {
            throw "MISSING_MIN_MUTATION_SCORE: mutation-target.minMutationScore is required in $FilePath"
        }
        if (-not (Test-JsonNumber $parsed.minMutationScore)) {
            throw "INVALID_MIN_MUTATION_SCORE: minMutationScore must be a JSON number in $FilePath"
        }
        $score = [double]$parsed.minMutationScore
        if ([double]::IsNaN($score) -or [double]::IsInfinity($score) -or $score -le 0.0 -or $score -gt 1.0) {
            throw "INVALID_MIN_MUTATION_SCORE: minMutationScore ($score) must be within (0.0, 1.0] in $FilePath"
        }
        if ($null -eq $parsed.PSObject.Properties['enforceZeroCriticalSurvivors'] -or -not ($parsed.enforceZeroCriticalSurvivors -is [bool])) {
            throw "INVALID_CRITICAL_SURVIVORS_FLAG: enforceZeroCriticalSurvivors must be boolean in $FilePath"
        }
        if ($null -ne $parsed.PSObject.Properties['maxTimedOutRatio']) {
            if (-not (Test-JsonNumber $parsed.maxTimedOutRatio)) {
                throw "INVALID_MAX_TIMED_OUT_RATIO: maxTimedOutRatio must be a JSON number in $FilePath"
            }
            $maxTo = [double]$parsed.maxTimedOutRatio
            if ([double]::IsNaN($maxTo) -or [double]::IsInfinity($maxTo) -or $maxTo -le 0.0 -or $maxTo -gt 1.0) {
                throw "INVALID_MAX_TIMED_OUT_RATIO: maxTimedOutRatio ($maxTo) must be within (0.0, 1.0] in $FilePath"
            }
        }
    }

    # 2. 可选 dst-target 元数据校验
    $dstMatches = [regex]::Matches($stripped, '(?s)<!--\s*dst-target:(.*?)-->')
    if ($dstMatches.Count -gt 1) {
        throw "DUPLICATE_DST_TARGET: Found $($dstMatches.Count) dst-target blocks in $FilePath (at most 1 allowed)"
    }
    $hasDstTarget = ($dstMatches.Count -eq 1)
    if ($hasDstTarget) {
        $dstInner = $dstMatches[0].Groups[1].Value.Trim()
        if (($dstInner -match '[\r\n]') -or -not ($dstInner.StartsWith('{') -and $dstInner.EndsWith('}'))) {
            throw "INVALID_DST_TARGET_FORMAT: dst-target must be a single-line JSON object in $FilePath"
        }
        $dstParsed = $null
        try {
            $dstParsed = ConvertFrom-Json -InputObject $dstInner -ErrorAction Stop
        } catch {
            throw "INVALID_DST_TARGET_JSON: $FilePath -> $($_.Exception.Message)"
        }
        if ($null -eq $dstParsed.PSObject.Properties['suiteClass'] -or -not ($dstParsed.suiteClass -is [string]) -or -not (Test-JavaClassName $dstParsed.suiteClass) -or $dstParsed.suiteClass -match 'TODO_CONTRACT_') {
            throw "INVALID_DST_SUITE_CLASS: dst-target.suiteClass must be a concrete Java FQCN in $FilePath"
        }
        if (-not (Test-PositiveInt $dstParsed.defaultSeeds)) {
            throw "INVALID_DST_DEFAULT_SEEDS: dst-target.defaultSeeds must be a positive integer in $FilePath"
        }
        if (-not (Test-PositiveInt $dstParsed.crossRpcSeeds)) {
            throw "INVALID_DST_CROSS_RPC_SEEDS: dst-target.crossRpcSeeds must be a positive integer in $FilePath"
        }
        if ($null -eq $dstParsed.PSObject.Properties['lincheckTargetClasses'] -or -not ($dstParsed.lincheckTargetClasses -is [array]) -or $dstParsed.lincheckTargetClasses.Count -eq 0) {
            throw "INVALID_DST_LINCHECK_TARGETS: lincheckTargetClasses must be a non-empty string array of Java FQCNs in $FilePath"
        }
        foreach ($lc in $dstParsed.lincheckTargetClasses) {
            if (-not ($lc -is [string]) -or -not (Test-JavaClassName $lc) -or $lc -match 'TODO_CONTRACT_') {
                throw "INVALID_DST_LINCHECK_TARGET_ITEM: '$lc' is not a valid concrete Java FQCN in $FilePath"
            }
        }
        if ($null -eq $dstParsed.PSObject.Properties['replayProperty'] -or -not ($dstParsed.replayProperty -is [string]) -or ($dstParsed.replayProperty -notmatch '^[A-Za-z0-9._-]+$') -or $dstParsed.replayProperty -match 'TODO_CONTRACT_') {
            throw "INVALID_DST_REPLAY_PROPERTY: dst-target.replayProperty must match ^[A-Za-z0-9._-]+$ in $FilePath"
        }
    }

    # 3. 可选 quint-spec 元数据校验
    $quintMatches = [regex]::Matches($stripped, '(?s)<!--\s*quint-spec:(.*?)-->')
    if ($quintMatches.Count -gt 1) {
        throw "DUPLICATE_QUINT_SPEC: Found $($quintMatches.Count) quint-spec blocks in $FilePath (at most 1 allowed)"
    }
    $hasQuintSpec = ($quintMatches.Count -eq 1)
    if ($hasQuintSpec) {
        $qInner = $quintMatches[0].Groups[1].Value.Trim()
        if (($qInner -match '[\r\n]') -or -not ($qInner.StartsWith('{') -and $qInner.EndsWith('}'))) {
            throw "INVALID_QUINT_SPEC_FORMAT: quint-spec must be a single-line JSON object in $FilePath"
        }
        $qParsed = $null
        try {
            $qParsed = ConvertFrom-Json -InputObject $qInner -ErrorAction Stop
        } catch {
            throw "INVALID_QUINT_SPEC_JSON: $FilePath -> $($_.Exception.Message)"
        }
        if ($null -eq $qParsed.PSObject.Properties['specFiles'] -or -not ($qParsed.specFiles -is [array]) -or $qParsed.specFiles.Count -eq 0) {
            throw "INVALID_QUINT_SPEC_FILES: quint-spec.specFiles must be a non-empty relative .qnt path array in $FilePath"
        }
        $normalizedHostRoot = [IO.Path]::GetFullPath($hostRoot).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
        foreach ($sf in $qParsed.specFiles) {
            if (-not ($sf -is [string]) -or [string]::IsNullOrWhiteSpace($sf) -or $sf -match 'TODO_CONTRACT_') {
                throw "INVALID_QUINT_SPEC_FILE_ITEM: '$sf' in $FilePath"
            }
            if ([IO.Path]::IsPathRooted($sf) -or $sf -match '(^|[\\/])\.\.([\\/]|$)') {
                throw "INVALID_QUINT_SPEC_PATH_TRAVERSAL: quint-spec path '$sf' must be workspace-relative without '..' in $FilePath"
            }
            if (-not $sf.EndsWith('.qnt', [StringComparison]::OrdinalIgnoreCase)) {
                throw "INVALID_QUINT_SPEC_EXTENSION: quint-spec file '$sf' must end with .qnt in $FilePath"
            }
            $candidate = [IO.Path]::GetFullPath((Join-Path $hostRoot $sf))
            if (-not $candidate.StartsWith($normalizedHostRoot, [StringComparison]::OrdinalIgnoreCase)) {
                throw "INVALID_QUINT_SPEC_PATH_TRAVERSAL: resolved path '$candidate' escapes host root in $FilePath"
            }
            if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
                throw "QUINT_SPEC_FILE_NOT_FOUND: '$sf' does not exist under host root in $FilePath"
            }
        }
        if ($null -eq $qParsed.PSObject.Properties['invariants'] -or -not ($qParsed.invariants -is [array]) -or $qParsed.invariants.Count -eq 0) {
            throw "INVALID_QUINT_SPEC_INVARIANTS: quint-spec.invariants must be a non-empty identifier array in $FilePath"
        }
        foreach ($inv in $qParsed.invariants) {
            if (-not ($inv -is [string]) -or ($inv -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') -or $inv -match 'TODO_CONTRACT_') {
                throw "INVALID_QUINT_SPEC_INVARIANT_ITEM: '$inv' is not a valid Quint invariant identifier in $FilePath"
            }
        }
    }

    # 4. 可选 pbt-target 元数据校验（第七章 S1/S3 对接 Stateful PBT 与客户端三态预言机）
    $pbtMatches = [regex]::Matches($stripped, '(?s)<!--\s*pbt-target:(.*?)-->')
    if ($pbtMatches.Count -gt 1) {
        throw "DUPLICATE_PBT_TARGET: Found $($pbtMatches.Count) pbt-target blocks in $FilePath (at most 1 allowed)"
    }
    $hasPbtTarget = ($pbtMatches.Count -eq 1)
    $pbtRequireViewOracle = $false
    if ($hasPbtTarget) {
        $pbtInner = $pbtMatches[0].Groups[1].Value.Trim()
        if (($pbtInner -match '[\r\n]') -or -not ($pbtInner.StartsWith('{') -and $pbtInner.EndsWith('}'))) {
            throw "INVALID_PBT_TARGET_FORMAT: pbt-target must be a single-line JSON object in $FilePath"
        }
        $pbtParsed = $null
        try {
            $pbtParsed = ConvertFrom-Json -InputObject $pbtInner -ErrorAction Stop
        } catch {
            throw "INVALID_PBT_TARGET_JSON: $FilePath -> $($_.Exception.Message)"
        }
        if ($null -eq $pbtParsed.PSObject.Properties['testClasses'] -or -not ($pbtParsed.testClasses -is [array]) -or $pbtParsed.testClasses.Count -eq 0) {
            throw "INVALID_PBT_TEST_CLASSES: pbt-target.testClasses must be a non-empty string array of Java FQCNs in $FilePath"
        }
        foreach ($pcls in $pbtParsed.testClasses) {
            if (-not ($pcls -is [string]) -or -not (Test-JavaClassName $pcls) -or $pcls -match 'TODO_CONTRACT_') {
                throw "INVALID_PBT_TEST_CLASS_ITEM: '$pcls' is not a valid concrete Java FQCN in $FilePath"
            }
        }
        if (-not (Test-PositiveInt $pbtParsed.minTrials)) {
            throw "INVALID_PBT_MIN_TRIALS: pbt-target.minTrials must be a positive integer in $FilePath"
        }
        if (-not (Test-PositiveInt $pbtParsed.stepsPerTrial)) {
            throw "INVALID_PBT_STEPS_PER_TRIAL: pbt-target.stepsPerTrial must be a positive integer in $FilePath"
        }
        if ($null -ne $pbtParsed.PSObject.Properties['requireClientViewOracle']) {
            if (-not ($pbtParsed.requireClientViewOracle -is [bool])) {
                throw "INVALID_PBT_REQUIRE_VIEW_ORACLE: pbt-target.requireClientViewOracle must be boolean in $FilePath"
            }
            $pbtRequireViewOracle = [bool]$pbtParsed.requireClientViewOracle
        }
    }

    # 5. 可选 exploit-target 元数据校验（第七章 S1/S3/S5 对接八大攻击向量红队探针）
    $exploitMatches = [regex]::Matches($stripped, '(?s)<!--\s*exploit-target:(.*?)-->')
    if ($exploitMatches.Count -gt 1) {
        throw "DUPLICATE_EXPLOIT_TARGET: Found $($exploitMatches.Count) exploit-target blocks in $FilePath (at most 1 allowed)"
    }
    $hasExploitTarget = ($exploitMatches.Count -eq 1)
    if ($hasExploitTarget) {
        $expInner = $exploitMatches[0].Groups[1].Value.Trim()
        if (($expInner -match '[\r\n]') -or -not ($expInner.StartsWith('{') -and $expInner.EndsWith('}'))) {
            throw "INVALID_EXPLOIT_TARGET_FORMAT: exploit-target must be a single-line JSON object in $FilePath"
        }
        $expParsed = $null
        try {
            $expParsed = ConvertFrom-Json -InputObject $expInner -ErrorAction Stop
        } catch {
            throw "INVALID_EXPLOIT_TARGET_JSON: $FilePath -> $($_.Exception.Message)"
        }
        if ($null -eq $expParsed.PSObject.Properties['moduleIds'] -or -not ($expParsed.moduleIds -is [array]) -or $expParsed.moduleIds.Count -eq 0) {
            throw "INVALID_EXPLOIT_MODULE_IDS: exploit-target.moduleIds must be a non-empty hex module ID string array in $FilePath"
        }
        foreach ($emid in $expParsed.moduleIds) {
            if (-not ($emid -is [string]) -or -not (Test-HexModuleId $emid) -or $emid -match 'TODO_CONTRACT_') {
                throw "INVALID_EXPLOIT_MODULE_ID_ITEM: '$emid' must be a hex module ID like '0x15' in $FilePath"
            }
        }
        if ($null -eq $expParsed.PSObject.Properties['fuzzerTestClasses'] -or -not ($expParsed.fuzzerTestClasses -is [array]) -or $expParsed.fuzzerTestClasses.Count -eq 0) {
            throw "INVALID_EXPLOIT_FUZZER_CLASSES: exploit-target.fuzzerTestClasses must be a non-empty string array of Java FQCNs in $FilePath"
        }
        foreach ($fcls in $expParsed.fuzzerTestClasses) {
            if (-not ($fcls -is [string]) -or -not (Test-JavaClassName $fcls) -or $fcls -match 'TODO_CONTRACT_') {
                throw "INVALID_EXPLOIT_FUZZER_CLASS_ITEM: '$fcls' is not a valid concrete Java FQCN in $FilePath"
            }
        }
        if ($null -eq $expParsed.PSObject.Properties['vectors'] -or -not ($expParsed.vectors -is [array]) -or $expParsed.vectors.Count -eq 0) {
            throw "INVALID_EXPLOIT_VECTORS: exploit-target.vectors must be a non-empty array of EXP-01..EXP-08 in $FilePath"
        }
        $seenVecs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($v in $expParsed.vectors) {
            if (-not ($v -is [string]) -or -not $allowedExploitVectors.Contains($v)) {
                throw "INVALID_EXPLOIT_VECTOR_ITEM: '$v' is not in allowed EXP-01..EXP-08 list in $FilePath"
            }
            if (-not $seenVecs.Add($v)) {
                throw "DUPLICATE_EXPLOIT_VECTOR_ITEM: Duplicate exploit vector '$v' in $FilePath"
            }
        }
    }

    # 6. 可选 spec-grill 审批前反诘留痕元数据校验
    $grillMatches = [regex]::Matches($stripped, '(?s)<!--\s*spec-grill:(.*?)-->')
    if ($grillMatches.Count -gt 1) {
        throw "DUPLICATE_SPEC_GRILL: Found $($grillMatches.Count) spec-grill blocks in $FilePath (at most 1 allowed)"
    }
    $hasSpecGrill = ($grillMatches.Count -eq 1)
    if ($hasSpecGrill) {
        $gInner = $grillMatches[0].Groups[1].Value.Trim()
        if (($gInner -match '[\r\n]') -or -not ($gInner.StartsWith('{') -and $gInner.EndsWith('}'))) {
            throw "INVALID_SPEC_GRILL_FORMAT: spec-grill must be a single-line JSON object in $FilePath"
        }
        $gParsed = $null
        try {
            $gParsed = ConvertFrom-Json -InputObject $gInner -ErrorAction Stop
        } catch {
            throw "INVALID_SPEC_GRILL_JSON: $FilePath -> $($_.Exception.Message)"
        }
        if (-not (Test-PositiveInt $gParsed.checkedItems) -or [long]$gParsed.checkedItems -ne 10) {
            throw "INVALID_SPEC_GRILL_CHECKED_ITEMS: spec-grill.checkedItems must equal 10 (all 10 checklist dimensions screened) in $FilePath"
        }
        if (-not (Test-NonNegativeInt $gParsed.resolvedQuestions)) {
            throw "INVALID_SPEC_GRILL_RESOLVED_QUESTIONS: spec-grill.resolvedQuestions must be a non-negative integer in $FilePath"
        }
        if ($null -eq $gParsed.PSObject.Properties['status'] -or -not ($gParsed.status -is [string]) -or ($gParsed.status -ne 'PASSED')) {
            throw "INVALID_SPEC_GRILL_STATUS: spec-grill.status must be 'PASSED' in $FilePath"
        }
    } elseif ($ForceSpecGrill) {
        throw "MISSING_SPEC_GRILL_METADATA: Required <!-- spec-grill: {...} --> block not found in $FilePath"
    }

    $mustRequireClientSync = $ForceClientSync -or $pbtRequireViewOracle -or $hasExploitTarget
    $effectiveStrict = $RequireTables -or $hasMutationTarget -or $hasDstTarget -or $hasQuintSpec -or $hasPbtTarget -or $hasExploitTarget -or $ForceClientSync
    $clientSyncVerified = $false

    if ($effectiveStrict) {
        $unFencedNoHtmlText = Strip-HtmlComments -Text $unFencedText
        $unFencedNoHtmlLines = [System.Collections.Generic.List[string]]::new()
        foreach ($nhLine in ($unFencedNoHtmlText -split "`r?`n")) {
            $unFencedNoHtmlLines.Add($nhLine)
        }
        if ($unFencedText -match 'TODO_CONTRACT_[A-Za-z0-9_\p{L}]+') {
            throw "UNRESOLVED_CONTRACT_PLACEHOLDER: Found unresolved TODO_CONTRACT_* placeholder in $FilePath"
        }
        # 校验三张核心结构化契约表格均至少拥有一行非代码块围栏且非 HTML 注释内的正式编号记录（STM-xx / INV-xx / PFS-xx，支持粗体/反引号）
        if ($unFencedNoHtmlText -notmatch '(?m)^\s*\|\s*(?:[*_~`]+\s*)?STM-\d+(?:\s*[*_~`]+)?(?:\s+[^|\r\n]+)?\s*\|') {
            throw "MISSING_STATE_TRANSITION_MATRIX_ROW: Structured contract must contain at least one '| STM-01 | ... |' table row outside fenced code blocks in $FilePath"
        }
        if ($unFencedNoHtmlText -notmatch '(?m)^\s*\|\s*(?:[*_~`]+\s*)?INV-\d+(?:\s*[*_~`]+)?(?:\s+[^|\r\n]+)?\s*\|') {
            throw "MISSING_CONSERVATION_INVARIANT_ROW: Structured contract must contain at least one '| INV-01 | ... |' table row outside fenced code blocks in $FilePath"
        }
        if ($unFencedNoHtmlText -notmatch '(?m)^\s*\|\s*(?:[*_~`]+\s*)?PFS-\d+(?:\s*[*_~`]+)?(?:\s+[^|\r\n]+)?\s*\|') {
            throw "MISSING_PERSISTENCE_SEMANTICS_ROW: Structured contract must contain at least one '| PFS-01 | ... |' table row outside fenced code blocks in $FilePath"
        }
        $clientSyncVerified = Assert-ValidPfsClientSyncContract -UnfencedLines $unFencedNoHtmlLines -FilePath $FilePath -MustRequireSyncColumn $mustRequireClientSync
    }

    return [pscustomobject]@{
        Path               = $FilePath
        HasMutationTarget  = $hasMutationTarget
        HasDstTarget       = $hasDstTarget
        HasQuintSpec       = $hasQuintSpec
        HasPbtTarget       = $hasPbtTarget
        HasExploitTarget   = $hasExploitTarget
        HasSpecGrill       = $hasSpecGrill
        ClientSyncVerified = $clientSyncVerified
        TablesVerified     = $effectiveStrict
    }
}

$targets = [System.Collections.Generic.List[string]]::new()
if (-not [string]::IsNullOrWhiteSpace($ContractPath)) {
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ContractPath)
    $targets.Add($resolved)
} else {
    $featuresRoot = Join-Path $hostRoot '.ai-specs/features'
    if (Test-Path -LiteralPath $featuresRoot -PathType Container) {
        foreach ($f in (Get-ChildItem -LiteralPath $featuresRoot -Recurse -File -Filter '06_design_contract.md' -ErrorAction SilentlyContinue)) {
            $targets.Add($f.FullName)
        }
    }
    if ($RequireAtLeastOne.IsPresent -and $targets.Count -eq 0) {
        throw "DESIGN_CONTRACT_NONE_FOUND: No 06_design_contract.md found under '$featuresRoot'"
    }
}

$verifiedCount = 0
$strictCount = 0
$clientSyncCount = 0
foreach ($target in $targets) {
    $res = Assert-ValidDesignContract -FilePath $target -RequireTables $StrictStructuredTables.IsPresent -ForceClientSync $RequireClientSyncContract.IsPresent -ForceSpecGrill $RequireSpecGrill.IsPresent
    $verifiedCount++
    if ($res.TablesVerified) { $strictCount++ }
    if ($res.ClientSyncVerified) { $clientSyncCount++ }
}

Write-Output "DESIGN_CONTRACT_CHECK_PASS: scanned=$verifiedCount strictVerified=$strictCount clientSyncVerified=$clientSyncCount"
