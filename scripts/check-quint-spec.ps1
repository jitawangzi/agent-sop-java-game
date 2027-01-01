#requires -Version 7.0
<#
.SYNOPSIS
    Quint 跨服形式化协议规约双模式校验门禁脚本（自动探测 PATH 中真实 Quint CLI；缺失时执行词法/括号/顶层不变量非空壳静态校验并显式披露 CLI_NOT_INSTALLED，传 -RequireCli 时严格 Fail-Closed）。
.PARAMETER SpecPath
    待校验的一个或多个 .qnt 规约文件路径（支持数组或逗号分隔）。
.PARAMETER Invariants
    要求规约文件必须声明且非空壳的顶层不变量名称列表（支持数组或逗号分隔）；留空时自动校验全部顶层 val Inv* 不变量。
.PARAMETER ContractPath
    可选的 06_design_contract.md 路径；当未显式传 -SpecPath 时自动解析并严格校验其中唯一单行 <!-- quint-spec: {...} --> 声明的文件与不变量。
.PARAMETER RequireCli
    强制要求本机已安装可执行 quint CLI；未安装时非零失败退出（Fail-Closed）。
.PARAMETER MaxSteps
    调用真实 quint run 时的最大状态转移步数。
.PARAMETER MaxSamples
    调用真实 quint run 时的最大随机轨迹采样数。
#>
[CmdletBinding()]
param(
    [string[]]$SpecPath = @(),
    [string[]]$Invariants = @(),
    [string]$ContractPath = '',
    [string]$HostRoot = '',
    [switch]$RequireCli,
    [int]$MaxSteps = 20,
    [int]$MaxSamples = 1000
)

$ErrorActionPreference = 'Stop'
if ($MaxSteps -le 0) {
    throw "QUINT_INVALID_MAX_STEPS: -MaxSteps ($MaxSteps) must be > 0"
}
if ($MaxSamples -le 0) {
    throw "QUINT_INVALID_MAX_SAMPLES: -MaxSamples ($MaxSamples) must be > 0"
}
$stackRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = if (-not [string]::IsNullOrWhiteSpace($HostRoot)) { [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($HostRoot)) } else { Split-Path -Parent $stackRoot }

function Strip-MarkdownCodeBlocks([string]$Text) {
    $lines = $Text -split "`r?`n"
    $clean = [System.Collections.Generic.List[string]]::new()
    $inFence = $false
    $fenceChar = ''
    $fenceLen = 0
    foreach ($line in $lines) {
        if (-not $inFence) {
            if ($line -match '^\s{0,3}(`{3,}|~{3,})') {
                $marker = $Matches[1]
                $fc = $marker.Substring(0, 1)
                $rest = $line.Substring($line.IndexOf($marker) + $marker.Length)
                if ($fc -eq '`' -and $rest -match '`') {
                    $clean.Add($line)
                    continue
                }
                $inFence = $true
                $fenceChar = $fc
                $fenceLen = $marker.Length
                continue
            }
            $clean.Add($line)
        } else {
            if ($line -match ('^\s{0,3}(' + [regex]::Escape($fenceChar) + '{' + $fenceLen + ',})\s*$')) {
                $inFence = $false
                $fenceChar = ''
                $fenceLen = 0
            }
        }
    }
    if ($inFence) {
        throw "QUINT_UNCLOSED_MARKDOWN_FENCE: Unclosed Markdown code fence detected in design contract"
    }
    $joined = $clean -join "`n"
    return [regex]::Replace($joined, '(?<!`)(`+)(?!`)(?:[^`\r\n]+|(?!\1(?!`))(?>`+))*?(?<!`)\1(?!`)', '')
}

function Strip-QuintCommentsAndStrings([string]$Text, [string]$FilePath) {
    # 手工词法扫描剥离字符串字面量、行注释与块注释，同时显式拦截未闭合块注释 /*
    $sb = [System.Text.StringBuilder]::new($Text.Length)
    $len = $Text.Length
    $i = 0
    while ($i -lt $len) {
        $c = $Text[$i]
        if ($c -eq [char]'"') {
            [void]$sb.Append('""')
            $i++
            $closed = $false
            while ($i -lt $len) {
                $sc = $Text[$i]
                if ($sc -eq [char]'\' -and ($i + 1) -lt $len) {
                    $i += 2
                    continue
                }
                if ($sc -eq [char]'"') {
                    $i++
                    $closed = $true
                    break
                }
                $i++
            }
            if (-not $closed) {
                throw "QUINT_UNCLOSED_STRING: Unterminated string literal in $FilePath"
            }
            continue
        }
        if ($c -eq [char]'/' -and ($i + 1) -lt $len -and $Text[$i + 1] -eq [char]'/') {
            $i += 2
            while ($i -lt $len -and $Text[$i] -ne [char]"`n") {
                $i++
            }
            continue
        }
        if ($c -eq [char]'/' -and ($i + 1) -lt $len -and $Text[$i + 1] -eq [char]'*') {
            $i += 2
            $closed = $false
            while (($i + 1) -lt $len) {
                if ($Text[$i] -eq [char]'*' -and $Text[$i + 1] -eq [char]'/') {
                    $i += 2
                    $closed = $true
                    break
                }
                if ($Text[$i] -eq [char]"`n") {
                    [void]$sb.Append("`n")
                }
                $i++
            }
            if (-not $closed) {
                throw "QUINT_UNCLOSED_BLOCK_COMMENT: Unterminated '/*' block comment in $FilePath"
            }
            [void]$sb.Append(' ')
            continue
        }
        [void]$sb.Append($c)
        $i++
    }
    return $sb.ToString()
}

function Test-BalancedDelimiters([string]$Code, [string]$FilePath) {
    $stack = [System.Collections.Generic.Stack[char]]::new()
    $pairs = @{
        [char]')' = [char]'('
        [char]']' = [char]'['
        [char]'}' = [char]'{'
    }
    foreach ($ch in $Code.ToCharArray()) {
        if ($ch -eq [char]'(' -or $ch -eq [char]'[' -or $ch -eq [char]'{') {
            $stack.Push($ch)
        } elseif ($pairs.ContainsKey($ch)) {
            if ($stack.Count -eq 0 -or $stack.Pop() -ne $pairs[$ch]) {
                throw "QUINT_UNBALANCED_DELIMITERS: Unmatched closing '$ch' in $FilePath"
            }
        }
    }
    if ($stack.Count -gt 0) {
        throw "QUINT_UNBALANCED_DELIMITERS: Unclosed delimiter '$($stack.Peek())' in $FilePath"
    }
}

function Extract-TopLevelQuintVals([string]$Code) {
    # 仅提取位于 module 顶层（大括号嵌套深度 == 1 且圆/方括号深度 == 0）的 val/pure val 声明，防止 action/def 内部局部 val 冒充不变量
    $topDecls = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($kw in @('val', 'pure', 'action', 'def', 'var', 'const', 'type', 'import', 'export', 'temporal', 'assume', 'run', 'module')) {
        [void]$topDecls.Add($kw)
    }

    $tokens = [System.Collections.Generic.List[object]]::new()
    $len = $Code.Length
    $i = 0
    $braceDepth = 0
    $parenDepth = 0
    $bracketDepth = 0

    while ($i -lt $len) {
        $ch = $Code[$i]
        if ([char]::IsWhiteSpace($ch)) {
            $i++
            continue
        }
        if ($ch -eq [char]'{') {
            $tokens.Add([pscustomobject]@{ Kind = 'LBRACE'; Text = '{'; Start = $i; End = $i + 1; Brace = $braceDepth; Paren = $parenDepth; Bracket = $bracketDepth })
            $braceDepth++
            $i++
            continue
        }
        if ($ch -eq [char]'}') {
            $braceDepth--
            $tokens.Add([pscustomobject]@{ Kind = 'RBRACE'; Text = '}'; Start = $i; End = $i + 1; Brace = $braceDepth; Paren = $parenDepth; Bracket = $bracketDepth })
            $i++
            continue
        }
        if ($ch -eq [char]'(') {
            $tokens.Add([pscustomobject]@{ Kind = 'LPAREN'; Text = '('; Start = $i; End = $i + 1; Brace = $braceDepth; Paren = $parenDepth; Bracket = $bracketDepth })
            $parenDepth++
            $i++
            continue
        }
        if ($ch -eq [char]')') {
            $parenDepth--
            $tokens.Add([pscustomobject]@{ Kind = 'RPAREN'; Text = ')'; Start = $i; End = $i + 1; Brace = $braceDepth; Paren = $parenDepth; Bracket = $bracketDepth })
            $i++
            continue
        }
        if ($ch -eq [char]'[') {
            $tokens.Add([pscustomobject]@{ Kind = 'LBRACKET'; Text = '['; Start = $i; End = $i + 1; Brace = $braceDepth; Paren = $parenDepth; Bracket = $bracketDepth })
            $bracketDepth++
            $i++
            continue
        }
        if ($ch -eq [char]']') {
            $bracketDepth--
            $tokens.Add([pscustomobject]@{ Kind = 'RBRACKET'; Text = ']'; Start = $i; End = $i + 1; Brace = $braceDepth; Paren = $parenDepth; Bracket = $bracketDepth })
            $i++
            continue
        }
        if ([char]::IsLetter($ch) -or $ch -eq [char]'_') {
            $start = $i
            $i++
            while ($i -lt $len -and ([char]::IsLetterOrDigit($Code[$i]) -or $Code[$i] -eq [char]'_')) {
                $i++
            }
            $word = $Code.Substring($start, $i - $start)
            $tokens.Add([pscustomobject]@{ Kind = 'IDENT'; Text = $word; Start = $start; End = $i; Brace = $braceDepth; Paren = $parenDepth; Bracket = $bracketDepth })
            continue
        }
        $prevCh = if ($i -gt 0) { $Code[$i - 1] } else { [char]0 }
        $isCompoundEq = ($prevCh -eq [char]'=' -or $prevCh -eq [char]'!' -or $prevCh -eq [char]'<' -or $prevCh -eq [char]'>')
        if ($ch -eq [char]'=' -and (-not $isCompoundEq) -and (($i + 1) -ge $len -or ($Code[$i + 1] -ne [char]'=' -and $Code[$i + 1] -ne [char]'>'))) {
            $tokens.Add([pscustomobject]@{ Kind = 'ASSIGN'; Text = '='; Start = $i; End = $i + 1; Brace = $braceDepth; Paren = $parenDepth; Bracket = $bracketDepth })
            $i++
            continue
        }
        $tokens.Add([pscustomobject]@{ Kind = 'SYM'; Text = [string]$ch; Start = $i; End = $i + 1; Brace = $braceDepth; Paren = $parenDepth; Bracket = $bracketDepth })
        $i++
    }

    $result = [System.Collections.Hashtable]::new([System.StringComparer]::Ordinal)
    $tCount = $tokens.Count
    for ($idx = 0; $idx -lt $tCount; $idx++) {
        $tok = $tokens[$idx]
        if ($tok.Kind -ne 'IDENT' -or $tok.Text -cne 'val' -or $tok.Brace -ne 1 -or $tok.Paren -ne 0 -or $tok.Bracket -ne 0) {
            continue
        }
        if (($idx + 1) -ge $tCount -or $tokens[$idx + 1].Kind -ne 'IDENT') {
            continue
        }
        $valName = $tokens[$idx + 1].Text
        # 跳过可选类型标注（如 val InvX: bool = ...）定位顶层 '='
        $eqIdx = -1
        for ($scan = $idx + 2; $scan -lt $tCount; $scan++) {
            $st = $tokens[$scan]
            if ($st.Brace -eq 1 -and $st.Paren -eq 0 -and $st.Bracket -eq 0 -and $st.Kind -eq 'ASSIGN') {
                $eqIdx = $scan
                break
            }
            if ($st.Brace -eq 0 -and $st.Kind -eq 'RBRACE') { break }
            $prevTok = if ($scan -gt 0) { $tokens[$scan - 1] } else { $null }
            $isMemberAccess = ($null -ne $prevTok -and $prevTok.Kind -eq 'SYM' -and $prevTok.Text -eq '.')
            if (-not $isMemberAccess -and $st.Brace -eq 1 -and $st.Paren -eq 0 -and $st.Bracket -eq 0 -and $st.Kind -eq 'IDENT' -and $topDecls.Contains($st.Text)) {
                break
            }
        }
        if ($eqIdx -lt 0 -or ($eqIdx + 1) -ge $tCount) { continue }

        $exprStart = $tokens[$eqIdx].End
        $exprEnd = $Code.Length
        for ($endScan = $eqIdx + 1; $endScan -lt $tCount; $endScan++) {
            $et = $tokens[$endScan]
            if ($et.Kind -eq 'RBRACE' -and $et.Brace -eq 0) {
                $exprEnd = $et.Start
                break
            }
            $prevEndTok = if ($endScan -gt 0) { $tokens[$endScan - 1] } else { $null }
            $isEndMemberAccess = ($null -ne $prevEndTok -and $prevEndTok.Kind -eq 'SYM' -and $prevEndTok.Text -eq '.')
            if (-not $isEndMemberAccess -and $et.Brace -eq 1 -and $et.Paren -eq 0 -and $et.Bracket -eq 0 -and $et.Kind -eq 'IDENT' -and $topDecls.Contains($et.Text)) {
                $exprEnd = $et.Start
                break
            }
        }
        $expr = ($Code.Substring($exprStart, $exprEnd - $exprStart) -replace '\s+', ' ').Trim()
        $result[$valName] = $expr
    }
    return $result
}

function Strip-OuterParentheses([string]$Expr) {
    $cur = $Expr.Trim()
    while ($cur.StartsWith('(') -and $cur.EndsWith(')')) {
        $depth = 0
        $wrapsWhole = $true
        for ($i = 0; $i -lt $cur.Length; $i++) {
            if ($cur[$i] -eq [char]'(') {
                $depth++
            } elseif ($cur[$i] -eq [char]')') {
                $depth--
                if ($depth -eq 0 -and $i -lt ($cur.Length - 1)) {
                    $wrapsWhole = $false
                    break
                }
            }
        }
        if ($wrapsWhole) {
            $cur = $cur.Substring(1, $cur.Length - 2).Trim()
        } else {
            break
        }
    }
    return $cur
}

function Test-TrivialQuintInvariantExpr([string]$Expr) {
    $cur = Strip-OuterParentheses -Expr $Expr
    if ([string]::IsNullOrWhiteSpace($cur)) {
        return $true
    }
    # 1. 恒真/恒假或反射等式（如 true / false / x == x / x <= x / x >= x）
    if ($cur -match '^(?:true|false)$') { return $true }
    if ($cur -match '^([A-Za-z_][A-Za-z0-9_]*)\s*(?:==|<=|>=)\s*\1$') { return $true }
    if ($cur -match '^not\s*\(\s*(?:true|false)\s*\)$') { return $true }

    # 2. 纯字面量与布尔/比较运算符构成的常量表达式（不引用任何状态变量）
    # 剥离所有合法布尔关键字与数字/比较符号后若不含任何状态变量标识符，则必为无状态依赖空壳恒真/恒假
    $withoutKeywords = [regex]::Replace($cur, '\b(?:true|false|not|and|or|implies|iff|all|any|Set|List|Map|Tup|Rec)\b', ' ')
    $withoutNumbers = [regex]::Replace($withoutKeywords, '\b\d+\b', ' ')
    $remainingIdents = [regex]::Matches($withoutNumbers, '[A-Za-z_][A-Za-z0-9_]*')
    if ($remainingIdents.Count -eq 0) {
        return $true
    }
    return $false
}

function Assert-StaticQuintSpecStructure([string]$FilePath) {
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        throw "QUINT_SPEC_NOT_FOUND: $FilePath"
    }
    $raw = [IO.File]::ReadAllText($FilePath, [Text.Encoding]::UTF8)
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "QUINT_SPEC_EMPTY: $FilePath"
    }
    if ($raw -match 'TODO_CONTRACT_[A-Za-z0-9_\p{L}]+') {
        throw "QUINT_UNRESOLVED_PLACEHOLDER: Found TODO_CONTRACT_* placeholder in $FilePath"
    }

    $sanitized = Strip-QuintCommentsAndStrings -Text $raw -FilePath $FilePath
    Test-BalancedDelimiters -Code $sanitized -FilePath $FilePath

    # 拦截 Quint 非法内联赋值 const 语法（标准 Quint 中 const 仅声明未绑定模块参数，常量须使用 pure val）
    if ($sanitized -match '(?m)^\s*const\s+[A-Za-z_][A-Za-z0-9_]*(?:\s*:[^=\r\n]+)?\s*=') {
        throw "QUINT_INVALID_CONST_ASSIGNMENT: Quint 'const' cannot have '= <expr>' initializer; use 'pure val' instead in $FilePath"
    }

    if ($sanitized -notmatch '(?m)\bmodule\s+[A-Za-z_][A-Za-z0-9_]*\s*\{') {
        throw "QUINT_MISSING_MODULE_DECLARATION: Missing 'module <Name> { ... }' in $FilePath"
    }
    if ($sanitized -notmatch '\baction\s+init\b') {
        throw "QUINT_MISSING_INIT_ACTION: Missing 'action init' in $FilePath"
    }
    if ($sanitized -notmatch '\baction\s+step\b') {
        throw "QUINT_MISSING_STEP_ACTION: Missing 'action step' in $FilePath"
    }

    return Extract-TopLevelQuintVals -Code $sanitized
}

function Assert-StaticQuintSpec([string]$FilePath, [string[]]$RequiredInvariants) {
    $declaredVals = Assert-StaticQuintSpecStructure -FilePath $FilePath

    $invsToVerify = [System.Collections.Generic.List[string]]::new()
    if ($null -ne $RequiredInvariants -and $RequiredInvariants.Count -gt 0) {
        foreach ($inv in $RequiredInvariants) {
            if (-not [string]::IsNullOrWhiteSpace($inv)) {
                $invsToVerify.Add($inv.Trim())
            }
        }
    } else {
        foreach ($k in ($declaredVals.Keys | Sort-Object)) {
            if ($k -clike 'Inv*') {
                $invsToVerify.Add($k)
            }
        }
        if ($invsToVerify.Count -eq 0) {
            throw "QUINT_MISSING_INVARIANT: No top-level 'val Inv* = ...' invariant declared in $FilePath"
        }
    }

    foreach ($invName in $invsToVerify) {
        if (-not $declaredVals.ContainsKey($invName)) {
            throw "QUINT_MISSING_INVARIANT: Required top-level invariant '$invName' not found in $FilePath"
        }
        $expr = $declaredVals[$invName]
        if (Test-TrivialQuintInvariantExpr -Expr $expr) {
            throw "QUINT_TRIVIAL_INVARIANT: Invariant '$invName' has trivial/stateless tautology expression '$expr' in $FilePath"
        }
    }
    return $invsToVerify.ToArray()
}

$resolvedSpecs = [System.Collections.Generic.List[string]]::new()
$effectiveInvariants = [System.Collections.Generic.List[string]]::new()
foreach ($invRaw in $Invariants) {
    if ([string]::IsNullOrWhiteSpace($invRaw)) { continue }
    foreach ($inv in ($invRaw -split ',')) {
        if (-not [string]::IsNullOrWhiteSpace($inv)) {
            $effectiveInvariants.Add($inv.Trim())
        }
    }
}

if ($SpecPath.Count -gt 0) {
    foreach ($spRaw in $SpecPath) {
        if ([string]::IsNullOrWhiteSpace($spRaw)) { continue }
        foreach ($sp in ($spRaw -split ',')) {
            if (-not [string]::IsNullOrWhiteSpace($sp)) {
                $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($sp.Trim())
                $resolvedSpecs.Add($resolved)
            }
        }
    }
} elseif (-not [string]::IsNullOrWhiteSpace($ContractPath)) {
    $resolvedContract = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ContractPath)
    if (-not (Test-Path -LiteralPath $resolvedContract -PathType Leaf)) {
        throw "QUINT_CONTRACT_NOT_FOUND: $resolvedContract"
    }
    $stripped = Strip-MarkdownCodeBlocks -Text ([IO.File]::ReadAllText($resolvedContract, [Text.Encoding]::UTF8))
    $qMatches = [regex]::Matches($stripped, '(?s)<!--\s*quint-spec:(.*?)-->')
    if ($qMatches.Count -eq 0) {
        throw "QUINT_SPEC_BLOCK_MISSING: No <!-- quint-spec: {...} --> found in $resolvedContract"
    }
    if ($qMatches.Count -gt 1) {
        throw "DUPLICATE_QUINT_SPEC: Found $($qMatches.Count) quint-spec blocks in $resolvedContract (at most 1 allowed)"
    }
    $qInner = $qMatches[0].Groups[1].Value.Trim()
    if (($qInner -match '[\r\n]') -or -not ($qInner.StartsWith('{') -and $qInner.EndsWith('}'))) {
        throw "INVALID_QUINT_SPEC_FORMAT: quint-spec must be a single-line JSON object in $resolvedContract"
    }
    $parsed = $null
    try {
        $parsed = ConvertFrom-Json -InputObject $qInner -ErrorAction Stop
    } catch {
        throw "INVALID_QUINT_SPEC_JSON: $resolvedContract -> $($_.Exception.Message)"
    }
    if ($null -eq $parsed.PSObject.Properties['specFiles'] -or -not ($parsed.specFiles -is [array]) -or $parsed.specFiles.Count -eq 0) {
        throw "INVALID_QUINT_SPEC_FILES: quint-spec.specFiles must be a non-empty relative .qnt path array in $resolvedContract"
    }
    $normalizedHostRoot = [IO.Path]::GetFullPath($hostRoot).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    foreach ($sf in $parsed.specFiles) {
        if (-not ($sf -is [string]) -or [string]::IsNullOrWhiteSpace($sf) -or $sf -match 'TODO_CONTRACT_') {
            throw "INVALID_QUINT_SPEC_FILE_ITEM: '$sf' in $resolvedContract"
        }
        if ([IO.Path]::IsPathRooted($sf) -or $sf -match '(^|[\\/])\.\.([\\/]|$)') {
            throw "INVALID_QUINT_SPEC_PATH_TRAVERSAL: quint-spec path '$sf' must be workspace-relative without '..' in $resolvedContract"
        }
        if (-not $sf.EndsWith('.qnt', [StringComparison]::OrdinalIgnoreCase)) {
            throw "INVALID_QUINT_SPEC_EXTENSION: quint-spec file '$sf' must end with .qnt in $resolvedContract"
        }
        $fullPath = [IO.Path]::GetFullPath((Join-Path $hostRoot $sf))
        if (-not $fullPath.StartsWith($normalizedHostRoot, [StringComparison]::OrdinalIgnoreCase)) {
            throw "INVALID_QUINT_SPEC_PATH_TRAVERSAL: resolved path '$fullPath' escapes host root in $resolvedContract"
        }
        $resolvedSpecs.Add($fullPath)
    }
    if ($null -eq $parsed.PSObject.Properties['invariants'] -or -not ($parsed.invariants -is [array]) -or $parsed.invariants.Count -eq 0) {
        throw "INVALID_QUINT_SPEC_INVARIANTS: quint-spec.invariants must be a non-empty identifier array in $resolvedContract"
    }
    foreach ($inv in $parsed.invariants) {
        if (-not ($inv -is [string]) -or ($inv -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') -or $inv -match 'TODO_CONTRACT_') {
            throw "INVALID_QUINT_SPEC_INVARIANT_ITEM: '$inv' is not a valid Quint invariant identifier in $resolvedContract"
        }
    }
    if ($effectiveInvariants.Count -eq 0) {
        foreach ($inv in $parsed.invariants) {
            $effectiveInvariants.Add([string]$inv)
        }
    }
} else {
    throw "QUINT_SPEC_ARGS_MISSING: Specify -SpecPath or -ContractPath"
}

if ($resolvedSpecs.Count -eq 0) {
    throw "QUINT_SPEC_EMPTY_LIST: No .qnt spec files resolved"
}

# 探测真实 Quint CLI 可用性（仅探测 PATH 中已安装的 quint，不调用 npx 暗中联网下载）
$quintCmd = Get-Command 'quint' -ErrorAction SilentlyContinue
$cliAvailable = $false
if ($null -ne $quintCmd) {
    try {
        & $quintCmd.Source '--version' 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $cliAvailable = $true
        }
    } catch {
        $cliAvailable = $false
    }
}

if (-not $cliAvailable -and $RequireCli.IsPresent) {
    throw "QUINT_CLI_REQUIRED_BUT_MISSING: quint CLI is not installed on PATH (cliStatus=CLI_NOT_INSTALLED); install '@informalsystems/quint' or omit -RequireCli for static structural check"
}

$totalInvariantsChecked = 0
$perFileDeclared = [ordered]@{}
foreach ($file in $resolvedSpecs) {
    $perFileDeclared[$file] = Assert-StaticQuintSpecStructure -FilePath $file
}

$perFileInvariants = [ordered]@{}
if ($effectiveInvariants.Count -gt 0) {
    foreach ($file in $resolvedSpecs) {
        $perFileInvariants[$file] = [System.Collections.Generic.List[string]]::new()
    }
    foreach ($invName in $effectiveInvariants) {
        $matchedFiles = [System.Collections.Generic.List[string]]::new()
        foreach ($file in $resolvedSpecs) {
            $vals = $perFileDeclared[$file]
            if ($vals.ContainsKey($invName)) {
                $expr = $vals[$invName]
                if (Test-TrivialQuintInvariantExpr -Expr $expr) {
                    throw "QUINT_TRIVIAL_INVARIANT: Invariant '$invName' has trivial/stateless tautology expression '$expr' in $file"
                }
                if (-not $perFileInvariants[$file].Contains($invName)) {
                    $perFileInvariants[$file].Add($invName)
                }
                $matchedFiles.Add($file)
            }
        }
        if ($matchedFiles.Count -eq 0) {
            throw "QUINT_MISSING_INVARIANT: Required top-level invariant '$invName' not found in any resolved spec file ($($resolvedSpecs -join ', '))"
        }
    }
} else {
    foreach ($file in $resolvedSpecs) {
        $vals = $perFileDeclared[$file]
        $list = [System.Collections.Generic.List[string]]::new()
        foreach ($k in ($vals.Keys | Sort-Object)) {
            if ($k -clike 'Inv*') {
                $expr = $vals[$k]
                if (Test-TrivialQuintInvariantExpr -Expr $expr) {
                    throw "QUINT_TRIVIAL_INVARIANT: Invariant '$k' has trivial/stateless tautology expression '$expr' in $file"
                }
                $list.Add($k)
            }
        }
        if ($list.Count -eq 0) {
            throw "QUINT_MISSING_INVARIANT: No top-level 'val Inv* = ...' invariant declared in $file"
        }
        $perFileInvariants[$file] = $list
    }
}

foreach ($file in $resolvedSpecs) {
    $verifiedInvariants = @($perFileInvariants[$file])
    $totalInvariantsChecked += $verifiedInvariants.Count

    if ($cliAvailable) {
        & $quintCmd.Source 'typecheck' $file
        if ($LASTEXITCODE -ne 0) {
            throw "QUINT_CLI_TYPECHECK_FAILED: $file (exit=$LASTEXITCODE)"
        }
        foreach ($inv in $verifiedInvariants) {
            & $quintCmd.Source 'run' "--invariant=$inv" "--max-steps=$MaxSteps" "--max-samples=$MaxSamples" $file
            if ($LASTEXITCODE -ne 0) {
                throw "QUINT_CLI_RUN_FAILED: invariant=$inv file=$file (exit=$LASTEXITCODE)"
            }
        }
    }
}

if ($cliAvailable) {
    Write-Output "QUINT_CHECK_PASS mode=QUINT_CLI cliStatus=CLI_AVAILABLE files=$($resolvedSpecs.Count) invariants=$totalInvariantsChecked"
} else {
    Write-Output "QUINT_CHECK_PASS mode=STATIC_OFFLINE cliStatus=CLI_NOT_INSTALLED files=$($resolvedSpecs.Count) invariants=$totalInvariantsChecked"
}
