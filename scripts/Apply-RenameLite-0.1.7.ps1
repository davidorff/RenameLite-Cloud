param([Parameter(Mandatory=$true)][string]$SourceRoot)
$ErrorActionPreference = 'Stop'
$utf8 = [System.Text.UTF8Encoding]::new($false)
$nl = [Environment]::NewLine

function Read-Text([string]$Path) { [System.IO.File]::ReadAllText($Path) }
function Write-Text([string]$Path, [string]$Text) { [System.IO.File]::WriteAllText($Path, $Text, $utf8) }
function Replace-RegexOnce([string]$Text, [string]$Pattern, [string]$Replacement, [string]$Label) {
    $matches = [regex]::Matches($Text, $Pattern)
    if ($matches.Count -ne 1) { throw "$Label patch expected exactly one match, found $($matches.Count)." }
    $replacementValue = $Replacement
    $replaceBlock = { param($m) return $replacementValue }.GetNewClosure()
    $evaluator = [System.Text.RegularExpressions.MatchEvaluator]$replaceBlock
    $regex = [regex]::new($Pattern)
    return $regex.Replace($Text, $evaluator, 1)
}
function Replace-LiteralOnce([string]$Text, [string]$Old, [string]$New, [string]$Label) {
    $count = ([regex]::Matches($Text, [regex]::Escape($Old))).Count
    if ($count -ne 1) { throw "$Label patch expected one literal block, found $count." }
    return $Text.Replace($Old, $New)
}
function Insert-AfterRegexOnce([string]$Text, [string]$Pattern, [string]$Insertion, [string]$Label) {
    $matches = [regex]::Matches($Text, $Pattern)
    if ($matches.Count -ne 1) { throw "$Label patch expected one anchor, found $($matches.Count)." }
    $insertionValue = $Insertion
    $insertBlock = { param($m) return $m.Value + $nl + $insertionValue }.GetNewClosure()
    $evaluator = [System.Text.RegularExpressions.MatchEvaluator]$insertBlock
    $regex = [regex]::new($Pattern)
    return $regex.Replace($Text, $evaluator, 1)
}

$winPath = Join-Path $SourceRoot "src/win/RenameLiteWin.cpp"
$corePath = Join-Path $SourceRoot "src/core/RenameEngine.cpp"
$headerPath = Join-Path $SourceRoot "src/core/RenameEngine.h"
$testsPath = Join-Path $SourceRoot "tests/CoreTests.cpp"
$cmakePath = Join-Path $SourceRoot "CMakeLists.txt"
$buildPath = Join-Path $SourceRoot "packaging/Build-Windows.ps1"

$header = Read-Text $headerPath
$header = Replace-RegexOnce $header '(?m)^\s*bool enabled\{true\};$' ("    bool enabled{true};" + $nl + "    std::wstring memo;") "rule memo member"
Write-Text $headerPath $header

$core = Read-Text $corePath
$core = Replace-LiteralOnce $core "#include <regex>" ("#include <regex>" + $nl + "#include <random>") "random include"
$randomHelper = @'
std::wstring ExpandReplacementTokens(const std::wstring& replacement) {
    constexpr wchar_t token[] = L"$RANDOM4";
    std::wstring expanded;
    expanded.reserve(replacement.size() + 4);
    static thread_local std::mt19937 generator(std::random_device{}());
    std::uniform_int_distribution<unsigned> distribution(1000, 9999);
    std::size_t position = 0;
    while (position < replacement.size()) {
        const auto found = replacement.find(token, position);
        if (found == std::wstring::npos) {
            expanded.append(replacement, position, std::wstring::npos);
            break;
        }
        expanded.append(replacement, position, found - position);
        std::wstring digits = std::to_wstring(distribution(generator));
        if (digits.size() < 4) digits.insert(0, 4 - digits.size(), L'0');
        expanded += digits;
        position = found + 8;
    }
    return expanded;
}

'@
$core = Replace-LiteralOnce $core "std::wstring MakeExplanation(const RenameRule& rule, std::size_t count) {" ($randomHelper + "std::wstring MakeExplanation(const RenameRule& rule, std::size_t count) {") "random replacement helper"
$core = Replace-LiteralOnce $core "step.output = std::regex_replace(working, expression, rule.replace);" "step.output = std::regex_replace(working, expression, ExpandReplacementTokens(rule.replace));" "random replacement application"
Write-Text $corePath $core

$tests = Read-Text $testsPath
$tests = Replace-LiteralOnce $tests "#include <iostream>" ("#include <iostream>" + $nl + "#include <regex>" + $nl + "#include <filesystem>") "random test includes"
$randomTest = @'
    {
        std::vector<RenameRule> rules{{L"^", L"$RANDOM4", true, true, true}};
        auto p = PreviewRename(L"C:/Music/track.mp3", rules);
        Check(std::regex_match(std::filesystem::path(p.proposedPath).filename().wstring(),
              std::wregex(L"^[0-9]{4}track\\.mp3$")),
              "four-digit random prefix token");
    }
'@
$tests = Replace-LiteralOnce $tests '    std::cout << "All ' ($randomTest + '    std::cout << "All ') "random prefix unit test"
Write-Text $testsPath $tests

$win = Read-Text $winPath
$win = Replace-LiteralOnce $win "    RL_ID_UNDO=114, RL_ID_HISTORY=115, RL_ID_LIMIT=116, RL_ID_SAVE_LIMIT=117," "    RL_ID_UNDO=114, RL_ID_STATUS=119, RL_ID_MEMO=120," "control IDs"
$win = Replace-LiteralOnce $win "    RL_ID_HELP=118, RL_ID_STATUS=119" "" "remove help control ID"
$win = Replace-LiteralOnce $win "    HWND preview{}, trace{}, history{}, limit{}, status{};" "    HWND preview{}, memoEdit{}, status{};" "App handles"
$win = Replace-LiteralOnce $win "    HFONT font{}, fontBold{}, fontTitle{};" "    HFONT font{}, fontBold{}, fontTitle{}, memoFont{};" "App fonts"
$win = Replace-LiteralOnce $win "    int selectedRule{-1};" ("    int selectedRule{-1};" + $nl + "    RenameRule editorRule{};" + $nl + "    bool editorDirty{};") "draft state"

$dataPathFunction = @'
std::wstring DataFilePath() {
    wchar_t localAppData[32768]{};
    const DWORD localLength = GetEnvironmentVariableW(L"LOCALAPPDATA", localAppData, 32768);
    if (localLength > 0 && localLength < 32768) {
        std::wstring directory(localAppData, localLength);
        directory += L"\\Rename";
        CreateDirectoryW(directory.c_str(), nullptr);
        const std::wstring destination = directory + L"\\Rename.dat";
        if (GetFileAttributesW(destination.c_str()) == INVALID_FILE_ATTRIBUTES) {
            std::vector<wchar_t> module(32768, L'\0');
            const DWORD n = GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
            if (n > 0 && n < module.size()) {
                std::wstring legacy(module.data(), n);
                const auto slash = legacy.find_last_of(L"\\/");
                if (slash != std::wstring::npos) {
                    legacy.resize(slash + 1);
                    legacy += L"RenameLite.portable.dat";
                    if (GetFileAttributesW(legacy.c_str()) != INVALID_FILE_ATTRIBUTES)
                        CopyFileW(legacy.c_str(), destination.c_str(), FALSE);
                }
            }
        }
        return destination;
    }
    std::vector<wchar_t> module(32768, L'\0');
    const DWORD n = GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
    if (!n || n >= module.size()) return L"RenameLite.portable.dat";
    std::wstring path(module.data(), n);
    const auto slash = path.find_last_of(L"\\/");
    if (slash != std::wstring::npos) path.resize(slash + 1);
    return path + L"RenameLite.portable.dat";
}
'@
$win = Replace-RegexOnce $win '(?m)std::wstring DataFilePath\(\) \{[\s\S]*?^\}' $dataPathFunction "LocalAppData data path"

$rulePersistence = @'
std::vector<BYTE> SerializeRuleList(const std::vector<RenameRule>& rules) {
    std::vector<BYTE> bytes;
    Put32(bytes, 0x524C5232);
    Put32(bytes, static_cast<std::uint32_t>(rules.size()));
    for (const auto& rule : rules) {
        PutString(bytes, rule.search);
        PutString(bytes, rule.replace);
        PutString(bytes, rule.memo);
        Put32(bytes, (rule.useRegex ? 1u : 0u) |
                     (rule.caseSensitive ? 2u : 0u) |
                     (rule.enabled ? 4u : 0u));
    }
    return bytes;
}
bool DeserializeRuleList(const std::vector<BYTE>& bytes, std::vector<RenameRule>& rules) {
    Reader reader{bytes};
    std::uint32_t magic = 0, count = 0;
    if (!reader.Get32(magic) || magic != 0x524C5232 ||
        !reader.Get32(count) || count > 1000) return false;
    std::vector<RenameRule> loaded;
    loaded.reserve(count);
    for (std::uint32_t i = 0; i < count; ++i) {
        RenameRule rule;
        std::uint32_t flags = 0;
        if (!reader.GetString(rule.search) ||
            !reader.GetString(rule.replace) ||
            !reader.GetString(rule.memo) ||
            !reader.Get32(flags)) return false;
        rule.useRegex = (flags & 1u) != 0;
        rule.caseSensitive = (flags & 2u) != 0;
        rule.enabled = (flags & 4u) != 0;
        loaded.push_back(std::move(rule));
    }
    if (reader.p != bytes.size()) return false;
    rules = std::move(loaded);
    return true;
}
void SaveRuleList() {
    SetRegBinary(L"RegexRules", SerializeRuleList(g.ruleData));
}
void LoadRuleList() {
    const auto saved = GetRegBinary(L"RegexRules");
    if (!saved.empty() && DeserializeRuleList(saved, g.ruleData)) return;
    const auto legacy = LoadHistory();
    if (!legacy.empty()) g.ruleData = legacy.front().rules;
    const bool hasRandomPrefix = std::any_of(g.ruleData.begin(), g.ruleData.end(),
        [](const RenameRule& rule) { return rule.search == L"^" && rule.replace == L"$RANDOM4"; });
    if (!hasRandomPrefix) {
        RenameRule randomRule{L"^", L"$RANDOM4", true, true, false};
        randomRule.memo = L"파일명 앞에 무작위 4자리 숫자 추가";
        g.ruleData.insert(g.ruleData.begin(), std::move(randomRule));
    }
    SaveRuleList();
}

'@
$win = Insert-AfterRegexOnce $win '(?m)^std::vector<MovePair> LoadUndo\(\)\{[^\r\n]*\}$' $rulePersistence "saved regex persistence"

$editorFunctions = @'
void FillRules() {
    SendMessageW(g.rules, LB_RESETCONTENT, 0, 0);
    for (std::size_t i = 0; i < g.ruleData.size(); ++i)
        SendMessageW(g.rules, LB_ADDSTRING, 0, reinterpret_cast<LPARAM>(L" "));
    if (g.selectedRule >= 0 && g.selectedRule < static_cast<int>(g.ruleData.size()))
        SendMessageW(g.rules, LB_SETCURSEL, g.selectedRule, 0);
}
std::wstring ReadControlText(HWND control) {
    const int length = GetWindowTextLengthW(control);
    std::wstring value(static_cast<std::size_t>(length) + 1, L'\0');
    GetWindowTextW(control, value.data(), length + 1);
    value.resize(static_cast<std::size_t>(length));
    return value;
}
void ReadEditorDraft() {
    if (g.selectedRule < 0 || g.selectedRule >= static_cast<int>(g.ruleData.size())) return;
    g.editorRule.search = ReadControlText(g.search);
    g.editorRule.replace = ReadControlText(g.replace);
    std::wstring memo = ReadControlText(g.memoEdit);
    if (memo.rfind(L"->", 0) == 0) {
        memo.erase(0, 2);
        if (!memo.empty() && memo.front() == L' ') memo.erase(0, 1);
    }
    g.editorRule.memo = std::move(memo);
    g.editorRule.useRegex = SendMessageW(g.regex, BM_GETCHECK, 0, 0) == BST_CHECKED;
    g.editorRule.caseSensitive = SendMessageW(g.caseSensitive, BM_GETCHECK, 0, 0) == BST_CHECKED;
    g.editorRule.enabled = SendMessageW(g.enabled, BM_GETCHECK, 0, 0) == BST_CHECKED;
    g.editorDirty = true;
}
void MarkEditorDirty() {
    if (g.updating || g.selectedRule < 0 ||
        g.selectedRule >= static_cast<int>(g.ruleData.size())) return;
    ReadEditorDraft();
    RefreshPreview();
    Status(L"수정 중 — 저장하려면 왼쪽 정규식 항목을 더블클릭하세요.");
}
void ShowRule() {
    g.updating = true;
    const bool has = g.selectedRule >= 0 &&
                     g.selectedRule < static_cast<int>(g.ruleData.size());
    EnableWindow(g.search, has);
    EnableWindow(g.replace, has);
    EnableWindow(g.regex, has);
    EnableWindow(g.caseSensitive, has);
    EnableWindow(g.enabled, has);
    EnableWindow(g.memoEdit, has);
    if (has) {
        g.editorRule = g.ruleData[g.selectedRule];
        SetWindowTextW(g.search, g.editorRule.search.c_str());
        SetWindowTextW(g.replace, g.editorRule.replace.c_str());
        const std::wstring memo = L"-> " + g.editorRule.memo;
        SetWindowTextW(g.memoEdit, memo.c_str());
        SendMessageW(g.regex, BM_SETCHECK, g.editorRule.useRegex ? BST_CHECKED : BST_UNCHECKED, 0);
        SendMessageW(g.caseSensitive, BM_SETCHECK, g.editorRule.caseSensitive ? BST_CHECKED : BST_UNCHECKED, 0);
        SendMessageW(g.enabled, BM_SETCHECK, g.editorRule.enabled ? BST_CHECKED : BST_UNCHECKED, 0);
    } else {
        g.editorRule = RenameRule{};
        SetWindowTextW(g.search, L"");
        SetWindowTextW(g.replace, L"");
        SetWindowTextW(g.memoEdit, L"-> ");
        SendMessageW(g.regex, BM_SETCHECK, BST_CHECKED, 0);
        SendMessageW(g.caseSensitive, BM_SETCHECK, BST_UNCHECKED, 0);
        SendMessageW(g.enabled, BM_SETCHECK, BST_UNCHECKED, 0);
    }
    g.editorDirty = false;
    g.updating = false;
}
bool ConfirmDiscardDraft() {
    if (!g.editorDirty) return true;
    return MessageBoxW(g.window,
        L"저장하지 않은 수정사항이 있습니다. 저장하지 않고 폐기할까요? 저장은 정규식 항목을 더블클릭해야 합니다.",
        L"Rename", MB_YESNO | MB_ICONWARNING) == IDYES;
}
std::vector<RenameRule> RulesForPreview() {
    auto rules = g.ruleData;
    if (g.selectedRule >= 0 && g.selectedRule < static_cast<int>(rules.size()))
        rules[g.selectedRule] = g.editorRule;
    return rules;
}
void SaveCurrentRuleDraft() {
    if (g.selectedRule < 0 || g.selectedRule >= static_cast<int>(g.ruleData.size())) return;
    ReadEditorDraft();
    g.ruleData[g.selectedRule] = g.editorRule;
    SaveRuleList();
    g.editorDirty = false;
    FillRules();
    ShowRule();
    RefreshPreview();
    Status(L"정규식과 메모를 저장했습니다.");
}
'@
$win = Replace-RegexOnce $win '(?m)void FillRules\(\)\s*\{[\s\S]*?^\}\s*void ShowRule\(\)\{[^\r\n]*\}\s*void TraceSelection\(int index\)\s*\{[\s\S]*?^\}' $editorFunctions "saved rule editor functions"

$previewFunctions = @'
void RenderPreview() {
    if (!g.preview) return;
    ListView_DeleteAllItems(g.preview);
    for (std::size_t i = 0; i < g.previews.size(); ++i) {
        auto& preview = g.previews[i];
        LVITEMW item{};
        item.mask = LVIF_TEXT;
        item.iItem = static_cast<int>(i);
        auto originalName = fs::path(preview.originalPath).filename().wstring();
        item.pszText = originalName.data();
        ListView_InsertItem(g.preview, &item);
        auto newName = fs::path(preview.proposedPath).filename().wstring();
        ListView_SetItemText(g.preview, static_cast<int>(i), 1, newName.data());
        std::wstring state = !preview.error.empty() ? L"오류" :
            (g.previewApplied ? L"변경 완료" : (preview.changed ? L"변경 예정" : L"변경 없음"));
        ListView_SetItemText(g.preview, static_cast<int>(i), 2, state.data());
    }
    if (!g.previews.empty())
        ListView_SetItemState(g.preview, 0, LVIS_SELECTED | LVIS_FOCUSED,
                              LVIS_SELECTED | LVIS_FOCUSED);
    Status(g.previewApplied ? L"일괄 이름 변경 완료" :
           std::to_wstring(g.files.size()) + L"개 항목 · 미리보기 갱신됨");
}
void RefreshPreview() {
    g.previewApplied = false;
    g.previews.clear();
    const auto rules = RulesForPreview();
    for (auto& file : g.files)
        g.previews.push_back(renamelite::PreviewRename(file.wstring(), rules, g.includeExtension));
    RenderPreview();
}
'@
$win = Replace-RegexOnce $win '(?m)void RenderPreview\(\) \{[\s\S]*?^\}\s*void RefreshPreview\(\) \{[\s\S]*?^\}' $previewFunctions "preview without trace panel"
$win = Replace-RegexOnce $win 'void RefreshHistoryCombo\(\)\{[^\r\n]*\}\s*void LoadHistoryIndex\(int index\)\{[^\r\n]*\}\s*' "" "remove recent recipe UI"
$win = $win.Replace("SaveHistoryEntry();RefreshHistoryCombo();", "")

$layout = @'
void Layout(HWND w) {
    RECT client{};
    GetClientRect(w, &client);
    const int W = client.right;
    const int H = client.bottom;
    const int margin = 24;
    const int top = 68;
    const int leftWidth = 360;
    const int leftButtonY = top + 372;
    const int rightX = margin + leftWidth + 24;
    const int rightWidth = std::max(440, W - rightX - margin);
    const int labelWidth = 104;

    MoveWindow(g.title, margin, 14, 300, 34, TRUE);
    MoveWindow(GetDlgItem(w, RL_ID_APPLY), W - 224, 14, 96, 34, TRUE);
    MoveWindow(GetDlgItem(w, RL_ID_UNDO), W - 118, 14, 100, 34, TRUE);
    MoveWindow(g.rules, margin, top, leftWidth, 310, TRUE);
    MoveWindow(g.memoEdit, margin, top + 318, leftWidth, 32, TRUE);
    MoveWindow(GetDlgItem(w, RL_ID_ADD), margin, leftButtonY, 92, 34, TRUE);
    MoveWindow(GetDlgItem(w, RL_ID_REMOVE), margin + 98, leftButtonY, 64, 34, TRUE);
    MoveWindow(GetDlgItem(w, RL_ID_UP), margin + 168, leftButtonY, 58, 34, TRUE);
    MoveWindow(GetDlgItem(w, RL_ID_DOWN), margin + 232, leftButtonY, 58, 34, TRUE);

    int y = top;
    MoveWindow(GetDlgItem(w, 200), rightX, y + 4, labelWidth, 26, TRUE);
    MoveWindow(g.search, rightX + labelWidth, y, rightWidth - labelWidth, 36, TRUE);
    y += 54;
    MoveWindow(GetDlgItem(w, 201), rightX, y + 4, labelWidth, 26, TRUE);
    MoveWindow(g.replace, rightX + labelWidth, y, rightWidth - labelWidth, 36, TRUE);
    y += 58;
    MoveWindow(g.regex, rightX, y, 118, 30, TRUE);
    MoveWindow(g.caseSensitive, rightX + 128, y, 144, 30, TRUE);
    MoveWindow(g.includeExt, rightX + 282, y, 154, 30, TRUE);
    MoveWindow(g.enabled, rightX + 446, y, 118, 30, TRUE);

    const int previewTitleY = top + 426;
    const int previewY = previewTitleY + 28;
    const int previewHeight = std::max(180, H - previewY - 34);
    MoveWindow(GetDlgItem(w, 203), margin, previewTitleY, 360, 24, TRUE);
    MoveWindow(g.preview, margin, previewY, W - 2 * margin, previewHeight, TRUE);
    MoveWindow(g.status, margin, H - 26, W - 2 * margin, 22, TRUE);
    AutoSizePreviewColumns();
}
'@
$win = Replace-RegexOnce $win '(?m)void Layout\(HWND w\) \{[\s\S]*?^\}' $layout "main window layout"

$windowPlacement = @'
void StoreDwordValue(const wchar_t* name, DWORD value) {
    std::vector<BYTE> bytes(sizeof(value));
    std::memcpy(bytes.data(), &value, sizeof(value));
    LoadStore();
    g_store[name] = std::move(bytes);
}
void SaveWindowPlacement(HWND window) {
    if (!window || IsIconic(window)) return;
    RECT rect{};
    const bool maximized = IsZoomed(window) != FALSE;
    if (maximized) {
        WINDOWPLACEMENT placement{sizeof(placement)};
        if (!GetWindowPlacement(window, &placement)) return;
        rect = placement.rcNormalPosition;
    } else if (!GetWindowRect(window, &rect)) {
        return;
    }
    if (rect.right - rect.left < 300 || rect.bottom - rect.top < 300) return;
    StoreDwordValue(L"WindowX", static_cast<DWORD>(rect.left));
    StoreDwordValue(L"WindowY", static_cast<DWORD>(rect.top));
    StoreDwordValue(L"WindowWidth", static_cast<DWORD>(rect.right - rect.left));
    StoreDwordValue(L"WindowHeight", static_cast<DWORD>(rect.bottom - rect.top));
    StoreDwordValue(L"WindowMaximized", maximized ? 1u : 0u);
    SaveStore();
}
RECT InitialWindowRect(bool& maximized) {
    maximized = GetRegDword(L"WindowMaximized", 0) != 0;
    const DWORD missing = 0x80000000u;
    LONG x = static_cast<LONG>(GetRegDword(L"WindowX", missing));
    LONG y = static_cast<LONG>(GetRegDword(L"WindowY", missing));
    LONG width = static_cast<LONG>(GetRegDword(L"WindowWidth", 1340));
    LONG height = static_cast<LONG>(GetRegDword(L"WindowHeight", 1100));
    if (static_cast<DWORD>(x) == missing || static_cast<DWORD>(y) == missing) {
        x = 100; y = 100; width = 1340; height = 1100;
    }
    width = std::max<LONG>(1120, width);
    height = std::max<LONG>(820, height);
    HMONITOR monitor = MonitorFromPoint(POINT{x, y}, MONITOR_DEFAULTTOPRIMARY);
    MONITORINFO info{sizeof(info)};
    if (monitor && GetMonitorInfoW(monitor, &info)) {
        const LONG workWidth = info.rcWork.right - info.rcWork.left;
        const LONG workHeight = info.rcWork.bottom - info.rcWork.top;
        width = std::min(width, workWidth);
        height = std::min(height, workHeight);
        x = std::clamp(x, info.rcWork.left, info.rcWork.right - width);
        y = std::clamp(y, info.rcWork.top, info.rcWork.bottom - height);
    }
    return RECT{x, y, x + width, y + height};
}

'@
$win = Replace-LiteralOnce $win "void Layout(HWND w) {" ($windowPlacement + "void Layout(HWND w) {") "window placement helpers"

$create = @'
case WM_CREATE: {
    g.window = w;
    INITCOMMONCONTROLSEX controls{sizeof(controls), ICC_LISTVIEW_CLASSES | ICC_STANDARD_CLASSES};
    InitCommonControlsEx(&controls);
    const UINT dpi = GetDpiForWindow(w);

    g.font = CreateFontW(-MulDiv(10, dpi, 72), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
        DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
        DEFAULT_PITCH | FF_DONTCARE, L"Segoe UI");
    g.fontBold = CreateFontW(-MulDiv(10, dpi, 72), 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE,
        DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
        DEFAULT_PITCH | FF_DONTCARE, L"Segoe UI");
    g.fontTitle = CreateFontW(-MulDiv(16, dpi, 72), 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE,
        DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
        DEFAULT_PITCH | FF_DONTCARE, L"Segoe UI");
    g.memoFont = CreateFontW(-MulDiv(9, dpi, 72), 0, 0, 0, FW_NORMAL, FALSE, TRUE, FALSE,
        DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
        DEFAULT_PITCH | FF_DONTCARE, L"맑은 고딕");

    g.title = CreateWindowW(L"STATIC", L"Rename", WS_CHILD | WS_VISIBLE | SS_LEFT,
        0, 0, 300, 34, w, nullptr, nullptr, nullptr);
    Control(w, L"BUTTON", L"적용", BS_PUSHBUTTON, RL_ID_APPLY);
    Control(w, L"BUTTON", L"되돌리기", BS_PUSHBUTTON, RL_ID_UNDO);
    g.rules = Control(w, L"LISTBOX", L"",
        LBS_NOTIFY | LBS_OWNERDRAWVARIABLE | LBS_HASSTRINGS | WS_BORDER | WS_VSCROLL | LBS_NOINTEGRALHEIGHT,
        RL_ID_RULES);
    Control(w, L"BUTTON", L"규칙 추가", BS_PUSHBUTTON, RL_ID_ADD);
    Control(w, L"BUTTON", L"삭제", BS_PUSHBUTTON, RL_ID_REMOVE);
    Control(w, L"BUTTON", L"위로", BS_PUSHBUTTON, RL_ID_UP);
    Control(w, L"BUTTON", L"아래로", BS_PUSHBUTTON, RL_ID_DOWN);
    g.memoEdit = Control(w, L"EDIT", L"-> ", ES_AUTOHSCROLL | WS_BORDER, RL_ID_MEMO);

    CreateWindowW(L"STATIC", L"검색 패턴", WS_CHILD | WS_VISIBLE | SS_LEFT,
        0, 0, 96, 26, w, (HMENU)200, nullptr, nullptr);
    g.search = Control(w, L"EDIT", L"", ES_AUTOHSCROLL | WS_BORDER, RL_ID_SEARCH);
    CreateWindowW(L"STATIC", L"바꿀 내용", WS_CHILD | WS_VISIBLE | SS_LEFT,
        0, 0, 96, 26, w, (HMENU)201, nullptr, nullptr);
    g.replace = Control(w, L"EDIT", L"", ES_AUTOHSCROLL | WS_BORDER, RL_ID_REPLACE);
    g.regex = Control(w, L"BUTTON", L"정규식 사용", BS_AUTOCHECKBOX, RL_ID_REGEX);
    g.caseSensitive = Control(w, L"BUTTON", L"대소문자 구분", BS_AUTOCHECKBOX, RL_ID_CASE);
    g.includeExt = Control(w, L"BUTTON", L"확장자도 변경", BS_AUTOCHECKBOX, RL_ID_INCLUDE_EXT);
    g.enabled = Control(w, L"BUTTON", L"규칙 활성화", BS_AUTOCHECKBOX, RL_ID_ENABLED);

    CreateWindowW(L"STATIC", L"파일 미리보기 · 선택 파일 목록", WS_CHILD | WS_VISIBLE | SS_LEFT,
        0, 0, 360, 24, w, (HMENU)203, nullptr, nullptr);
    g.preview = Control(w, WC_LISTVIEWW, L"",
        LVS_REPORT | LVS_SINGLESEL | LVS_SHOWSELALWAYS | WS_BORDER, RL_ID_PREVIEW);
    ListView_SetExtendedListViewStyle(g.preview,
        LVS_EX_FULLROWSELECT | LVS_EX_DOUBLEBUFFER | LVS_EX_LABELTIP | LVS_EX_INFOTIP);
    ListView_SetBkColor(g.preview, COLOR_CONTROL_BG);
    ListView_SetTextBkColor(g.preview, COLOR_CONTROL_BG);
    ListView_SetTextColor(g.preview, COLOR_TEXT);
    SetWindowTheme(g.preview, L"Explorer", nullptr);
    g.rowImages = ImageList_Create(1, std::max(36, MulDiv(38, dpi, 96)), ILC_COLOR32, 1, 1);
    if (g.rowImages) ListView_SetImageList(g.preview, g.rowImages, LVSIL_SMALL);
    LVCOLUMNW column{};
    column.mask = LVCF_TEXT | LVCF_WIDTH;
    column.cx = 420; column.pszText = (LPWSTR)L"원본 파일명"; ListView_InsertColumn(g.preview, 0, &column);
    column.cx = 420; column.pszText = (LPWSTR)L"변경될 파일명"; ListView_InsertColumn(g.preview, 1, &column);
    column.cx = 130; column.pszText = (LPWSTR)L"상태"; ListView_InsertColumn(g.preview, 2, &column);
    g.status = Control(w, L"STATIC", L"준비", SS_LEFT, RL_ID_STATUS);

    g.windowBrush = CreateSolidBrush(COLOR_WINDOW_BG);
    g.controlBrush = CreateSolidBrush(COLOR_CONTROL_BG);
    SetWindowTheme(g.rules, L"Explorer", nullptr);
    ApplyControlFonts(w);
    if (g.memoEdit && g.memoFont)
        SendMessageW(g.memoEdit, WM_SETFONT, reinterpret_cast<WPARAM>(g.memoFont), TRUE);

    g.includeExtension = GetRegDword(L"IncludeExtension", 0) != 0;
    SendMessageW(g.includeExt, BM_SETCHECK, g.includeExtension ? BST_CHECKED : BST_UNCHECKED, 0);
    LoadRuleList();
    g.selectedRule = g.ruleData.empty() ? -1 : 0;
    FillRules();
    ShowRule();
    DragAcceptFiles(w, TRUE);
    Layout(w);
    RefreshPreview();
    return 0;
}
'@
$win = Replace-RegexOnce $win '(?m)case WM_CREATE:\s*\{[\s\S]*?^\}' $create "new native UI"

$drawHandlers = @'
case WM_MEASUREITEM: {
    auto* measure = reinterpret_cast<MEASUREITEMSTRUCT*>(lp);
    if (measure && measure->CtlID == RL_ID_RULES) {
        measure->itemHeight = static_cast<UINT>(MulDiv(52, GetDpiForWindow(w), 96));
        return TRUE;
    }
    break;
}
case WM_DRAWITEM: {
    auto* draw = reinterpret_cast<DRAWITEMSTRUCT*>(lp);
    if (draw && draw->CtlID == RL_ID_RULES && draw->itemID < g.ruleData.size()) {
        const auto& rule = g.ruleData[draw->itemID];
        const bool selected = (draw->itemState & ODS_SELECTED) != 0;
        HBRUSH brush = CreateSolidBrush(selected ? RGB(229, 237, 247) : COLOR_CONTROL_BG);
        FillRect(draw->hDC, &draw->rcItem, brush);
        DeleteObject(brush);
        SetBkMode(draw->hDC, TRANSPARENT);
        SetTextColor(draw->hDC, COLOR_TEXT);
        std::wstring first = rule.useRegex ? L"정규식: " : L"문자열: ";
        if (!rule.enabled) first = L"[끔] " + first;
        first += rule.search;
        const std::wstring second = L"-> " + rule.memo;
        RECT line = draw->rcItem;
        line.left += 9; line.right -= 7; line.top += 4; line.bottom = line.top + 22;
        HGDIOBJ oldFont = SelectObject(draw->hDC, g.fontBold ? g.fontBold : g.font);
        DrawTextW(draw->hDC, first.c_str(), -1, &line,
                  DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX);
        line.top += 23; line.bottom = draw->rcItem.bottom - 2;
        if (g.memoFont) SelectObject(draw->hDC, g.memoFont);
        SetTextColor(draw->hDC, RGB(104, 116, 132));
        DrawTextW(draw->hDC, second.c_str(), -1, &line,
                  DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX);
        SelectObject(draw->hDC, oldFont);
        if (draw->itemState & ODS_FOCUS) DrawFocusRect(draw->hDC, &draw->rcItem);
        return TRUE;
    }
    break;
}
'@
$win = $win.Replace("info->ptMinTrackSize.x=1040;info->ptMinTrackSize.y=860;", "info->ptMinTrackSize.x=1120;info->ptMinTrackSize.y=820;")
$win = Replace-LiteralOnce $win "case WM_SIZE:Layout(w);return 0;" ($drawHandlers + "case WM_SIZE:Layout(w);return 0;") "owner draw handlers"

$commands = @'
case WM_COMMAND: {
    const int id = LOWORD(wp);
    const int code = HIWORD(wp);
    if (id == RL_ID_RULES && code == LBN_SELCHANGE) {
        const int next = static_cast<int>(SendMessageW(g.rules, LB_GETCURSEL, 0, 0));
        if (next != g.selectedRule && !ConfirmDiscardDraft()) {
            SendMessageW(g.rules, LB_SETCURSEL, g.selectedRule, 0);
            return 0;
        }
        g.selectedRule = next;
        ShowRule();
        RefreshPreview();
        return 0;
    }
    if (id == RL_ID_RULES && code == LBN_DBLCLK) {
        SaveCurrentRuleDraft();
        return 0;
    }
    if (id == RL_ID_ADD) {
        if (!ConfirmDiscardDraft()) return 0;
        RenameRule rule;
        rule.useRegex = true;
        rule.caseSensitive = false;
        rule.enabled = true;
        g.ruleData.push_back(std::move(rule));
        g.selectedRule = static_cast<int>(g.ruleData.size()) - 1;
        SaveRuleList();
        FillRules(); ShowRule(); RefreshPreview();
        return 0;
    }
    if (id == RL_ID_REMOVE && g.selectedRule >= 0) {
        if (!ConfirmDiscardDraft()) return 0;
        g.ruleData.erase(g.ruleData.begin() + g.selectedRule);
        g.selectedRule = std::min(g.selectedRule, static_cast<int>(g.ruleData.size()) - 1);
        SaveRuleList(); FillRules(); ShowRule(); RefreshPreview();
        return 0;
    }
    if ((id == RL_ID_UP || id == RL_ID_DOWN) && g.selectedRule >= 0) {
        if (!ConfirmDiscardDraft()) return 0;
        const int next = g.selectedRule + (id == RL_ID_UP ? -1 : 1);
        if (next >= 0 && next < static_cast<int>(g.ruleData.size())) {
            std::swap(g.ruleData[g.selectedRule], g.ruleData[next]);
            g.selectedRule = next;
            SaveRuleList(); FillRules(); ShowRule(); RefreshPreview();
        }
        return 0;
    }
    if ((id == RL_ID_SEARCH || id == RL_ID_REPLACE || id == RL_ID_MEMO) &&
        code == EN_CHANGE && !g.updating) {
        MarkEditorDirty();
        return 0;
    }
    if ((id == RL_ID_REGEX || id == RL_ID_CASE || id == RL_ID_ENABLED) &&
        code == BN_CLICKED && !g.updating) {
        MarkEditorDirty();
        return 0;
    }
    if (id == RL_ID_INCLUDE_EXT && code == BN_CLICKED) {
        g.includeExtension = SendMessageW(g.includeExt, BM_GETCHECK, 0, 0) == BST_CHECKED;
        SetRegDword(L"IncludeExtension", g.includeExtension ? 1u : 0u);
        RefreshPreview();
        return 0;
    }
    if (id == RL_ID_APPLY) { DoApply(); return 0; }
    if (id == RL_ID_UNDO) { DoUndo(); return 0; }
    return 0;
}
case WM_NOTIFY: return 0;
'@
$win = Replace-RegexOnce $win 'case WM_COMMAND:\{[\s\S]*?case WM_NOTIFY:\{[^\r\n]*\}' $commands "draft and double-click save behavior"

$win = Replace-RegexOnce $win 'case WM_CLOSE:\s*SaveHistoryEntry\(\);\s*DestroyWindow\(w\);' ("case WM_CLOSE:" + $nl + "    SaveWindowPlacement(w);" + $nl + "    DestroyWindow(w);") "window placement on close"
$win = Replace-LiteralOnce $win "    if (g.fontTitle) DeleteObject(g.fontTitle);" ("    if (g.fontTitle) DeleteObject(g.fontTitle);" + $nl + "    if (g.memoFont) DeleteObject(g.memoFont);") "memo font cleanup"
# Keep application branding as RenameLite.

$windowPattern = '(?s)HWND window = CreateWindowExW\(0,\s*wc\.lpszClassName,\s*L"[^"]+",\s*WS_OVERLAPPEDWINDOW\s*\|\s*WS_CLIPCHILDREN,\s*[^,]+,\s*[^,]+,\s*[^,]+,\s*[^,]+,\s*nullptr,\s*nullptr,\s*instance,\s*nullptr\);'
$newCreateWindow = @'
    bool startMaximized = false;
    const RECT initialRect = InitialWindowRect(startMaximized);
    HWND window = CreateWindowExW(0, wc.lpszClassName, L"RenameLite — 일괄 이름 변경",
        WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, initialRect.left, initialRect.top,
        initialRect.right - initialRect.left, initialRect.bottom - initialRect.top,
        nullptr, nullptr, instance, nullptr);
'@
$win = Replace-RegexOnce $win $windowPattern $newCreateWindow "restore window dimensions"
$win = Replace-LiteralOnce $win "    ShowWindow(window, show);" "    ShowWindow(window, startMaximized ? SW_SHOWMAXIMIZED : show);" "restore maximized state"

foreach ($stale in @("RL_ID_HISTORY","RL_ID_LIMIT","RL_ID_SAVE_LIMIT","RL_ID_HELP","g.history","g.limit","g.trace","TraceSelection","RefreshHistoryCombo","LoadHistoryIndex","선택 파일의 단계별 처리 과정","최근 조합","개수 저장")) {
    if ($win.Contains($stale)) { throw "Obsolete UI element remains in Win32 source: $stale" }
}
if (!$win.Contains("LBN_DBLCLK") -or !$win.Contains("RegexRules") -or !$win.Contains("WindowWidth")) {
    throw "Required rule-save or window-placement code is missing."
}
Write-Text $winPath $win

$cmake = Read-Text $cmakePath
$cmake = $cmake.Replace("project(RenameLite VERSION 0.1.5 LANGUAGES CXX)", "project(RenameLite VERSION 0.1.7 LANGUAGES CXX)")
if (!$cmake.Contains("add_executable(RenameLite WIN32") -or $cmake.Contains("add_executable(Rename WIN32")) {
    throw "Could not retain the RenameLite CMake application target."
}
Write-Text $cmakePath $cmake

$build = Read-Text $buildPath
if (!$build.Contains("RenameLite.exe")) { throw "The Windows build script must continue producing RenameLite.exe." }
Write-Text $buildPath $build

$iss = @'
#define ProductName "RenameLite"
#define ProductVersion "0.1.7"
#define BuildBin "..\dist\BuildBin"

[Setup]
AppId={{D6F7DA6C-8C91-4A0A-A9B6-8C8D6647EAE6}
AppName={#ProductName}
AppVersion={#ProductVersion}
AppPublisher=RenameLite
; Retain the 0.1.6 install path and AppId for an in-place upgrade.
DefaultDirName={localappdata}\Programs\Rename
DefaultGroupName=RenameLite
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
OutputDir=..\dist
OutputBaseFilename=RenameLite_Setup_x64
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
UninstallDisplayName=RenameLite
UninstallDisplayIcon={app}\RenameLite.exe
CloseApplications=yes
RestartApplications=no
SetupLogging=yes

[Languages]
Name: "korean"; MessagesFile: "compiler:Languages\Korean.isl"

[InstallDelete]
; Remove the old executable and start-menu shortcut from Rename 0.1.6.
Type: files; Name: "{app}\Rename.exe"
Type: files; Name: "{autoprograms}\Rename.lnk"

[Files]
Source: "{#BuildBin}\RenameLite.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "사용안내.txt"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\RenameLite"; Filename: "{app}\RenameLite.exe"

[UninstallRun]
Filename: "{sys}\reg.exe"; Parameters: "delete ""HKCU\Software\Classes\*\shell\Rename"" /f"; Flags: runhidden waituntilterminated
Filename: "{sys}\reg.exe"; Parameters: "delete ""HKCU\Software\Classes\Directory\shell\Rename"" /f"; Flags: runhidden waituntilterminated
Filename: "{sys}\reg.exe"; Parameters: "delete ""HKCU\Software\Classes\*\shell\RenameLite"" /f"; Flags: runhidden waituntilterminated
Filename: "{sys}\reg.exe"; Parameters: "delete ""HKCU\Software\Classes\Directory\shell\RenameLite"" /f"; Flags: runhidden waituntilterminated

[Registry]
; Internal key is RenameLite to avoid collisions; the visible menu caption remains Rename.
Root: HKCU; Subkey: "Software\Classes\*\shell\RenameLite"; ValueType: string; ValueName: ""; ValueData: "Rename"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\*\shell\RenameLite"; ValueType: string; ValueName: "Icon"; ValueData: "{app}\RenameLite.exe,0"; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\*\shell\RenameLite"; ValueType: string; ValueName: "MultiSelectModel"; ValueData: "Player"; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\*\shell\RenameLite\command"; ValueType: string; ValueName: ""; ValueData: """{app}\RenameLite.exe"" %*"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Directory\shell\RenameLite"; ValueType: string; ValueName: ""; ValueData: "Rename"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Directory\shell\RenameLite"; ValueType: string; ValueName: "Icon"; ValueData: "{app}\RenameLite.exe,0"; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Directory\shell\RenameLite"; ValueType: string; ValueName: "MultiSelectModel"; ValueData: "Player"; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Directory\shell\RenameLite\command"; ValueType: string; ValueName: ""; ValueData: """{app}\RenameLite.exe"" %*"; Flags: uninsdeletekey

[Code]
var
  LegacyDataPage: TInputFileWizardPage;

procedure RemovePreviousRenameMenu();
begin
  if RegKeyExists(HKCU, 'Software\Classes\*\shell\Rename') then
    RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\*\shell\Rename');
  if RegKeyExists(HKCU, 'Software\Classes\Directory\shell\Rename') then
    RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\Directory\shell\Rename');
end;

procedure InitializeWizard();
begin
  LegacyDataPage := CreateInputFilePage(wpSelectDir,
    '기존 RenameLite 데이터 가져오기',
    '기존 설정과 Undo 기록을 유지합니다.',
    '이전 RenameLite 포터블 폴더의 RenameLite.portable.dat 파일을 선택하세요. 파일을 선택하지 않으면 새 설정으로 시작합니다.');
  LegacyDataPage.Add('기존 데이터 파일:', 'RenameLite.portable.dat|RenameLite.portable.dat|모든 파일|*.*', '.dat');
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  SourcePath: string;
  DestinationPath: string;
begin
  if CurStep = ssInstall then
  begin
    RemovePreviousRenameMenu();
    SourcePath := LegacyDataPage.Values[0];
    DestinationPath := ExpandConstant('{localappdata}\Rename\Rename.dat');
    if SourcePath <> '' then
    begin
      if not FileExists(SourcePath) then
        RaiseException('선택한 기존 데이터 파일을 찾을 수 없습니다.');
      if not FileExists(DestinationPath) then
      begin
        if not ForceDirectories(ExtractFileDir(DestinationPath)) then
          RaiseException('기존 설정을 가져올 폴더를 만들 수 없습니다.');
        if not FileCopy(SourcePath, DestinationPath, False) then
          RaiseException('기존 설정과 Undo 기록을 복사하지 못했습니다.');
      end;
    end;
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usPostUninstall then
  begin
    if RegKeyExists(HKCU, 'Software\Classes\*\shell\Rename') then
      RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\*\shell\Rename');
    if RegKeyExists(HKCU, 'Software\Classes\Directory\shell\Rename') then
      RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\Directory\shell\Rename');
    if RegKeyExists(HKCU, 'Software\Classes\*\shell\RenameLite') then
      RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\*\shell\RenameLite');
    if RegKeyExists(HKCU, 'Software\Classes\Directory\shell\RenameLite') then
      RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\Directory\shell\RenameLite');
  end;
end;
'@
Write-Text (Join-Path $SourceRoot "packaging/RenameLite.iss") $iss

$guide = @'
RenameLite 0.1.7 사용 안내

1. 설치하면 현재 Windows 사용자 계정의 파일 및 폴더 우클릭 메뉴에 Rename이 등록됩니다.
2. 여러 파일을 선택한 뒤 우클릭 메뉴에서 Rename을 선택하면 하나의 RenameLite 창에 파일이 모입니다.
3. 정규식 목록을 한 번 클릭하면 검색 패턴과 바꿀 내용이 편집란에 불러와집니다.
4. 검색 패턴, 바꿀 내용, 메모를 수정한 뒤 해당 정규식 목록 항목을 더블클릭해야 저장됩니다. 선택을 바꾸면 저장하지 않은 편집은 폐기됩니다.
5. 메모란은 -> 뒤에 입력합니다. 예: -> 연도와 가수 이름 교체
6. 예시 규칙은 ^ 를 검색하고 $RANDOM4 를 바꿀 내용으로 사용하여 파일명 앞에 1000~9999 사이의 무작위 네 자리 숫자를 추가합니다. 기본 비활성 상태입니다.
7. 창을 닫으면 마지막 창 크기와 위치가 저장되어 다음 실행 때 복원됩니다.
8. 기존 설정과 Undo 기록을 유지하려면 설치 중 이전 포터블 폴더의 RenameLite.portable.dat를 선택하세요. 새 데이터 파일이 이미 있으면 덮어쓰지 않습니다.
9. 기존 Rename 0.1.6과의 호환성을 위해 설정과 Undo 데이터는 %LOCALAPPDATA%\Rename\Rename.dat에 계속 보존됩니다.
10. 제거해도 사용자 설정과 Undo 데이터는 삭제되지 않습니다.
11. Windows 11에서는 우클릭 메뉴 항목이 '더 많은 옵션 표시' 메뉴에 나타날 수 있습니다.
'@
Write-Text (Join-Path $SourceRoot "packaging/사용안내.txt") $guide

$validator = @'
from pathlib import Path
root = Path(__file__).resolve().parents[1]
win = (root / "src/win/RenameLiteWin.cpp").read_text(encoding="utf-8")
engine = (root / "src/core/RenameEngine.cpp").read_text(encoding="utf-8")
header = (root / "src/core/RenameEngine.h").read_text(encoding="utf-8")
cmake = (root / "CMakeLists.txt").read_text(encoding="utf-8")
installer = (root / "packaging/RenameLite.iss").read_text(encoding="utf-8")

def check(condition, name):
    if not condition:
        raise SystemExit("FAIL: " + name)
    print("PASS: " + name)

check("project(RenameLite VERSION 0.1.7" in cmake and "add_executable(RenameLite WIN32" in cmake,
      "product target and version are RenameLite 0.1.7")
check('L"RenameLite"' in win and 'L"RenameLite — 일괄 이름 변경"' in win,
      "visible product branding is RenameLite")
check("WM_COPYDATA" in win and "RENAMELITE_MUTEX_NAME" in win and "AppendIncomingFiles" in win,
      "single-instance multi-file IPC remains available")
check("RegexRules" in win and "SerializeRuleList" in win and "DeserializeRuleList" in win,
      "saved regexes have an independent persistent rule list")
check("LBN_DBLCLK" in win and "SaveCurrentRuleDraft" in win and "MarkEditorDirty" in win,
      "editing fields do not auto-save and list double-click commits")
check("std::wstring memo" in header and "rule.memo" in win and "-> " in win,
      "each saved regex has its own arrow memo")
check("LBS_OWNERDRAWVARIABLE" in win and "WM_DRAWITEM" in win and "memoFont" in win,
      "two-line regex rows use a distinct smaller memo font")
check('L"^"' in win and 'L"$RANDOM4"' in win and "ExpandReplacementTokens" in engine,
      "random four-digit prefix rule is included and implemented")
check("WindowX" in win and "WindowY" in win and "WindowWidth" in win and "InitialWindowRect" in win,
      "last window position and dimensions are restored")
check("RL_ID_HISTORY" not in win and "RL_ID_LIMIT" not in win and "RL_ID_SAVE_LIMIT" not in win and
      "RL_ID_HELP" not in win and "g.trace" not in win and "TraceSelection" not in win,
      "recent-combination, count controls, help and process trace UI are removed")
check("MultiSelectModel" in installer and 'ValueData: "Player"' in installer and "%*" in installer,
      "installer registers multi-select context menu for files and folders")
check("Software\\Classes\\*\\shell\\RenameLite" in installer and "Software\\Classes\\Directory\\shell\\RenameLite" in installer,
      "internal context-menu registration keys use RenameLite")
check('ValueData: "Rename"' in installer and "RenameLite.exe" in installer,
      "visible shell-menu caption is Rename while command launches RenameLite.exe")
check("uninsdeletekey" in installer and "PrivilegesRequired=lowest" in installer,
      "uninstaller removes its own menu keys without administrator elevation")
check("Software\\Classes\\*\\shell\\Rename" in installer and "Software\\Classes\\Directory\\shell\\Rename" in installer,
      "upgrade and uninstall clean the previous Rename context-menu verbs")
check("LegacyDataPage" in installer and "RenameLite.portable.dat" in installer and "FileCopy(SourcePath, DestinationPath, False)" in installer,
      "installer can import existing portable settings and Undo data without overwriting current data")
check("CurUninstallStepChanged" in installer and "RegDeleteKeyIncludingSubkeys" in installer,
      "uninstaller explicitly removes old and new context menu registrations")
check("[UninstallRun]" in installer and "reg.exe" in installer and "waituntilterminated" in installer,
      "uninstaller has a direct registry cleanup fallback for both shell verbs")
check("ExpandConstant('{localappdata}\\Rename\\Rename.dat')" in installer,
      "existing Rename 0.1.6 settings and Undo data keep their current path")
check("[InstallDelete]" in installer and '"{app}\\Rename.exe"' in installer,
      "upgrade removes the obsolete Rename.exe payload")
print("All RenameLite 0.1.7 source checks passed.")
'@
Write-Text (Join-Path $SourceRoot "tests/validate-package.py") $validator

$changelog = @'
RenameLite 0.1.7
- Product name and executable changed back from Rename to RenameLite.
- Native Windows x64 setup installs per-user; the visible file and folder context-menu caption remains Rename.
- Internal context-menu registry keys use RenameLite to avoid collisions with unrelated Rename commands.
- Multi-select context-menu command passes the full selection to one RenameLite instance.
- The 0.1.6 AppId and install directory are retained for an in-place upgrade.
- Previous Rename context-menu entries, executable and start-menu shortcut are removed during upgrade.
- Uninstall clears both old and new context-menu registrations.
- The last normal window size and position are remembered and restored.
- Regex entries are saved independently. Search/replacement controls edit a draft and commit only on list double-click.
- Each regex entry has an editable "-> " memo line in a smaller italic font.
- A disabled sample rule inserts a zero-padded random four-digit prefix with ^ and $RANDOM4.
- Recent-combination, saved-count, regex-help and per-file trace panels remain removed.
- Settings and Undo data remain at LocalAppData\Rename\Rename.dat to preserve compatibility with 0.1.6.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.7.txt") $changelog
Write-Output "Applied RenameLite 0.1.7 source changes."
