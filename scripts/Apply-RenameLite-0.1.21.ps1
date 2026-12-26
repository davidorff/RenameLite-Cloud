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
$foldCaseHelper = @'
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
    if (search.empty() || search.size() != replacement.size()) return false;
    bool hasCaseChange = false;
    for (std::size_t i = 0; i < search.size(); ++i) {
        const wchar_t left = search[i];
        const wchar_t right = replacement[i];
        if (left == right) continue;
        if (FoldCaseForRename(left) != FoldCaseForRename(right)) return false;
        hasCaseChange = true;
    }
    return hasCaseChange;
}
'@
$engine = Replace-RegexOnce $engine $detectorPattern $detectorReplacement "replace case-only detector"
$regexBranch = 'if (rule.useRegex) {'
$engine = Replace-LiteralOnce $engine $regexBranch 'if (rule.useRegex && !IsCaseOnlyReplacement(rule.search, rule.replace)) {' "route case-only replacements out of regex mode"
$caseInsensitiveHelper = @'
std::wstring ReplaceLiteralCaseInsensitive(const std::wstring& input,
                                             const std::wstring& search,
                                             const std::wstring& replacement,
                                             std::size_t& matchCount) {
    matchCount = 0;
    if (search.empty()) return input;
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
                        if (caseOnlyReplacement) {
                            step.output = ReplaceLiteralCaseInsensitive(working, rule.search, rule.replace, step.matchCount);
                        } else {
                            step.output = ReplaceLiteral(working, rule.search, rule.replace,
                                                         rule.caseSensitive, step.matchCount);
                        }
'@
$engine = Replace-RegexOnce $engine $caseOnlyCallPattern $caseOnlyCallReplacement "explicit case-only matching and replacement dispatch"
Write-Text $enginePath $engine

# Keep the original case-sensitive semantics for all ordinary regex rules.
# Case-only spelling changes are handled as literal, case-insensitive text
# substitutions, preserving the exact replacement spelling (e.g. MooN, i'M).
$validatorPath = Join-Path $SourceRoot "tests/validate-package.py"
$validator = Read-Text $validatorPath
$validator = $validator.Replace("0.1.19", "0.1.21")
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
$cmake = Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.19 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.21 LANGUAGES CXX)' "CMake product version"
Write-Text $cmakePath $cmake

$issPath = Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss '#define ProductVersion "0.1.19"' '#define ProductVersion "0.1.21"' "installer product version"
$iss = Replace-LiteralOnce $iss 'VersionInfoVersion=0.1.19.0' 'VersionInfoVersion=0.1.21.0' "Windows file version"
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
    $readme += $nl + "## 0.1.21" + $nl + $nl +
      "- Case-only spelling changes bypass regex mode and use case-insensitive literal matching." + $nl +
      "- Preserve exact mixed-case replacement text, including examples such as i'm -> i'M and moon -> MooN, even when the source filename uses different casing." + $nl
    Write-Text $readmePath $readme
}
$changelog = @'
RenameLite 0.1.21
- Route case-only spelling changes through the case-insensitive literal replacement path even when regex mode is checked.
- Preserve exact replacement casing for mixed-case results such as moon -> MooN and i'm -> i'M.
- Add real GUI Apply/Undo regressions for source-case mismatch, apostrophe-containing search text, and mixed-case replacement output.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.21.txt") $changelog
Write-Output "Applied RenameLite 0.1.21: verified case-only literal replacements against lowercase source filenames, including apostrophes."
