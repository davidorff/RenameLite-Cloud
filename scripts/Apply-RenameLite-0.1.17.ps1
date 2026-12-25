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
    return ([regex]::new($Pattern)).Replace($Text, $Replacement, 1)
}

# Empty, immediately editable search/replacement fields with a transient scratch rule.
$winPath = Join-Path $SourceRoot "src/win/RenameLiteWin.cpp"
$win = Read-Text $winPath

$win = Replace-RegexOnce $win '(?s)(void ReadEditorDraft\(\)\s*\{\s*)if \(g\.selectedRule < 0 \|\| g\.selectedRule >= static_cast<int>\(g\.ruleData\.size\(\)\)\) return;' '$1    // Read the transient scratch editor too when no saved rule is selected.' "read editor draft with no selected saved rule"

$win = Replace-RegexOnce $win 'if \(g\.updating \|\| g\.selectedRule < 0 \|\|\s*g\.selectedRule >= static_cast<int>\(g\.ruleData\.size\(\)\)\) return;' 'if (g.updating) return;' "allow editing the scratch rule"

$win = Replace-LiteralOnce $win '    EnableWindow(g.search, has);' '    EnableWindow(g.search, TRUE);' "keep search pattern enabled without a selected rule"
$win = Replace-LiteralOnce $win '    EnableWindow(g.replace, has);' '    EnableWindow(g.replace, TRUE);' "keep replacement enabled without a selected rule"

$win = Replace-LiteralOnce $win '    Status(L"수정 중 — 저장하려면 왼쪽 정규식 항목을 더블클릭하세요.");' '    Status(g.selectedRule < 0 ? L"새 규칙 입력 중 — 미리보기에 반영됩니다. 저장하려면 규칙 추가를 누르세요." : L"수정 중 — 저장하려면 왼쪽 정규식 항목을 더블클릭하세요.");' "show correct scratch-rule save instruction"
$win = Replace-LiteralOnce $win '        L"저장하지 않은 수정사항이 있습니다. 저장하지 않고 폐기할까요? 저장은 정규식 항목을 더블클릭해야 합니다.",' '        L"저장하지 않은 수정사항이 있습니다. 저장하지 않고 폐기할까요? 새 규칙은 규칙 추가, 기존 규칙은 목록 더블클릭으로 저장합니다.",' "explain both scratch and saved-rule commit paths"

$emptyScratchDefaults = 'g.editorRule = RenameRule{};' + $nl + '        g.editorRule.useRegex = true;' + $nl + '        g.editorRule.caseSensitive = false;' + $nl + '        g.editorRule.enabled = true;' + $nl + '        SetWindowTextW(g.search, L"");'
$win = Replace-RegexOnce $win 'g\.editorRule = RenameRule\{\};\s*SetWindowTextW\(g\.search, L""\);' $emptyScratchDefaults "initialize the empty scratch rule with normal regex defaults"

$scratchRulesFunction = @'
std::vector<RenameRule> RulesForPreview() {
    auto rules = g.ruleData;
    if (g.selectedRule >= 0 && g.selectedRule < static_cast<int>(rules.size())) {
        rules[g.selectedRule] = g.editorRule;
    } else if (g.editorDirty && !g.editorRule.search.empty()) {
        rules.push_back(g.editorRule);
    }
    return rules;
}
'@
$win = Replace-RegexOnce $win 'std::vector<RenameRule> RulesForPreview\(\)\s*\{\s*auto rules = g\.ruleData;\s*if \(g\.selectedRule >= 0 && g\.selectedRule < static_cast<int>\(rules\.size\(\)\)\)\s*rules\[g\.selectedRule\]\s*= g\.editorRule;\s*return rules;\s*\}' $scratchRulesFunction "include the unsaved scratch rule in live preview and Apply"

$addRuleBlock = @'
    if (id == RL_ID_ADD) {
        if (g.selectedRule < 0 && g.editorDirty) {
            if (g.editorRule.search.empty()) {
                Status(L"규칙을 추가하려면 검색 패턴을 먼저 입력하세요.");
                return 0;
            }
            g.ruleData.push_back(g.editorRule);
            g.selectedRule = static_cast<int>(g.ruleData.size()) - 1;
            SaveRuleList();
            FillRules();
            ShowRule();
            RefreshPreview();
            Status(L"새 정규식 규칙을 저장했습니다.");
            return 0;
        }
        if (!ConfirmDiscardDraft()) return 0;
        RenameRule rule;
'@
$win = Replace-RegexOnce $win 'if \(id == RL_ID_ADD\) \{\s*if \(!ConfirmDiscardDraft\(\)\) return 0;\s*RenameRule rule;' $addRuleBlock "save the typed scratch rule when Add is clicked"

if (!$win.Contains('EnableWindow(g.search, TRUE);') -or !$win.Contains('EnableWindow(g.replace, TRUE);') -or
    !$win.Contains('else if (g.editorDirty && !g.editorRule.search.empty())') -or
    !$win.Contains('if (g.selectedRule < 0 && g.editorDirty)')) {
    throw "Editable empty-startup editor implementation is incomplete."
}
Write-Text $winPath $win

$validatorPath = Join-Path $SourceRoot "tests/validate-package.py"
$validator = Read-Text $validatorPath
$validator = $validator.Replace("0.1.16", "0.1.17")
$checks = @'
check("EnableWindow(g.search, TRUE);" in win and "EnableWindow(g.replace, TRUE);" in win,
      "search pattern and replacement are enabled even when no saved rule is selected")
check("if (g.updating) return;" in win and
      "else if (g.editorDirty && !g.editorRule.search.empty())" in win and
      "if (g.selectedRule < 0 && g.editorDirty)" in win and
      "if (g.editorRule.search.empty())" in win and
      "g.ruleData.push_back(g.editorRule);" in win and
      "새 규칙 입력 중" in win,
      "typing into the empty startup editor creates a live scratch preview and Add persists it as a new rule")
'@
if ($validator.Contains("search pattern and replacement are enabled even when no saved rule is selected")) {
    throw "The 0.1.17 editable-startup regression checks already exist."
}
$validator = $validator.TrimEnd() + $nl + $nl + $checks + $nl +
    'print("All RenameLite 0.1.17 editable empty-startup checks passed.")'
Write-Text $validatorPath $validator

$cmakePath = Join-Path $SourceRoot "CMakeLists.txt"
$cmake = Read-Text $cmakePath
$cmake = Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.16 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.17 LANGUAGES CXX)' "CMake product version"
Write-Text $cmakePath $cmake

$issPath = Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss '#define ProductVersion "0.1.16"' '#define ProductVersion "0.1.17"' "installer product version"
$iss = Replace-LiteralOnce $iss 'VersionInfoVersion=0.1.16.0' 'VersionInfoVersion=0.1.17.0' "Windows file version"
Write-Text $issPath $iss

$guidePath = Join-Path $SourceRoot "packaging/사용안내.txt"
if (Test-Path $guidePath) {
    $guide = Read-Text $guidePath
    $guide = $guide.Replace("0.1.16", "0.1.17")
    $guide += $nl + "17. 프로그램 시작 시 '검색 패턴'과 '바꿀 내용'은 비어 있으면서 바로 입력할 수 있습니다. 입력한 임시 규칙은 미리보기에 반영되며 '규칙 추가'를 누르면 저장됩니다."
    Write-Text $guidePath $guide
}

$readmePath = Join-Path $SourceRoot "README.md"
if (Test-Path $readmePath) {
    $readme = Read-Text $readmePath
    $readme = $readme.Replace("0.1.16", "0.1.17")
    $readme += $nl + "## 0.1.17" + $nl + $nl +
      "- 프로그램 시작 시 검색 패턴과 바꿀 내용이 공란이면서 즉시 입력 가능합니다." + $nl +
      "- 저장된 규칙을 선택하지 않은 상태에서 입력한 내용도 임시 규칙으로 미리보기에 반영됩니다." + $nl +
      "- 규칙 추가를 누르면 입력한 임시 규칙을 저장된 규칙 목록에 추가합니다." + $nl
    Write-Text $readmePath $readme
}

$changelog = @'
RenameLite 0.1.17
- Start with empty, immediately editable "검색 패턴" and "바꿀 내용" fields even when no saved regex rule is selected.
- Treat input entered before selecting a saved rule as a transient scratch rule and include it in live preview and Apply.
- Save that scratch rule to the persistent rule list when the user presses "규칙 추가"; require a non-empty search pattern.
- Show scratch-specific guidance while typing and explain both save paths in the discard confirmation.
- Preserve all saved regex entries and the no-auto-selection startup behavior.
- Add Windows GUI smoke checks that verify both startup fields are empty, enabled and accept text input.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.17.txt") $changelog

Write-Output "Applied RenameLite 0.1.17: empty startup editor fields remain enabled and accept a transient rule."
