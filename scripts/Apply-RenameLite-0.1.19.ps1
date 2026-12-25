param([Parameter(Mandatory=$true)][string]$SourceRoot)
$ErrorActionPreference = 'Stop'
$utf8 = [System.Text.UTF8Encoding]::new($false)
$nl = [string][char]10
$crlf = ([string][char]13) + ([string][char]10)

function Read-Text([string]$Path) { [System.IO.File]::ReadAllText($Path) }
function Write-Text([string]$Path, [string]$Text) {
    $Text = $Text.Replace($crlf, $nl).Replace([string][char]13, $nl)
    [System.IO.File]::WriteAllText($Path, $Text, $utf8)
}
function Replace-LiteralOnce([string]$Text, [string]$Old, [string]$New, [string]$Label) {
    $Text = $Text.Replace($crlf, $nl).Replace([string][char]13, $nl)
    $Old = $Old.Replace($crlf, $nl).Replace([string][char]13, $nl)
    $New = $New.Replace($crlf, $nl).Replace([string][char]13, $nl)
    $count = ([regex]::Matches($Text, [regex]::Escape($Old))).Count
    if ($count -ne 1) { throw "$Label expected one literal block, found $count." }
    return $Text.Replace($Old, $New)
}
function Replace-RegexOnce([string]$Text, [string]$Pattern, [string]$Replacement, [string]$Label) {
    $Text = $Text.Replace($crlf, $nl).Replace([string][char]13, $nl)
    $matches = [regex]::Matches($Text, $Pattern)
    if ($matches.Count -ne 1) { throw "$Label expected exactly one match, found $($matches.Count)." }
    $value = $Replacement.Replace($crlf, $nl).Replace([string][char]13, $nl)
    $block = { param($m) return $value }.GetNewClosure()
    return ([regex]::new($Pattern)).Replace($Text, [System.Text.RegularExpressions.MatchEvaluator]$block, 1)
}

# 1) Start with both matching options checked. Keep the options enabled.
$winPath = Join-Path $SourceRoot "src/win/RenameLiteWin.cpp"
$win = Read-Text $winPath
$win = Replace-LiteralOnce $win '        g.editorRule.useRegex = false;' '        g.editorRule.useRegex = true;' "default regex option on at startup"
$win = Replace-LiteralOnce $win '        g.editorRule.caseSensitive = false;' '        g.editorRule.caseSensitive = true;' "default case-sensitive option on at startup"
$win = Replace-LiteralOnce $win '        SendMessageW(g.regex, BM_SETCHECK, BST_UNCHECKED, 0);' '        SendMessageW(g.regex, BM_SETCHECK, BST_CHECKED, 0);' "check regex option at startup"
$win = Replace-LiteralOnce $win '        SendMessageW(g.caseSensitive, BM_SETCHECK, BST_UNCHECKED, 0);' '        SendMessageW(g.caseSensitive, BM_SETCHECK, BST_CHECKED, 0);' "check case-sensitive option at startup"

# 2) Do not discard legitimate paths because their first two characters are "--".
# CommandLineToArgvW already handles Windows double-quoted arguments, spaces,
# apostrophes, ampersands and brackets. Only the known synthetic marker is skipped.
$win = Replace-LiteralOnce $win '        if (arg.rfind(L"--", 0) == 0) continue;' '' "preserve path arguments instead of treating all -- prefixes as switches"
if ($win.Contains('arg.rfind(L"--", 0)')) { throw "Generic -- argument filtering remains in ParseCommandFiles." }
Write-Text $winPath $win

# 3) Treat a replacement differing from the search text only by letter case as
# a case-conversion request. This intentionally still matches regardless of the
# current case-sensitive checkbox, without changing ordinary case-sensitive rules.
$enginePath = Join-Path $SourceRoot "src/core/RenameEngine.cpp"
$engine = Read-Text $enginePath
$caseOnlyHelper = @'
bool IsCaseOnlyReplacement(const std::wstring& search, const std::wstring& replacement) {
    if (search.empty() || search.size() != replacement.size()) return false;
    bool hasCaseChange = false;
    for (std::size_t i = 0; i < search.size(); ++i) {
        const wchar_t left = search[i];
        const wchar_t right = replacement[i];
        if (left == right) continue;
        if (std::towlower(left) != std::towlower(right)) return false;
        hasCaseChange = true;
    }
    return hasCaseChange;
}
'@
$engine = Replace-LiteralOnce $engine 'std::wstring ReplaceLiteral(const std::wstring& input, const std::wstring& search,' ($caseOnlyHelper + $nl + 'std::wstring ReplaceLiteral(const std::wstring& input, const std::wstring& search,') "case-only replacement detector"
$engine = Replace-LiteralOnce $engine '                        if (!rule.caseSensitive) flags |= std::regex_constants::icase;' '                        if (!rule.caseSensitive || IsCaseOnlyReplacement(rule.search, rule.replace)) flags |= std::regex_constants::icase;' "allow case-only regex replacement to find source letters in any case"
$engine = Replace-LiteralOnce $engine '                        step.output = ReplaceLiteral(working, rule.search, rule.replace,' ('                        const bool caseOnlyReplacement = IsCaseOnlyReplacement(rule.search, rule.replace);' + $nl + '                        step.output = ReplaceLiteral(working, rule.search, rule.replace,') "detect case-only literal replacements"
$engine = Replace-LiteralOnce $engine '                                                     rule.caseSensitive, step.matchCount);' '                                                     rule.caseSensitive && !caseOnlyReplacement, step.matchCount);' "allow case-only literal replacement across input casing"
Write-Text $enginePath $engine

# 4) Add static regression guards. The Windows workflow separately performs real
# GUI tests with paths containing apostrophes and special punctuation.
$validatorPath = Join-Path $SourceRoot "tests/validate-package.py"
$validator = Read-Text $validatorPath
$validator = $validator.Replace("0.1.18", "0.1.19")
$validator = $validator.Replace('"g.editorRule.useRegex = false;"', '"g.editorRule.useRegex = true;"')
$validator = $validator.Replace('"g.editorRule.caseSensitive = false;"', '"g.editorRule.caseSensitive = true;"')
$validator = $validator.Replace('"SendMessageW(g.regex, BM_SETCHECK, BST_UNCHECKED, 0);"', '"SendMessageW(g.regex, BM_SETCHECK, BST_CHECKED, 0);"')
$validator = $validator.Replace('"SendMessageW(g.caseSensitive, BM_SETCHECK, BST_UNCHECKED, 0);"', '"SendMessageW(g.caseSensitive, BM_SETCHECK, BST_CHECKED, 0);"')
$validator = $validator.Replace("startup scratch editor defaults to literal matching with case-sensitive matching off", "startup scratch editor defaults to regex and case-sensitive matching on")
$validator = $validator.Replace("the no-saved-rule branch explicitly starts both matching options unchecked", "the no-saved-rule branch explicitly starts both matching options checked")
$marker = "All RenameLite 0.1.19 startup, case-only and path-argument checks passed."
if ($validator.Contains($marker)) { throw "0.1.19 regression checks already exist." }
$checks = @'
check("g.editorRule.useRegex = true;" in win and
      "g.editorRule.caseSensitive = true;" in win and
      "SendMessageW(g.regex, BM_SETCHECK, BST_CHECKED, 0);" in win and
      "SendMessageW(g.caseSensitive, BM_SETCHECK, BST_CHECKED, 0);" in win,
      "regex and case-sensitive matching options both start checked")
check("IsCaseOnlyReplacement" in engine and
      "rule.caseSensitive && !caseOnlyReplacement" in engine and
      "if (!rule.caseSensitive || IsCaseOnlyReplacement(rule.search, rule.replace))" in engine,
      "same-spelling case-only replacements match and apply even when case-sensitive mode is checked")
command_parser = win.split("std::vector<std::wstring> ParseCommandFiles()", 1)[1].split("bool ForwardToExistingInstance", 1)[0]
check("CommandLineToArgvW" in command_parser and
      'if (arg == L"--files") continue;' in command_parser and
      'arg.rfind(L"--", 0)' not in command_parser,
      "quoted filenames and paths containing punctuation are retained as command-line file arguments")
'@
$validator = $validator.TrimEnd() + $nl + $nl + $checks + $nl + 'print("' + $marker + '")' + $nl
Write-Text $validatorPath $validator

# 5) Advance product metadata only on this separate working branch.
$cmakePath = Join-Path $SourceRoot "CMakeLists.txt"
$cmake = Read-Text $cmakePath
$cmake = Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.18 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.19 LANGUAGES CXX)' "CMake product version"
Write-Text $cmakePath $cmake

$issPath = Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss '#define ProductVersion "0.1.18"' '#define ProductVersion "0.1.19"' "installer product version"
$iss = Replace-LiteralOnce $iss 'VersionInfoVersion=0.1.18.0' 'VersionInfoVersion=0.1.19.0' "Windows file version"
Write-Text $issPath $iss

$guidePath = Join-Path $SourceRoot "packaging/사용안내.txt"
if (Test-Path -LiteralPath $guidePath) {
    $guide = Read-Text $guidePath
    $guide += $nl + "19. 프로그램 시작 시 '정규식 사용'과 '대소문자 구분'이 체크된 상태로 시작합니다. 검색 패턴과 바꿀 내용의 영문 철자가 같고 대소문자만 다르면 원본 파일의 대소문자와 관계없이 치환하며, 그 외 검색은 설정한 대소문자 구분 옵션을 따릅니다." + $nl
    $guide += "20. 탐색기에서 전달된 파일 경로는 Windows 명령행 인수 규칙으로 읽습니다. 파일명에 작은따옴표, 공백, 괄호, 대괄호, 앰퍼샌드 등 일반 기호가 있어도 파일 항목에서 누락하지 않습니다." + $nl
    Write-Text $guidePath $guide
}

$readmePath = Join-Path $SourceRoot "README.md"
if (Test-Path -LiteralPath $readmePath) {
    $readme = Read-Text $readmePath
    $readme += $nl + "## 0.1.19" + $nl + $nl +
      "- 시작 시 '정규식 사용'과 '대소문자 구분' 옵션을 체크 상태로 시작합니다." + $nl +
      "- 검색과 치환이 같은 영문 철자이고 대소문자만 다르면, 체크된 상태에서도 입력 파일의 대소문자와 무관하게 대소문자 변경을 적용합니다." + $nl +
      "- 탐색기에서 넘어오는 인수 중 '--'로 시작한다는 이유만으로 파일 경로를 제거하지 않습니다. 작은따옴표와 일반 특수문자가 포함된 경로도 유지합니다." + $nl
    Write-Text $readmePath $readme
}

$changelog = @'
RenameLite 0.1.19
- Start with both "정규식 사용" and "대소문자 구분" checked.
- Make a same-spelling, case-only search/replacement a case-conversion operation, matching source text in any case even while case-sensitive matching is checked.
- Preserve all file arguments returned by CommandLineToArgvW except the explicit synthetic --files marker; do not drop arguments merely because they begin with two hyphens.
- Keep quoted paths containing spaces, apostrophes and ordinary punctuation intact.
- Preserve the existing rename transaction, conflict checks, overwrite protection and Undo path.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.19.txt") $changelog

Write-Output "Applied RenameLite 0.1.19: checked regex defaults, case-only conversion matching and robust file argument retention."
