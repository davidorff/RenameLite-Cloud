param([Parameter(Mandatory=$true)][string]$SourceRoot)
$ErrorActionPreference = 'Stop'
$utf8 = [System.Text.UTF8Encoding]::new($false)
$nl = [Environment]::NewLine

function Read-Text([string]$Path) { [System.IO.File]::ReadAllText($Path) }
function Write-Text([string]$Path, [string]$Text) { [System.IO.File]::WriteAllText($Path, $Text, $utf8) }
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

$winPath = Join-Path $SourceRoot "src/win/RenameLiteWin.cpp"
$win = Read-Text $winPath

# Start with a neutral, non-regex scratch editor. Both checkboxes stay interactive.
$win = Replace-LiteralOnce $win '    g.editorRule.useRegex = true;' '    g.editorRule.useRegex = false;' "default scratch editor to literal text mode"
$win = Replace-LiteralOnce $win '    EnableWindow(g.regex, has);' '    EnableWindow(g.regex, TRUE);' "keep regex checkbox enabled without a selected saved rule"
$win = Replace-LiteralOnce $win '    EnableWindow(g.caseSensitive, has);' '    EnableWindow(g.caseSensitive, TRUE);' "keep case-sensitive checkbox enabled without a selected saved rule"
# The original no-selection branch re-checks regex after setting editorRule.
# Override that exact default command so the UI and editor really start literal.
$win = Replace-LiteralOnce $win '        SendMessageW(g.regex, BM_SETCHECK, BST_CHECKED, 0);' '        SendMessageW(g.regex, BM_SETCHECK, BST_UNCHECKED, 0);' "start with regex checkbox unchecked when no saved rule is selected"




# Do not run stored rules merely because they are present in the persistent list.
# A selected saved rule keeps the established full-rule-list behavior. With no
# selected saved rule, only the user's non-empty scratch rule can be previewed.
$scratchOnlyPreview = @'
std::vector<RenameRule> RulesForPreview() {
    if (g.selectedRule >= 0 && g.selectedRule < static_cast<int>(g.ruleData.size())) {
        auto rules = g.ruleData;
        rules[g.selectedRule] = g.editorRule;
        return rules;
    }
    if (g.editorDirty && !g.editorRule.search.empty()) {
        return { g.editorRule };
    }
    return {};
}
'@
$win = Replace-RegexOnce $win 'std::vector<RenameRule> RulesForPreview\(\)\s*\{[\s\S]*?\n\}' $scratchOnlyPreview "apply no saved rules while startup editor is empty and unselected"

if (!$win.Contains('g.editorRule.useRegex = false;') -or
    !$win.Contains('EnableWindow(g.regex, TRUE);') -or
    !$win.Contains('EnableWindow(g.caseSensitive, TRUE);') -or
    !$win.Contains('if (g.editorDirty && !g.editorRule.search.empty())') -or
    !$win.Contains('return { g.editorRule };') -or
    !$win.Contains('    return {};')) {
    throw "The neutral no-regex startup implementation is incomplete."
}
Write-Text $winPath $win

# Add static regression checks for the startup defaults and preview isolation.
$validatorPath = Join-Path $SourceRoot "tests/validate-package.py"
$validator = Read-Text $validatorPath
$validator = $validator.Replace("0.1.17", "0.1.18")
# 0.1.17's scratch-preview assertion described its earlier implementation.
# 0.1.18 isolates scratch preview inside RulesForPreview(), so retain the Add
# and dirty-editor assertions without requiring the removed old preview clause.
$replacementScratchCheck = @'
check("if (g.updating) return;" in win and
      "if (g.selectedRule < 0 && g.editorDirty)" in win and
      "if (g.editorRule.search.empty())" in win and
      "g.ruleData.push_back(g.editorRule);" in win and
      "새 규칙 입력 중" in win,
      "typing into the empty startup editor creates a live scratch rule and Add persists it as a new rule")
'@
$replacementScratchCheck = @'
check("if (g.updating) return;" in win and
      "if (g.selectedRule < 0 && g.editorDirty)" in win and
      "if (g.editorRule.search.empty())" in win and
      "g.ruleData.push_back(g.editorRule);" in win and
      "새 규칙 입력 중" in win,
      "typing into the empty startup editor creates a live scratch rule and Add persists it as a new rule")
'@
$validator = Replace-RegexOnce $validator '(?s)check\("if \(g\.updating\) return;" in win and.*?"typing into the empty startup editor creates a live scratch preview and Add persists it as a new rule"\)' $replacementScratchCheck "update the 0.1.17 scratch assertion for the 0.1.18 isolated preview"

$checks = @'
check("g.editorRule.useRegex = false;" in win and
      "g.editorRule.caseSensitive = false;" in win,
      "startup scratch editor defaults to literal matching with case-sensitive matching off")
check("EnableWindow(g.regex, TRUE);" in win and
      "EnableWindow(g.caseSensitive, TRUE);" in win,
      "regex and case-sensitive checkboxes remain enabled when no saved rule is selected")
check("g.editorRule.useRegex = false;" in win and
      "SendMessageW(g.regex, BM_SETCHECK, BST_UNCHECKED, 0);" in win and
      "SendMessageW(g.caseSensitive, BM_SETCHECK, BST_UNCHECKED, 0);" in win,
      "the no-saved-rule branch explicitly starts both matching options unchecked")
preview_rules = win.split("std::vector<RenameRule> RulesForPreview()", 1)[1].split("void RefreshPreview()", 1)[0]
check("return {};" in preview_rules and
      "return { g.editorRule };" in preview_rules and
      "auto rules = g.ruleData;" in preview_rules,
      "startup applies no stored rules while unselected; a typed scratch rule is isolated; selecting a saved rule retains the stored rules")
'@
if ($validator.Contains("startup applies no stored rules while unselected")) {
    throw "The 0.1.18 no-regex-startup assertions already exist."
}
$validator = $validator.TrimEnd() + $nl + $nl + $checks + $nl +
    'print("All RenameLite 0.1.18 no-regex startup checks passed.")'
Write-Text $validatorPath $validator

$cmakePath = Join-Path $SourceRoot "CMakeLists.txt"
$cmake = Read-Text $cmakePath
$cmake = Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.17 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.18 LANGUAGES CXX)' "CMake product version"
Write-Text $cmakePath $cmake

$issPath = Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss '#define ProductVersion "0.1.17"' '#define ProductVersion "0.1.18"' "installer product version"
$iss = Replace-LiteralOnce $iss 'VersionInfoVersion=0.1.17.0' 'VersionInfoVersion=0.1.18.0' "Windows file version"
Write-Text $issPath $iss

$guidePath = Join-Path $SourceRoot "packaging/사용안내.txt"
if (Test-Path $guidePath) {
    $guide = Read-Text $guidePath
    $guide = $guide.Replace("0.1.17", "0.1.18")
    $guide += $nl + "18. 프로그램 시작 시 저장된 정규식 규칙은 목록에 보존되지만 자동 적용되지 않습니다. 규칙을 선택하거나 새 검색 패턴을 입력해야 미리보기에 반영됩니다. 시작 상태에서는 '정규식 사용'과 '대소문자 구분'이 모두 해제되어 있으며 두 옵션을 바로 변경할 수 있습니다."
    Write-Text $guidePath $guide
}

$readmePath = Join-Path $SourceRoot "README.md"
if (Test-Path $readmePath) {
    $readme = Read-Text $readmePath
    $readme = $readme.Replace("0.1.17", "0.1.18")
    $readme += $nl + "## 0.1.18" + $nl + $nl +
      "- 시작 시 저장된 정규식 규칙은 목록에 유지하되 자동 미리보기 적용은 중단합니다." + $nl +
      "- 저장 규칙을 선택하지 않은 빈 시작 상태에서는 어떤 정규식도 적용하지 않습니다." + $nl +
      "- 새 검색 패턴을 입력하면 임시 규칙만 미리보기에 반영됩니다." + $nl +
      "- 정규식 사용과 대소문자 구분 체크박스는 시작 시 해제되고 즉시 조작할 수 있습니다." + $nl
    Write-Text $readmePath $readme
}

$changelog = @'
RenameLite 0.1.18
- Start with an empty, literal-text editor: regex use and case-sensitive matching are both unchecked.
- Keep both option checkboxes enabled so the user can immediately toggle them without selecting a saved rule.
- Retain saved regex rules in the left-hand list but do not apply any of them at startup while no saved rule is selected.
- When the user types a new pattern without selecting a saved rule, preview only that transient scratch rule.
- Selecting a saved rule preserves the established saved-rule list behavior and existing edit/save flow.
- Add regression checks for unchecked/enabled options and unchanged filenames before a rule is selected.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.18.txt") $changelog

Write-Output "Applied RenameLite 0.1.18: no regex at startup; both regex options are enabled and unchecked."
