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
$win = Replace-RegexOnce $win '(?m)^\s*RL_ID_UNDO=114,\s*RL_ID_STATUS=119,\s*RL_ID_MEMO=120,\s*$' '    RL_ID_UNDO=114, RL_ID_STATUS=119, RL_ID_INLINE_EDIT=120,' "inline edit control ID"
$win = Replace-LiteralOnce $win '    HWND preview{}, memoEdit{}, status{};' '    HWND preview{}, status{}, inlineEdit{};' "remove detached memo handle"
$win = Replace-LiteralOnce $win '    bool editorDirty{};' ("    bool editorDirty{};" + $nl + "    int inlineEditIndex{-1};" + $nl + "    int inlineEditKind{};" + $nl + "    bool finishingInlineEdit{};") "inline edit state"
$win = Replace-RegexOnce $win '(?s)    std::wstring memo = ReadControlText\(g\.memoEdit\);.*?g\.editorRule\.memo = std::move\(memo\);\r?\n' '' "remove detached memo reader"
$win = Replace-LiteralOnce $win '    EnableWindow(g.memoEdit, has);' '' "remove detached memo enable"
$win = Replace-RegexOnce $win '(?s)        const std::wstring memo = L"-> " \+ g\.editorRule\.memo;\s*SetWindowTextW\(g\.memoEdit, memo\.c_str\(\)\);\s*' '' "remove detached memo display"
$win = Replace-LiteralOnce $win '        SetWindowTextW(g.memoEdit, L"-> ");' '' "remove detached memo reset"
$win = Replace-LiteralOnce $win '    MoveWindow(g.memoEdit, margin, top + 318, leftWidth, 32, TRUE);' '' "remove detached memo layout"
$win = Replace-LiteralOnce $win '    g.memoEdit = Control(w, L"EDIT", L"-> ", ES_AUTOHSCROLL | WS_BORDER, RL_ID_MEMO);' '' "remove detached memo control"
$win = Replace-RegexOnce $win '(?s)    if \(g\.memoEdit && g\.memoFont\)\s*SendMessageW\(g\.memoEdit, WM_SETFONT, reinterpret_cast<WPARAM>\(g\.memoFont\), TRUE\);\s*' '' "remove detached memo font binding"
$win = Replace-LiteralOnce $win 'const int leftButtonY = top + 372;' 'const int leftButtonY = top + 270;' "compact left controls"
$win = Replace-LiteralOnce $win 'MoveWindow(g.rules, margin, top, leftWidth, 310, TRUE);' 'MoveWindow(g.rules, margin, top, leftWidth, 260, TRUE);' "compact regex list"
$win = Replace-LiteralOnce $win 'const int previewTitleY = top + 426;' 'const int previewTitleY = std::max(350, H / 2 - 40);' "lower half preview position"
$win = Replace-LiteralOnce $win 'MoveWindow(GetDlgItem(w, 203), margin, previewTitleY, 360, 24, TRUE);' 'MoveWindow(GetDlgItem(w, 203), rightX, previewTitleY, 520, 24, TRUE);' "keep preview heading clear of left controls"
$win = Replace-LiteralOnce $win '(id == RL_ID_SEARCH || id == RL_ID_REPLACE || id == RL_ID_MEMO)' '(id == RL_ID_SEARCH || id == RL_ID_REPLACE)' "remove memo edit notifications"

$inlineFunctions = @'
constexpr UINT RL_WM_INLINE_EDIT_END = WM_APP + 17;
LRESULT CALLBACK InlineEditSubclassProc(HWND edit, UINT message, WPARAM wp, LPARAM lp, UINT_PTR subclassId, DWORD_PTR referenceData) {
    if (message == WM_KEYDOWN && (wp == VK_RETURN || wp == VK_ESCAPE)) {
        PostMessageW(g.window, RL_WM_INLINE_EDIT_END, wp == VK_RETURN ? TRUE : FALSE, 0);
        return 0;
    }
    if (message == WM_NCDESTROY) RemoveWindowSubclass(edit, InlineEditSubclassProc, subclassId);
    return DefSubclassProc(edit, message, wp, lp);
}
void FinishInlineRuleEdit(bool commit) {
    if (!g.inlineEdit || g.finishingInlineEdit) return;
    g.finishingInlineEdit = true;
    HWND edit = g.inlineEdit;
    const int index = g.inlineEditIndex;
    const int kind = g.inlineEditKind;
    const std::wstring value = commit ? ReadControlText(edit) : std::wstring{};
    g.inlineEdit = nullptr;
    g.inlineEditIndex = -1;
    g.inlineEditKind = 0;
    const bool valid = index >= 0 && index < static_cast<int>(g.ruleData.size());
    if (commit && valid) {
        if (kind == 1) g.ruleData[index].search = value;
        else if (kind == 2) g.ruleData[index].memo = value;
        SaveRuleList();
    }
    DestroyWindow(edit);
    g.finishingInlineEdit = false;
    if (commit && valid) {
        g.selectedRule = index;
        FillRules();
        ShowRule();
        RefreshPreview();
        Status(kind == 1 ? L"검색 패턴을 목록에서 바로 수정하고 저장했습니다." : L"메모를 목록에서 바로 수정하고 저장했습니다.");
    } else {
        FillRules();
        InvalidateRect(g.rules, nullptr, TRUE);
        Status(L"목록 편집을 취소했습니다.");
    }
}
void BeginInlineRuleEdit() {
    if (g.selectedRule < 0 || g.selectedRule >= static_cast<int>(g.ruleData.size())) return;
    if (g.inlineEdit) FinishInlineRuleEdit(true);
    const int index = g.selectedRule;
    RECT item{};
    if (SendMessageW(g.rules, LB_GETITEMRECT, index, reinterpret_cast<LPARAM>(&item)) == LB_ERR) return;
    POINT cursor{};
    GetCursorPos(&cursor);
    ScreenToClient(g.rules, &cursor);
    const int kind = cursor.y < item.top + 25 ? 1 : 2;
    const auto& rule = g.ruleData[index];
    std::wstring prefix;
    std::wstring value;
    HFONT editFont = nullptr;
    int lineTop = 0;
    if (kind == 1) {
        if (!rule.enabled) prefix = L"[끔] ";
        prefix += rule.useRegex ? L"정규식: " : L"문자열: ";
        value = rule.search;
        editFont = g.fontBold ? g.fontBold : g.font;
        lineTop = item.top + 4;
    } else {
        prefix = L"-> ";
        value = rule.memo;
        editFont = g.memoFont ? g.memoFont : g.font;
        lineTop = item.top + 27;
    }
    HDC dc = GetDC(g.rules);
    SIZE prefixSize{};
    HGDIOBJ oldFont = editFont ? SelectObject(dc, editFont) : nullptr;
    GetTextExtentPoint32W(dc, prefix.c_str(), static_cast<int>(prefix.size()), &prefixSize);
    if (oldFont) SelectObject(dc, oldFont);
    ReleaseDC(g.rules, dc);
    RECT overlay{item.left + 9 + prefixSize.cx, lineTop, item.right - 7, lineTop + 22};
    POINT upperLeft{overlay.left, overlay.top};
    POINT lowerRight{overlay.right, overlay.bottom};
    ClientToScreen(g.rules, &upperLeft);
    ClientToScreen(g.rules, &lowerRight);
    ScreenToClient(g.window, &upperLeft);
    ScreenToClient(g.window, &lowerRight);
    HWND edit = CreateWindowExW(WS_EX_CLIENTEDGE, L"EDIT", value.c_str(), WS_CHILD | WS_VISIBLE | WS_TABSTOP | ES_AUTOHSCROLL,
        upperLeft.x, upperLeft.y, std::max(80, static_cast<int>(lowerRight.x - upperLeft.x)), std::max(20, static_cast<int>(lowerRight.y - upperLeft.y)),
        g.window, reinterpret_cast<HMENU>(static_cast<INT_PTR>(RL_ID_INLINE_EDIT)), GetModuleHandleW(nullptr), nullptr);
    if (!edit) { Status(L"목록 안에 편집 칸을 만들지 못했습니다."); return; }
    g.inlineEdit = edit;
    g.inlineEditIndex = index;
    g.inlineEditKind = kind;
    if (editFont) SendMessageW(edit, WM_SETFONT, reinterpret_cast<WPARAM>(editFont), TRUE);
    SetWindowSubclass(edit, InlineEditSubclassProc, 1, 0);
    SendMessageW(edit, EM_SETSEL, 0, -1);
    SetFocus(edit);
    Status(kind == 1 ? L"검색 패턴 직접 편집 중 — Enter 저장 / Esc 취소" : L"-> 메모 직접 편집 중 — Enter 저장 / Esc 취소");
}
'@
$win = Replace-LiteralOnce $win 'void Layout(HWND w) {' ($inlineFunctions + $nl + 'void Layout(HWND w) {') "inline row editing helpers"
$win = Replace-LiteralOnce $win @'
    if (id == RL_ID_RULES && code == LBN_DBLCLK) {
        SaveCurrentRuleDraft();
        return 0;
    }
'@ @'
    if (id == RL_ID_RULES && code == LBN_DBLCLK) {
        if (g.editorDirty) SaveCurrentRuleDraft();
        BeginInlineRuleEdit();
        return 0;
    }
'@ "double click opens the row editor"
$win = Replace-LiteralOnce $win 'case WM_COMMAND: {' @'
case RL_WM_INLINE_EDIT_END:
    FinishInlineRuleEdit(wp != FALSE);
    return 0;
case WM_COMMAND: {
'@ "inline editor Enter and Escape handler"
$win = Replace-LiteralOnce $win @'
    const int id = LOWORD(wp);
    const int code = HIWORD(wp);
'@ @'
    const int id = LOWORD(wp);
    const int code = HIWORD(wp);
    if (id == RL_ID_INLINE_EDIT && code == EN_KILLFOCUS) {
        if (g.inlineEdit && reinterpret_cast<HWND>(lp) == g.inlineEdit) FinishInlineRuleEdit(true);
        return 0;
    }
'@ "inline editor saves when focus moves away"
if ($win.Contains('g.memoEdit') -or $win.Contains('RL_ID_MEMO')) { throw "Detached memo editor remains in source." }
if (!$win.Contains('BeginInlineRuleEdit') -or !$win.Contains('SetWindowSubclass') -or !$win.Contains('FinishInlineRuleEdit') -or !$win.Contains('RL_ID_INLINE_EDIT')) { throw "In-place list editing code is incomplete." }
Write-Text $winPath $win

$issPath = Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss '#define ProductVersion "0.1.8"' '#define ProductVersion "0.1.9"' "installer version"
$oldCommand = 'ValueData: """{app}\RenameLite.exe"" %*";'
if (([regex]::Matches($iss,[regex]::Escape($oldCommand))).Count -ne 2) { throw "Expected both file and directory shell commands to be fixed." }
$iss = $iss.Replace($oldCommand, 'ValueData: """{app}\RenameLite.exe"" ""%1"" %*";')
Write-Text $issPath $iss

$cmakePath = Join-Path $SourceRoot "CMakeLists.txt"
$cmake = Read-Text $cmakePath
$cmake = Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.8 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.9 LANGUAGES CXX)' "CMake version"
Write-Text $cmakePath $cmake

$validatorPath = Join-Path $SourceRoot "tests/validate-package.py"
$validator = Read-Text $validatorPath
$validator = $validator.Replace('0.1.8', '0.1.9')
$validationAdd = @'
check("BeginInlineRuleEdit" in win and "SetWindowSubclass" in win and "FinishInlineRuleEdit" in win and "RL_ID_INLINE_EDIT" in win and "g.memoEdit" not in win and "RL_ID_MEMO" not in win,
      "regex pattern and arrow memo edit directly inside list rows without a detached memo field")
check('ValueData: """{app}\RenameLite.exe"" ""%1"" %*";' in installer,
      "file and directory shell commands pass the first item plus multi-selection")
check("const int previewTitleY = std::max(350, H / 2 - 40);" in win,
      "selected file list starts at the lower half of the window")
'@
$validator = Replace-LiteralOnce $validator 'print("All RenameLite 0.1.9 source checks passed.")' ($validationAdd + $nl + 'print("All RenameLite 0.1.9 source checks passed.")') "add 0.1.9 regression checks"
Write-Text $validatorPath $validator

$guidePath = Join-Path $SourceRoot "packaging/사용안내.txt"
$guide = Read-Text $guidePath
$guide = $guide.Replace('0.1.8', '0.1.9')
$guide = $guide.Replace('3. 정규식 목록을 한 번 클릭하면 검색 패턴과 바꿀 내용이 편집란에 불러와집니다.',
    '3. 정규식 목록 항목을 더블클릭하면 클릭한 줄이 목록 안에서 바로 편집됩니다. 윗줄은 검색 패턴, 아랫줄은 -> 뒤의 메모입니다.')
$guide = $guide.Replace('4. 검색 패턴, 바꿀 내용, 메모를 수정한 뒤 해당 정규식 목록 항목을 더블클릭해야 저장됩니다. 선택을 바꾸면 저장하지 않은 편집은 폐기됩니다.',
    '4. 목록 안에서 직접 편집한 내용은 Enter 또는 다른 컨트롤을 클릭하면 저장되고, Esc를 누르면 취소됩니다. 오른쪽의 바꿀 내용과 옵션은 기존처럼 사용할 수 있습니다.')
$guide = $guide.Replace('7. 창을 닫으면 마지막 창 크기와 위치가 저장되어 다음 실행 때 복원됩니다.',
    '7. 선택 파일 목록은 창 하단의 약 절반 영역을 차지하도록 배치됩니다. 창을 닫으면 마지막 창 크기와 위치가 저장되어 다음 실행 때 복원됩니다.')
Write-Text $guidePath $guide

$readmePath = Join-Path $SourceRoot "README.md"
if (Test-Path $readmePath) {
    $readme = Read-Text $readmePath
    $readme = $readme.Replace('0.1.8', '0.1.9')
    $readme = $readme.Replace('- 정규식 목록은 검색 패턴·바꿀 내용 편집란과 독립적으로 저장됩니다. 편집 내용은 선택된 정규식 항목을 더블클릭해야 저장됩니다.',
        '- 정규식 목록의 검색 패턴과 -> 메모는 해당 줄을 더블클릭해 목록 안에서 바로 편집할 수 있습니다. Enter 또는 포커스 이동으로 저장하고 Esc로 취소합니다.')
    $readme = $readme.Replace('- 여러 파일을 한꺼번에 선택해 실행해도 단일 RenameLite 창에 파일 목록이 합쳐집니다.',
        '- 파일·폴더 우클릭 명령은 첫 경로(%1)와 전체 선택(%*)을 함께 전달하고, 경로 중복을 제거해 단일 RenameLite 창에 합칩니다.')
    Write-Text $readmePath $readme
}
$changelog = @'
RenameLite 0.1.9
- Explorer context-menu command passes both the first selected path (%1) and all selected paths (%*).
- Remove the detached memo edit box below the regex list.
- Double-click the first line in a regex row to edit the search pattern in place; double-click the -> line to edit the memo in place.
- Enter or focus loss saves the inline change; Escape cancels it.
- Keep the right-side replacement and rule-option controls.
- Position the selected-file preview list to occupy approximately the lower half of the minimum-size window.
- Preserve the other confirmed RenameLite 0.1.8 behaviors.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.9.txt") $changelog
Write-Output "Applied RenameLite 0.1.9 source fixes."
