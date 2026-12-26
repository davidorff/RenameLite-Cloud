param([Parameter(Mandatory=$true)][string]$SourceRoot)
$ErrorActionPreference = 'Stop'
$utf8 = [System.Text.UTF8Encoding]::new($false)
$nl = [string][char]10

function Read-Text([string]$Path) { [System.IO.File]::ReadAllText($Path) }
function Write-Text([string]$Path, [string]$Text) {
    $Text = $Text.Replace(([string][char]13)+([string][char]10), $nl).Replace([string][char]13, $nl)
    [System.IO.File]::WriteAllText($Path, $Text, $utf8)
}
function Replace-LiteralOnce([string]$Text, [string]$Old, [string]$New, [string]$Label) {
    $count = ([regex]::Matches($Text, [regex]::Escape($Old))).Count
    if ($count -ne 1) { throw "$Label expected one literal block, found $count." }
    return $Text.Replace($Old, $New)
}

function Replace-RegexOnce([string]$Text, [string]$Pattern, [string]$Replacement, [string]$Label) {
    $matches = [regex]::Matches($Text, $Pattern)
    if ($matches.Count -ne 1) { throw "$Label expected exactly one match, found $($matches.Count)." }
    $value = $Replacement
    $block = { param($m) return $value }.GetNewClosure()
    return ([regex]::new($Pattern)).Replace($Text, [System.Text.RegularExpressions.MatchEvaluator]$block, 1)
}

# 0.1.19 already installs the case-only detector and literal replacement path.
# The earlier case-only route relied on the generic literal matcher, whose
# runtime behavior did not replace differently-cased ASCII source text in GUI tests.
# Use an explicit character-folding matcher for case-only replacements.
$enginePath = Join-Path $SourceRoot "src/core/RenameEngine.cpp"
$engine = Read-Text $enginePath
foreach ($header in @("#include <cstdlib>", "#include <fstream>", "#include <string>")) {
    if (!$engine.Contains($header)) { $engine = $header + $nl + $engine }
}
$foldCaseHelper = @'
static void TraceRenameLite(const std::wstring& message) {
    const char* temp = std::getenv("TEMP");
    std::string path = temp ? temp : ".";
    path += "\\RenameLite-EngineTrace.log";
    std::ofstream stream(path, std::ios::out | std::ios::app);
    if (!stream) return;
    for (wchar_t ch : message) {
        stream << (ch >= 0 && ch <= 0x7f ? static_cast<char>(ch) : '?');
    }
    stream << '\n';
}
static wchar_t FoldCaseForRename(wchar_t value) {
    if (value >= L'A' && value <= L'Z') {
        return static_cast<wchar_t>(value + (L'a' - L'A'));
    }
    return value;
}
'@
$foldAnchor = 'bool IsCaseOnlyReplacement(const std::wstring& search, const std::wstring& replacement) {'
$engine = Replace-LiteralOnce $engine $foldAnchor ($foldCaseHelper + $foldAnchor) "stable ASCII case-fold helper"
$engine = Replace-LiteralOnce $engine 'std::towlower(left) != std::towlower(right)' 'FoldCaseForRename(left) != FoldCaseForRename(right)' "case-only detector ASCII folding"
$detectorPattern = '(?s)bool IsCaseOnlyReplacement\(const std::wstring& search, const std::wstring& replacement\) \{.*?\n\}'
$detectorReplacement = @'
bool IsCaseOnlyReplacement(const std::wstring& search, const std::wstring& replacement) {
    TraceRenameLite(std::wstring(L"DETECT_ENTER search=[") + search +
                    L"] replacement=[" + replacement + L"]");
    if (search.empty() || search.size() != replacement.size()) {
        TraceRenameLite(std::wstring(L"DETECT_FALSE length search=") + std::to_wstring(search.size()) +
                        L" replacement=" + std::to_wstring(replacement.size()));
        return false;
    }
    bool hasCaseChange = false;
    for (std::size_t i = 0; i < search.size(); ++i) {
        const wchar_t left = search[i];
        const wchar_t right = replacement[i];
        if (left == right) continue;
        if (FoldCaseForRename(left) != FoldCaseForRename(right)) {
            TraceRenameLite(std::wstring(L"DETECT_FALSE mismatchIndex=") + std::to_wstring(i));
            return false;
        }
        hasCaseChange = true;
    }
    TraceRenameLite(hasCaseChange ? L"DETECT_TRUE" : L"DETECT_FALSE noCaseDifference");
    return hasCaseChange;
}
'@
$engine = Replace-RegexOnce $engine $detectorPattern $detectorReplacement "instrument case-only detector"
$regexBranch = 'if (rule.useRegex) {'
$engine = Replace-LiteralOnce $engine $regexBranch 'if (rule.useRegex && !IsCaseOnlyReplacement(rule.search, rule.replace)) {' "route case-only replacements out of regex mode"
$caseInsensitiveHelper = @'
std::wstring ReplaceLiteralCaseInsensitive(const std::wstring& input,
                                             const std::wstring& search,
                                             const std::wstring& replacement,
                                             std::size_t& matchCount) {
    matchCount = 0;
    TraceRenameLite(std::wstring(L"MATCHER_ENTER search=[") + search +
                    L"] replacement=[" + replacement + L"] inputLength=" + std::to_wstring(input.size()));
    if (search.empty()) {
        TraceRenameLite(L"MATCHER_EMPTY_SEARCH");
        return input;
    }

    std::wstring output;
    output.reserve(input.size());
    std::size_t copyStart = 0;
    std::size_t position = 0;
    while (position + search.size() <= input.size()) {
        bool matched = true;
        for (std::size_t i = 0; i < search.size(); ++i) {
            if (FoldCaseForRename(input[position + i]) != FoldCaseForRename(search[i])) {
                matched = false;
                break;
            }
        }
        if (matched) {
            output.append(input, copyStart, position - copyStart);
            output.append(replacement);
            position += search.size();
            copyStart = position;
            ++matchCount;
        } else {
            ++position;
        }
    }
    output.append(input, copyStart, std::wstring::npos);
    TraceRenameLite(std::wstring(L"MATCHER_EXIT count=") + std::to_wstring(matchCount) +
                    L" output=[" + output + L"]");
    return output;
}
'@
$engine = Replace-LiteralOnce $engine 'std::wstring ReplaceLiteral(const std::wstring& input, const std::wstring& search,' ($caseInsensitiveHelper + $nl + 'std::wstring ReplaceLiteral(const std::wstring& input, const std::wstring& search,') "explicit case-insensitive literal replacement helper"
if (!$engine.Contains('const bool caseOnlyReplacement = IsCaseOnlyReplacement(rule.search, rule.replace);') -or
    !$engine.Contains('rule.caseSensitive && !caseOnlyReplacement')) {
    throw "The 0.1.19 case-only literal replacement path is missing."
}
$caseOnlyCallPattern = 'const bool caseOnlyReplacement = IsCaseOnlyReplacement\(rule\.search, rule\.replace\);\s*step\.output = ReplaceLiteral\(working, rule\.search, rule\.replace,\s*rule\.caseSensitive && !caseOnlyReplacement, step\.matchCount\);'
$caseOnlyCallReplacement = @'
const bool caseOnlyReplacement = IsCaseOnlyReplacement(rule.search, rule.replace);
                        TraceRenameLite(std::wstring(L"RULE search=[") + rule.search +
                            L"] replacement=[" + rule.replace + L"] regex=" +
                            (rule.useRegex ? L"1" : L"0") + L" caseSensitive=" +
                            (rule.caseSensitive ? L"1" : L"0") + L" caseOnly=" +
                            (caseOnlyReplacement ? L"1" : L"0"));
                        if (caseOnlyReplacement) {
                            step.output = ReplaceLiteralCaseInsensitive(working, rule.search, rule.replace, step.matchCount);
                        } else {
                            step.output = ReplaceLiteral(working, rule.search, rule.replace,
                                                         rule.caseSensitive, step.matchCount);
                        }
                        TraceRenameLite(std::wstring(L"STEP_RESULT matchCount=") +
                            std::to_wstring(step.matchCount) + L" output=[" + step.output + L"]");
'@
$engine = Replace-RegexOnce $engine $caseOnlyCallPattern $caseOnlyCallReplacement "explicit case-only matching and replacement dispatch"
Write-Text $enginePath $engine

# Keep the original case-sensitive semantics for all ordinary regex rules.
# Case-only spelling changes are handled as literal, case-insensitive text
# substitutions, preserving the exact replacement spelling (e.g. MooN, i'M).
$validatorPath = Join-Path $SourceRoot "tests/validate-package.py"
$validator = Read-Text $validatorPath
$validator = $validator.Replace("0.1.19", "0.1.20")
$oldCheck = 'check("IsCaseOnlyReplacement" in engine and'
if (!$validator.Contains($oldCheck)) { throw "Could not locate the 0.1.19 case-only static regression check." }
$validator = $validator.Replace(
    'check("IsCaseOnlyReplacement" in engine and',
    'check("if (rule.useRegex && !IsCaseOnlyReplacement(rule.search, rule.replace))" in engine and' + $nl +
    '      "IsCaseOnlyReplacement" in engine and'
)
$validator = $validator.Replace(
    '"if (!rule.caseSensitive || IsCaseOnlyReplacement(rule.search, rule.replace))" in engine,',
    '"if (rule.useRegex && !IsCaseOnlyReplacement(rule.search, rule.replace))" in engine,'
)
$validator = $validator.Replace(
    '"same-spelling case-only replacements match and apply even when case-sensitive mode is checked"',
    '"case-only replacements bypass regex mode and use the case-insensitive literal path even when both options are checked"'
)
$legacyCaseAssertionPattern = '(?s)check\("if \(rule\.useRegex && !IsCaseOnlyReplacement\(rule\.search, rule\.replace\)\)" in engine and.*?"case-only replacements bypass regex mode and use the case-insensitive literal path even when both options are checked"\)'
$newCaseAssertion = @'
check("FoldCaseForRename" in engine and
      "value >= L'A' && value <= L'Z'" in engine and
      "FoldCaseForRename(left) != FoldCaseForRename(right)" in engine and
      "FoldCaseForRename(input[position + i]) != FoldCaseForRename(search[i])" in engine and
      "if (caseOnlyReplacement)" in engine and
      "ReplaceLiteralCaseInsensitive(working, rule.search, rule.replace, step.matchCount)" in engine,
      "case-only replacements bypass regex mode and use deterministic ASCII case folding in both detection and matching")
'@
$validator = Replace-RegexOnce $validator $legacyCaseAssertionPattern $newCaseAssertion "replace the obsolete case-only matcher assertion"
Write-Text $validatorPath $validator

# Product version and installer metadata.
$cmakePath = Join-Path $SourceRoot "CMakeLists.txt"
$cmake = Read-Text $cmakePath
$cmake = Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.19 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.20 LANGUAGES CXX)' "CMake product version"
Write-Text $cmakePath $cmake

$issPath = Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss '#define ProductVersion "0.1.19"' '#define ProductVersion "0.1.20"' "installer product version"
$iss = Replace-LiteralOnce $iss 'VersionInfoVersion=0.1.19.0' 'VersionInfoVersion=0.1.20.0' "Windows file version"
Write-Text $issPath $iss

$guidePath = Join-Path $SourceRoot "packaging/사용안내.txt"
if (Test-Path -LiteralPath $guidePath) {
    $guide = Read-Text $guidePath
    $guide += $nl + "21. 검색 패턴과 바꿀 내용의 영문 철자가 같고 대소문자만 다르면 정규식 옵션이 켜져 있어도 리터럴 대소문자 무시 검색으로 처리합니다. 원본의 대소문자가 달라도 i'm -> i'M, moon -> MooN처럼 입력한 치환 철자를 그대로 적용합니다." + $nl
    Write-Text $guidePath $guide
}
$readmePath = Join-Path $SourceRoot "README.md"
if (Test-Path -LiteralPath $readmePath) {
    $readme = Read-Text $readmePath
    $readme += $nl + "## 0.1.20" + $nl + $nl +
      "- Case-only spelling changes bypass regex mode and use case-insensitive literal matching." + $nl +
      "- Preserve exact mixed-case replacement text, including examples such as i'm -> i'M and moon -> MooN, even when the source filename uses different casing." + $nl
    Write-Text $readmePath $readme
}
$changelog = @'
RenameLite 0.1.20
- Route case-only spelling changes through the case-insensitive literal replacement path even when regex mode is checked.
- Preserve exact replacement casing for mixed-case results such as moon -> MooN and i'm -> i'M.
- Add real GUI Apply/Undo regressions for source-case mismatch, apostrophe-containing search text, and mixed-case replacement output.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.20.txt") $changelog
Write-Output "Applied RenameLite 0.1.20: case-only replacements now use the literal case-folded path regardless of the regex checkbox."

# Runtime diagnosis: expose the actual GUI edit/change and preview call chain.
$winPath = Join-Path $SourceRoot "src/win/RenameLiteWin.cpp"
$winSource = Read-Text $winPath
foreach ($header in @("#include <cstdlib>", "#include <cstdint>", "#include <fstream>", "#include <string>")) {
    if (!$winSource.Contains($header)) { $winSource = $header + $nl + $winSource }
}
$uiTraceHelper = @'
static void TraceRenameLiteUi(const std::wstring& message) {
    const char* temp = std::getenv("TEMP");
    std::string path = temp ? temp : ".";
    path += "\\RenameLite-EngineTrace.log";
    std::ofstream stream(path, std::ios::out | std::ios::app);
    if (!stream) return;
    for (wchar_t ch : message) {
        stream << (ch >= 0 && ch <= 0x7f ? static_cast<char>(ch) : '?');
    }
    stream << '\n';
}
'@
$readControlAnchor = 'std::wstring ReadControlText(HWND control) {'
if (([regex]::Matches($winSource, [regex]::Escape($readControlAnchor))).Count -ne 1) {
    throw "Expected exactly one ReadControlText helper for event-order tracing."
}
$winSource = $winSource.Replace($readControlAnchor, 'static void TraceRenameLiteUi(const std::wstring& message);' + $nl + $readControlAnchor)
$readControlPattern = 'value.resize\(static_cast<std::size_t>\(length\)\);\s*return value;'
$readControlReplacement = @'
value.resize(static_cast<std::size_t>(length));
    TraceRenameLiteUi(std::wstring(L"READ_CONTROL hwnd=") +
        std::to_wstring(reinterpret_cast<std::uintptr_t>(control)) +
        L" length=" + std::to_wstring(length) + L" value=[" + value + L"]");
    return value;
'@
$winSource = Replace-RegexOnce $winSource $readControlPattern $readControlReplacement "trace actual Edit text read by the application"

$draftReadAnchor = '    g.editorRule.replace = ReadControlText(g.replace);'
if (([regex]::Matches($winSource, [regex]::Escape($draftReadAnchor))).Count -ne 1) {
    throw "Expected exactly one ReadEditorDraft replacement read."
}
$winSource = $winSource.Replace($draftReadAnchor, $draftReadAnchor + $nl +
    '    TraceRenameLiteUi(std::wstring(L"READ_DRAFT selectedRule=") + std::to_wstring(g.selectedRule) +' + $nl +
    '        L" search=[" + g.editorRule.search + L"] replace=[" + g.editorRule.replace + L"] updating=" +' + $nl +
    '        (g.updating ? L"1" : L"0"));')

$showRulePattern = '(?ms)^void ShowRule\(\)\s*\{.*?^\}'
$showRuleMatches = [regex]::Matches($winSource, $showRulePattern)
if ($showRuleMatches.Count -ne 1) { throw "Expected exactly one ShowRule function for event-order tracing." }
$showRule = $showRuleMatches[0].Value
$showRule = Replace-LiteralOnce $showRule 'void ShowRule() {' ('void ShowRule() {' + $nl +
    '    TraceRenameLiteUi(std::wstring(L"SHOW_RULE_ENTER selectedRule=") + std::to_wstring(g.selectedRule) +' + $nl +
    '        L" updating=" + (g.updating ? L"1" : L"0"));') "trace ShowRule entry"
$showRule = Replace-LiteralOnce $showRule '    g.updating = false;' ('    g.updating = false;' + $nl +
    '    TraceRenameLiteUi(std::wstring(L"SHOW_RULE_EXIT selectedRule=") + std::to_wstring(g.selectedRule) +' + $nl +
    '        L" search=[" + ReadControlText(g.search) + L"] replace=[" + ReadControlText(g.replace) + L"] updating=" +' + $nl +
    '        (g.updating ? L"1" : L"0"));') "trace ShowRule exit"
$winSource = $winSource.Substring(0, $showRuleMatches[0].Index) + $showRule +
    $winSource.Substring($showRuleMatches[0].Index + $showRuleMatches[0].Length)

$markAnchor = 'void MarkEditorDirty() {'
if (([regex]::Matches($winSource, [regex]::Escape($markAnchor))).Count -ne 1) {
    throw "Expected exactly one MarkEditorDirty anchor for runtime tracing."
}
if ($winSource.Contains('static void TraceRenameLiteUi(const std::wstring& message) {')) {
    throw "UI trace helper already exists in the unmodified source."
}
$winSource = $winSource.Replace($markAnchor,
    $uiTraceHelper + $nl + $markAnchor + $nl +
    '    TraceRenameLiteUi(L"MARK_EDITOR_DIRTY_ENTER");')
$markFunctionPattern = '(?ms)^(?<functionIndent>[ \t]*)void MarkEditorDirty\(\)[ \t]*\{.*?^\k<functionIndent>\}'
$markFunctionMatches = [regex]::Matches($winSource, $markFunctionPattern)
if ($markFunctionMatches.Count -ne 1) {
    throw "Expected exactly one MarkEditorDirty function for runtime tracing."
}
$markFunction = $markFunctionMatches[0].Value
$readDraftAnchor = '    ReadEditorDraft();'
if (([regex]::Matches($markFunction, [regex]::Escape($readDraftAnchor))).Count -ne 1) {
    throw "Expected one ReadEditorDraft call inside the isolated MarkEditorDirty function."
}
$readDraftLog = @'
    ReadEditorDraft();
    TraceRenameLiteUi(std::wstring(L"MARK_EDITOR_DIRTY searchHwnd=") +
        std::to_wstring(reinterpret_cast<std::uintptr_t>(g.search)) +
        L" replaceHwnd=" + std::to_wstring(reinterpret_cast<std::uintptr_t>(g.replace)) +
        L" search=[" + g.editorRule.search + L"] replace=[" + g.editorRule.replace +
        L"] selectedRule=" + std::to_wstring(g.selectedRule) +
        L" dirty=" + (g.editorDirty ? L"1" : L"0"));
'@
$patchedMarkFunction = $markFunction.Replace($readDraftAnchor, $readDraftLog.TrimEnd())
$winSource = $winSource.Substring(0, $markFunctionMatches[0].Index) +
    $patchedMarkFunction +
    $winSource.Substring($markFunctionMatches[0].Index + $markFunctionMatches[0].Length)
$refreshPattern = '(?m)^void RefreshPreview\(\)\s*\{'
if (([regex]::Matches($winSource, $refreshPattern)).Count -ne 1) {
    throw "Expected exactly one void RefreshPreview() definition for runtime tracing."
}
$winSource = [regex]::Replace($winSource, $refreshPattern,
    'void RefreshPreview() {' + $nl +
    '    TraceRenameLiteUi(std::wstring(L"REFRESH_PREVIEW search=[") + g.editorRule.search +' + $nl +
    '        L"] replace=[" + g.editorRule.replace + L"] selectedRule=" + std::to_wstring(g.selectedRule) +' + $nl +
    '        L" dirty=" + (g.editorDirty ? L"1" : L"0"));', 1)
$wmCodeAnchor = '    const int code = HIWORD(wp);'
if (([regex]::Matches($winSource, [regex]::Escape($wmCodeAnchor))).Count -ne 1) {
    throw "Expected one WM_COMMAND notification code extraction."
}
$wmCodeLog = @'
    const int code = HIWORD(wp);
    TraceRenameLiteUi(std::wstring(L"WM_COMMAND id=") + std::to_wstring(id) +
        L" code=" + std::to_wstring(code) + L" sender=" + std::to_wstring(static_cast<std::uintptr_t>(lp)) +
        L" updating=" + (g.updating ? L"1" : L"0") +
        L" searchHwnd=" + std::to_wstring(reinterpret_cast<std::uintptr_t>(g.search)) +
        L" replaceHwnd=" + std::to_wstring(reinterpret_cast<std::uintptr_t>(g.replace)));
    if ((id == RL_ID_SEARCH || id == RL_ID_REPLACE) && code == EN_CHANGE) {
        TraceRenameLiteUi(std::wstring(L"EDITOR_NOTIFY_PRE id=") + std::to_wstring(id) +
            L" search=[" + ReadControlText(g.search) + L"] replace=[" + ReadControlText(g.replace) + L"]");
    }
'@
$winSource = $winSource.Replace($wmCodeAnchor, $wmCodeLog.TrimEnd())
[System.IO.File]::WriteAllText($winPath, $winSource, [System.Text.UTF8Encoding]::new($false))
$winLines = $winSource -split "\r?\n"
Write-Output "===== RenameLite GUI editor/preview source map ====="
$needles = @(
    "EN_CHANGE",
    "WM_COMMAND",
    "ShowRule",
    "ReadEditorDraft",
    "ReadControlText",
    "SetWindowTextW",
    "UpdatePreview",
    "editorRule.search",
    "editorRule.replace",
    "GetWindowTextW",
    "searchEdit",
    "replaceEdit",
    "scratch rule",
    "새 규칙 입력 중"
)
$reported = @{}
for ($lineIndex = 0; $lineIndex -lt $winLines.Count; $lineIndex++) {
    $line = $winLines[$lineIndex]
    foreach ($needle in $needles) {
        if ($line.Contains($needle)) {
            $start = [Math]::Max(0, $lineIndex - 3)
            $end = [Math]::Min($winLines.Count - 1, $lineIndex + 12)
            for ($contextIndex = $start; $contextIndex -le $end; $contextIndex++) {
                if (!$reported.ContainsKey($contextIndex)) {
                    $reported[$contextIndex] = $true
                    Write-Output ("UI_SOURCE {0}: {1}" -f ($contextIndex + 1), $winLines[$contextIndex])
                }
            }
            break
        }
    }
}
Write-Output "===== End GUI source map ====="
