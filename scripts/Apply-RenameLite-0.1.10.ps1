param([Parameter(Mandatory=$true)][string]$SourceRoot)
$ErrorActionPreference = 'Stop'
$utf8 = [System.Text.UTF8Encoding]::new($false)
$nl = [Environment]::NewLine
function Read-Text([string]$Path) { [System.IO.File]::ReadAllText($Path) }
function Write-Text([string]$Path, [string]$Text) { [System.IO.File]::WriteAllText($Path, $Text, $utf8) }
function Replace-RegexOnce([string]$Text, [string]$Pattern, [string]$Replacement, [string]$Label) {
    $matches = [regex]::Matches($Text, $Pattern)
    if ($matches.Count -ne 1) { throw "$Label expected exactly one match, found $($matches.Count)." }
    $value = $Replacement
    $block = { param($m) return $value }.GetNewClosure()
    return ([regex]::new($Pattern)).Replace($Text, [System.Text.RegularExpressions.MatchEvaluator]$block, 1)
}
function Replace-LiteralOnce([string]$Text, [string]$Old, [string]$New, [string]$Label) {
    $count = ([regex]::Matches($Text, [regex]::Escape($Old))).Count
    if ($count -ne 1) { throw "$Label expected one literal block, found $count." }
    return $Text.Replace($Old, $New)
}

$winPath = Join-Path $SourceRoot "src/win/RenameLiteWin.cpp"
$win = Read-Text $winPath

# Remove the activation checkbox and its dirty-editor notification route.
$win = Replace-RegexOnce $win '(?m)^\s*g\.editorRule\.enabled = SendMessageW\(g\.enabled, BM_GETCHECK, 0, 0\) == BST_CHECKED;\r?\n' '' "remove activation checkbox from editor draft"
$win = Replace-RegexOnce $win '(?m)^\s*EnableWindow\(g\.enabled, has\);\r?\n' '' "remove activation checkbox enable state"
$setEnabledPattern = '(?m)^\s*SendMessageW\(g\.enabled, BM_SETCHECK,.*?\);\r?\n'
if ([regex]::Matches($win, $setEnabledPattern).Count -ne 2) { throw "Expected both activation checkbox state updates." }
$win = [regex]::Replace($win, $setEnabledPattern, '')
$win = Replace-RegexOnce $win '(?m)^\s*MoveWindow\(g\.enabled,.*?\);\r?\n' '' "remove activation checkbox layout"
$win = Replace-RegexOnce $win '(?m)^\s*g\.enabled = Control\(w, L"BUTTON", L"규칙 활성화".*?\);\r?\n' '' "remove activation checkbox creation"
$win = Replace-LiteralOnce $win ' || id == RL_ID_ENABLED' '' "remove activation checkbox dirty notification"
$win = Replace-RegexOnce $win '(?m)^\s*if \(!rule\.enabled\) prefix = L"\[끔\] ";\r?\n' '' "remove disabled prefix from inline editor"
$win = Replace-RegexOnce $win '(?m)^\s*if \(!rule\.enabled\) first = L"\[끔\] " \+ first;\r?\n' '' "remove disabled prefix from rule list"

# Old disabled custom rules become active. Remove the built-in disabled random-prefix
# example instead of unexpectedly activating a filename-changing sample.
$win = Replace-LiteralOnce $win '        rule.enabled = (flags & 4u) != 0;' @'
        const bool wasDisabled = (flags & 4u) == 0;
        rule.enabled = true;
        if (wasDisabled && rule.search == L"^" && rule.replace == L"$RANDOM4" &&
            rule.memo == L"파일명 앞에 무작위 4자리 숫자 추가") continue;
'@ "normalize persisted rule activation flag"
$win = Replace-LiteralOnce $win '    if (!legacy.empty()) g.ruleData = legacy.front().rules;' @'
    if (!legacy.empty()) {
        g.ruleData = legacy.front().rules;
        g.ruleData.erase(std::remove_if(g.ruleData.begin(), g.ruleData.end(),
            [](const RenameRule& rule) {
                return !rule.enabled && rule.search == L"^" && rule.replace == L"$RANDOM4" &&
                       rule.memo == L"파일명 앞에 무작위 4자리 숫자 추가";
            }), g.ruleData.end());
        for (auto& rule : g.ruleData) rule.enabled = true;
    }
'@ "normalize legacy saved rules"
$randomSamplePattern = '(?s)\s*const bool hasRandomPrefix = std::any_of\(g\.ruleData\.begin\(\),.*?g\.ruleData\.insert\(g\.ruleData\.begin\(\), std::move\(randomRule\)\);\s*\}'
$win = Replace-RegexOnce $win $randomSamplePattern '' "remove disabled random-prefix sample auto-insertion"

# Native ListView multi-selection enables Ctrl+left-click.
$win = Replace-LiteralOnce $win 'LVS_REPORT | LVS_SINGLESEL | LVS_SHOWSELALWAYS | WS_BORDER' 'LVS_REPORT | LVS_SHOWSELALWAYS | WS_BORDER' "enable selected-file multi-selection"

$deleteHelpers = @'
bool RemoveSelectedPreviewFiles() {
    if (!g.preview || g.files.empty()) return false;
    std::vector<int> selectedIndices;
    for (int item = ListView_GetNextItem(g.preview, -1, LVNI_SELECTED);
         item != -1; item = ListView_GetNextItem(g.preview, item, LVNI_SELECTED)) {
        if (item >= 0 && item < static_cast<int>(g.files.size()))
            selectedIndices.push_back(item);
    }
    if (selectedIndices.empty()) return false;

    const std::size_t removedCount = selectedIndices.size();
    for (auto it = selectedIndices.rbegin(); it != selectedIndices.rend(); ++it)
        g.files.erase(g.files.begin() + *it);

    RefreshPreview();
    Status(std::to_wstring(removedCount) + L"개 파일을 목록에서 제거했습니다. 남은 항목: " +
           std::to_wstring(g.files.size()));
    return true;
}
LRESULT CALLBACK PreviewListSubclassProc(HWND list, UINT message, WPARAM wp, LPARAM lp,
                                         UINT_PTR subclassId, DWORD_PTR referenceData) {
    if (message == WM_KEYDOWN && wp == VK_DELETE) {
        RemoveSelectedPreviewFiles();
        return 0;
    }
    if (message == WM_NCDESTROY)
        RemoveWindowSubclass(list, PreviewListSubclassProc, subclassId);
    return DefSubclassProc(list, message, wp, lp);
}
'@
$win = Replace-LiteralOnce $win 'void Layout(HWND w) {' ($deleteHelpers + $nl + 'void Layout(HWND w) {') "Delete-key list removal handler"
$stylePattern = 'ListView_SetExtendedListViewStyle\(g\.preview,\s*LVS_EX_FULLROWSELECT \| LVS_EX_DOUBLEBUFFER \| LVS_EX_LABELTIP \| LVS_EX_INFOTIP\);'
$styleReplacement = 'ListView_SetExtendedListViewStyle(g.preview,' + $nl +
    '        LVS_EX_FULLROWSELECT | LVS_EX_DOUBLEBUFFER | LVS_EX_LABELTIP | LVS_EX_INFOTIP);' + $nl +
    '    SetWindowSubclass(g.preview, PreviewListSubclassProc, 1, 0);'
$win = Replace-RegexOnce $win $stylePattern $styleReplacement "install preview Delete-key handler"
if ($win.Contains('L"규칙 활성화"') -or $win.Contains('g.editorRule.enabled = SendMessageW') -or
    $win.Contains('LVS_REPORT | LVS_SINGLESEL') -or
    !$win.Contains('SetWindowSubclass(g.preview, PreviewListSubclassProc, 1, 0);') -or
    !$win.Contains('message == WM_KEYDOWN && wp == VK_DELETE')) {
    throw "Rule-control removal or file-list multi-selection/Delete implementation is incomplete."
}
Write-Text $winPath $win

# Add explicit static regression checks.
$validatorPath = Join-Path $SourceRoot "tests/validate-package.py"
$validator = Read-Text $validatorPath
$validator = $validator.Replace('0.1.9', '0.1.10')
$extraChecks = @'
check('L"규칙 활성화"' not in win and 'g.enabled = Control' not in win and 'g.editorRule.enabled = SendMessageW' not in win and 'id == RL_ID_ENABLED' not in win,
      "rule activation control and its dirty-editor notification are removed")
check("rule.enabled = true;" in win and "wasDisabled && rule.search == L\"^\"" in win,
      "legacy custom rules are normalized active without auto-applying the old disabled random sample")
check("LVS_SINGLESEL" not in win and "LVS_REPORT | LVS_SHOWSELALWAYS" in win,
      "selected-file list supports Ctrl-based multi-selection")
check("PreviewListSubclassProc" in win and "message == WM_KEYDOWN && wp == VK_DELETE" in win and "RemoveSelectedPreviewFiles" in win,
      "Delete key removes selected paths from the pending list only")
'@
$validator = Replace-LiteralOnce $validator 'print("All RenameLite 0.1.10 source checks passed.")' ($extraChecks + $nl + 'print("All RenameLite 0.1.10 source checks passed.")') "add 0.1.10 regression checks"
Write-Text $validatorPath $validator

$cmakePath = Join-Path $SourceRoot "CMakeLists.txt"
$cmake = Read-Text $cmakePath
$cmake = Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.9 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.10 LANGUAGES CXX)' "CMake product version"
Write-Text $cmakePath $cmake

$issPath = Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss '#define ProductVersion "0.1.9"' '#define ProductVersion "0.1.10"' "installer product version"
Write-Text $issPath $iss

$guidePath = Join-Path $SourceRoot "packaging/사용안내.txt"
$guide = Read-Text $guidePath
$guide = $guide.Replace('0.1.9', '0.1.10')
$guide = $guide.Replace('6. 예시 규칙은 ^ 를 검색하고 $RANDOM4 를 바꿀 내용으로 사용하여 파일명 앞에 1000~9999 사이의 무작위 네 자리 숫자를 추가합니다. 기본 비활성 상태입니다.',
    '6. 모든 저장 규칙은 별도의 활성화 체크 없이 적용됩니다. 무작위 네 자리 숫자 추가는 검색 패턴 ^, 바꿀 내용 $RANDOM4 규칙을 직접 추가해 사용할 수 있습니다.')
$guide = $guide.Replace('2. 여러 파일을 선택한 뒤 우클릭 메뉴에서 Rename을 선택하면 하나의 RenameLite 창에 파일이 모입니다.',
    '2. 여러 파일을 선택한 뒤 우클릭 메뉴에서 Rename을 선택하면 하나의 RenameLite 창에 파일이 모입니다. 파일 목록은 Ctrl+마우스 왼쪽 클릭으로 여러 항목을 선택할 수 있고, Delete 키로 선택 항목을 목록에서 제거합니다. 실제 파일은 삭제되지 않습니다.')
Write-Text $guidePath $guide

$readmePath = Join-Path $SourceRoot "README.md"
if (Test-Path $readmePath) {
    $readme = Read-Text $readmePath
    $readme = $readme.Replace('0.1.9', '0.1.10').Replace('0.1.8', '0.1.10')
    $tick = [char]96
    $oldRandomDescription = '- 비활성 예시 규칙에 파일명 앞 무작위 4자리 번호 추가 기능(' + $tick + '^' + $tick + ' → ' + $tick + '$RANDOM4' + $tick + ')이 포함됩니다.'
    $readme = $readme.Replace($oldRandomDescription,
        '- 규칙 활성화 체크박스를 제거했으며 저장된 규칙은 항상 적용됩니다. $RANDOM4 토큰은 사용자가 직접 규칙으로 추가할 때 사용할 수 있습니다.')
    $readme += $nl + '## 0.1.10' + $nl + $nl +
        '- 규칙 활성화 체크박스를 제거하고, 체크 변경이 편집 미저장 상태를 만드는 원인을 제거했습니다.' + $nl +
        '- 기존 비활성 사용자 규칙은 활성화합니다. 기본 무작위 번호 예시 규칙은 자동 실행을 방지하기 위해 기본 목록에서 제거합니다.' + $nl +
        '- 파일 목록에서 Ctrl+왼쪽 클릭 다중 선택과 Delete 키 목록 제거를 지원합니다. 원본 파일은 삭제하지 않습니다.' + $nl
    Write-Text $readmePath $readme
}

$changelog = @'
RenameLite 0.1.10
- Remove the rule activation checkbox. Its BN_CLICKED notification previously called MarkEditorDirty and caused the unsaved-draft warning.
- Normalize old custom rules active. Remove the old disabled built-in random-prefix sample rather than unexpectedly activating it.
- Enable native Ctrl+left-click multi-selection in the selected-file ListView.
- Delete removes selected paths from the pending list only; it does not delete files from disk.
- Preserve confirmed 0.1.9 inline regex/memo editing, preview layout, installer and multi-file shell behavior.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.10.txt") $changelog
Write-Output "Applied RenameLite 0.1.10 rule, multi-select and Delete-key fixes."
