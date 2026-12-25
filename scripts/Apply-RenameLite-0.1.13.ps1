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

# The case mode is transient UI state. It is intentionally not written to settings.
$win = Replace-LiteralOnce $win "struct App {" ("constexpr int RL_ID_CASE_MODE = 121;" + $nl + "struct App {") "case-mode control ID"
$win = Replace-LiteralOnce $win "    HWND preview{}, status{}, inlineEdit{};" "    HWND preview{}, status{}, inlineEdit{}, caseModeLabel{}, caseMode{};" "case-mode control handles"
$win = Replace-LiteralOnce $win "    std::vector<PreviewResult> previews;" ("    std::vector<PreviewResult> previews;" + $nl + "    std::vector<std::wstring> baseProposedPaths;") "baseline preview path cache"
$win = Replace-LiteralOnce $win "for(auto&p:g.previews)if(p.changed){p.originalPath=p.proposedPath;p.changed=false;}g.previewApplied=true;" "for(size_t i=0;i<g.previews.size();++i){auto&p=g.previews[i];if(p.changed){p.originalPath=p.proposedPath;p.changed=false;}if(i<g.baseProposedPaths.size())g.baseProposedPaths[i]=p.proposedPath;}g.previewApplied=true;" "keep baseline paths synchronized after Apply"
$win = Replace-LiteralOnce $win "    bool finishingInlineEdit{};" ("    bool finishingInlineEdit{};" + $nl + "    int caseModeSelection{};") "transient case-mode selection"

# Transform only the final filename, leaving the directory path byte-for-byte unchanged.
$caseHelpers = @'
void TransformFilenameCase(std::wstring& filename, int mode) {
    if (filename.empty() || mode <= 0 || mode > 4) return;
    const DWORD length = static_cast<DWORD>(filename.size());
    switch (mode) {
    case 1:
        CharLowerBuffW(filename.data(), length);
        break;
    case 2:
        CharUpperBuffW(filename.data(), length);
        break;
    case 3:
        // Capitalize the first alphabetic character, even when a numeric prefix precedes it.
        for (std::size_t i = 0; i < filename.size(); ++i) {
            if (IsCharAlphaW(filename[i])) {
                CharUpperBuffW(&filename[i], 1);
                break;
            }
        }
        break;
    case 4: {
        // A word begins after any non-alphabetic character (space, underscore, dot, dash, etc.).
        bool previousWasAlpha = false;
        for (std::size_t i = 0; i < filename.size(); ++i) {
            if (IsCharAlphaW(filename[i])) {
                if (!previousWasAlpha) CharUpperBuffW(&filename[i], 1);
                previousWasAlpha = true;
            } else {
                previousWasAlpha = false;
            }
        }
        break;
    }
    default:
        break;
    }
}
void ApplyCaseModeToPreview(PreviewResult& preview, int mode) {
    if (!preview.error.empty()) return;
    if (mode > 0 && mode <= 4) {
        const auto separator = preview.proposedPath.find_last_of(L"\\/");
        const std::size_t nameStart = separator == std::wstring::npos ? 0 : separator + 1;
        std::wstring filename = preview.proposedPath.substr(nameStart);
        TransformFilenameCase(filename, mode);
        preview.proposedPath.replace(nameStart, std::wstring::npos, filename);
    }
    preview.changed = preview.proposedPath != preview.originalPath;
}
void RefreshCasePreview() {
    g.previewApplied = false;
    const std::size_t count = std::min(g.previews.size(), g.baseProposedPaths.size());
    for (std::size_t i = 0; i < count; ++i) {
        g.previews[i].proposedPath = g.baseProposedPaths[i];
        ApplyCaseModeToPreview(g.previews[i], g.caseModeSelection);
    }
    RenderPreview();
}
'@
$win = Replace-LiteralOnce $win "void RefreshPreview() {" ($caseHelpers + $nl + "void RefreshPreview() {") "preview case conversion helper"
$oldPreviewLoop = @'
    for (auto& file : g.files)
        g.previews.push_back(renamelite::PreviewRename(file.wstring(), rules, g.includeExtension));
'@
$newPreviewLoop = @'
    g.baseProposedPaths.clear();
    for (auto& file : g.files) {
        auto preview = renamelite::PreviewRename(file.wstring(), rules, g.includeExtension);
        g.baseProposedPaths.push_back(preview.proposedPath);
        ApplyCaseModeToPreview(preview, g.caseModeSelection);
        g.previews.push_back(std::move(preview));
    }
'@
$win = Replace-LiteralOnce $win $oldPreviewLoop $newPreviewLoop "apply selected case mode to preview results"

# Add the label and native drop-down directly beneath the regex checkbox row.
$regexCreation = '    g.regex = Control(w, L"BUTTON", L"정규식 사용", BS_AUTOCHECKBOX, RL_ID_REGEX);'
$caseControls = @'
    g.caseModeLabel = CreateWindowW(L"STATIC", L"대/소문자 변경", WS_CHILD | WS_VISIBLE | SS_LEFT,
        0, 0, 180, 22, w, (HMENU)204, nullptr, nullptr);
    g.caseMode = Control(w, L"COMBOBOX", L"",
        CBS_DROPDOWNLIST | WS_VSCROLL | WS_TABSTOP, RL_ID_CASE_MODE);
    const wchar_t* caseModeLabels[] = {
        L"변경 안함",
        L"모두 소문자로",
        L"모두 대문자로",
        L"첫 문자만 대문자로",
        L"각 단어의 첫 문자를 대문자로"
    };
    for (const auto* label : caseModeLabels)
        SendMessageW(g.caseMode, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(label));
    SendMessageW(g.caseMode, CB_SETMINVISIBLE, 5, 0);
    SendMessageW(g.caseMode, CB_SETCURSEL, 0, 0);
    g.caseModeSelection = 0;
'@
$win = Replace-LiteralOnce $win $regexCreation ($regexCreation + $nl + $caseControls.TrimEnd()) "create case-mode label and drop-down"

# Keep the controls together below the regex checkbox, with no group-box or separator line.
$includeExtLayout = '    MoveWindow(g.includeExt, rightX + 282, y, 154, 30, TRUE);'
$caseLayout = @'
    MoveWindow(g.caseModeLabel, rightX, y + 36, 190, 22, TRUE);
    MoveWindow(g.caseMode, rightX, y + 58, 300, 30, TRUE);
'@
$win = Replace-LiteralOnce $win $includeExtLayout ($includeExtLayout + $nl + $caseLayout.TrimEnd()) "place case mode below regex checkbox"

# A selection change only recalculates the preview; the setting is not persisted.
$commandAnchor = @'
    const int id = LOWORD(wp);
    const int code = HIWORD(wp);
'@
$commandHandler = @'
    if (id == RL_ID_CASE_MODE && code == CBN_SELCHANGE) {
        g.caseModeSelection = static_cast<int>(SendMessageW(g.caseMode, CB_GETCURSEL, 0, 0));
        if (g.caseModeSelection < 0 || g.caseModeSelection > 4) g.caseModeSelection = 0;
        RefreshCasePreview();
        return 0;
    }
'@
$win = Replace-LiteralOnce $win $commandAnchor ($commandAnchor + $nl + $commandHandler.TrimEnd()) "handle case-mode selection changes"

foreach ($required in @(
    "RL_ID_CASE_MODE = 121",
    'L"대/소문자 변경"',
    "CBS_DROPDOWNLIST",
    "CB_SETMINVISIBLE, 5",
    'L"변경 안함"',
    'L"모두 소문자로"',
    'L"모두 대문자로"',
    'L"첫 문자만 대문자로"',
    'L"각 단어의 첫 문자를 대문자로"',
    "ApplyCaseModeToPreview",
    "baseProposedPaths",
    "RefreshCasePreview",
    "g.baseProposedPaths[i]=p.proposedPath",
    "CBN_SELCHANGE",
    "g.caseModeSelection = 0"
)) {
    if (!$win.Contains($required)) { throw "Required case conversion implementation is missing: $required" }
}
if ($win.Contains('SetRegDword(L"CaseMode"') -or $win.Contains('SetRegBinary(L"CaseMode"')) {
    throw "The case-mode selection must not be persisted between program launches."
}
Write-Text $winPath $win

# Update static regression checks and package version metadata.
$validatorPath = Join-Path $SourceRoot "tests/validate-package.py"
$validator = Read-Text $validatorPath
$validator = $validator.Replace("0.1.12", "0.1.13")
$caseChecks = @'
check("RL_ID_CASE_MODE = 121" in win and "CBS_DROPDOWNLIST" in win and "CB_SETMINVISIBLE, 5" in win,
      "native five-item case conversion drop-down is present")
check('L"대/소문자 변경"' in win and
      all(label in win for label in ('L"변경 안함"', 'L"모두 소문자로"', 'L"모두 대문자로"',
                                     'L"첫 문자만 대문자로"', 'L"각 단어의 첫 문자를 대문자로"')),
      "case conversion options and label match the requested Korean wording")
check("caseModeSelection = 0" in win and "CB_SETCURSEL, 0, 0" in win and
      "CBN_SELCHANGE" in win,
      "case conversion starts with no change and selection refreshes the preview")
check("ApplyCaseModeToPreview" in win and "TransformFilenameCase" in win and
      "preview.changed = preview.proposedPath != preview.originalPath" in win,
      "case conversion updates the final filename and the changed flag used by Apply")
check("baseProposedPaths" in win and "RefreshCasePreview" in win and
      "g.baseProposedPaths.push_back(preview.proposedPath)" in win and
      "g.baseProposedPaths[i]=p.proposedPath" in win,
      "case selection reuses one generated preview and stays synchronized after Apply")
check("CharLowerBuffW" in win and "CharUpperBuffW" in win and "IsCharAlphaW" in win,
      "case conversion uses Windows Unicode-aware character case APIs")
check('SetRegDword(L"CaseMode"' not in win and 'SetRegBinary(L"CaseMode"' not in win,
      "selected case mode is not saved and therefore resets on every launch")
'@
$validatorPrint = 'print("All RenameLite 0.1.13 source checks passed.")'
$validator = Replace-LiteralOnce $validator $validatorPrint ($caseChecks + $nl + $validatorPrint) "case conversion validation checks"
Write-Text $validatorPath $validator

$cmakePath = Join-Path $SourceRoot "CMakeLists.txt"
$cmake = Read-Text $cmakePath
$cmake = Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.12 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.13 LANGUAGES CXX)' "CMake product version"
Write-Text $cmakePath $cmake

$issPath = Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss '#define ProductVersion "0.1.12"' '#define ProductVersion "0.1.13"' "installer product version"
$iss = Replace-LiteralOnce $iss 'VersionInfoVersion=0.1.12.0' 'VersionInfoVersion=0.1.13.0' "Windows file version"
Write-Text $issPath $iss

$guidePath = Join-Path $SourceRoot "packaging/사용안내.txt"
$guide = Read-Text $guidePath
$guide = $guide.Replace("0.1.12", "0.1.13")
$guide += $nl + @'
10. 대/소문자 변경 메뉴에서 변경 안함, 모두 소문자로, 모두 대문자로, 첫 문자만 대문자로, 각 단어의 첫 문자를 대문자로 중 하나를 선택할 수 있습니다.
11. 대/소문자 변경 메뉴의 선택은 변경될 파일명 미리보기에 즉시 반영되며, 실제 파일명 변경은 적용 버튼을 눌렀을 때만 수행됩니다. 프로그램을 다시 시작하면 변경 안함으로 초기화됩니다.
'@
Write-Text $guidePath $guide

$readmePath = Join-Path $SourceRoot "README.md"
if (Test-Path $readmePath) {
    $readme = Read-Text $readmePath
    $readme = $readme.Replace("0.1.12", "0.1.13")
    $readme += $nl + "## 0.1.13" + $nl + $nl +
      "- 대/소문자 변경 드롭다운을 정규식 사용 아래에 추가했습니다." + $nl +
      "- 변경 안함, 모두 소문자로, 모두 대문자로, 첫 문자만 대문자로, 각 단어의 첫 문자를 대문자로를 제공합니다." + $nl +
      "- 선택은 파일명 미리보기에 즉시 반영되고, 실제 파일 변경은 기존 적용 버튼으로 수행합니다." + $nl +
      "- 선택값은 사용자 설정에 저장하지 않으므로 프로그램을 다시 시작하면 변경 안함으로 초기화합니다." + $nl
    Write-Text $readmePath $readme
}

$changelog = @'
RenameLite 0.1.13
- Add a native "대/소문자 변경" drop-down below the "정규식 사용" checkbox.
- Provide 변경 안함, 모두 소문자로, 모두 대문자로, 첫 문자만 대문자로, and 각 단어의 첫 문자를 대문자로.
- Recalculate the proposed filename immediately when the selection changes.
- Pass the transformed proposed path and changed flag through the existing Apply transaction.
- Do not persist the selected mode; every new program launch starts at 변경 안함.
- Preserve the existing single-instance, multi-file, regex editing, install and undo behavior.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.13.txt") $changelog
Write-Output "Applied RenameLite 0.1.13 filename case conversion."
