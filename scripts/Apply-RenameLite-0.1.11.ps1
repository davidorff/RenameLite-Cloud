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

# Restore the built-in random four-digit prefix rule exactly once per installation
# history. A persisted marker lets users delete that rule later without it returning.
$loadRuleList = @'
void LoadRuleList() {
    const auto saved = GetRegBinary(L"RegexRules");
    const bool loadedSavedRules = !saved.empty() && DeserializeRuleList(saved, g.ruleData);
    if (!loadedSavedRules) {
        const auto legacy = LoadHistory();
        if (!legacy.empty()) {
            g.ruleData = legacy.front().rules;
            g.ruleData.erase(std::remove_if(g.ruleData.begin(), g.ruleData.end(),
                [](const RenameRule& rule) {
                    return !rule.enabled && rule.search == L"^" && rule.replace == L"$RANDOM4" &&
                           rule.memo == L"파일명 앞에 무작위 4자리 숫자 추가";
                }), g.ruleData.end());
            for (auto& rule : g.ruleData) rule.enabled = true;
        }
    }

    if (GetRegDword(L"RandomPrefixRuleRestored", 0) == 0) {
        const bool hasRandomPrefix = std::any_of(g.ruleData.begin(), g.ruleData.end(),
            [](const RenameRule& rule) {
                return rule.search == L"^" && rule.replace == L"$RANDOM4";
            });
        if (!hasRandomPrefix) {
            RenameRule randomRule{L"^", L"$RANDOM4", true, true, true};
            randomRule.memo = L"파일명 앞에 무작위 4자리 숫자 추가";
            g.ruleData.insert(g.ruleData.begin(), std::move(randomRule));
        }
        SaveRuleList();
        SetRegDword(L"RandomPrefixRuleRestored", 1u);
    } else if (!loadedSavedRules) {
        SaveRuleList();
    }
}
'@
$win = Replace-RegexOnce $win '(?m)void LoadRuleList\(\) \{[\s\S]*?^\}' $loadRuleList "restore random-prefix rule with one-time migration"

# Tab in the search-pattern edit goes directly to the replacement edit.
$searchSubclass = @'
LRESULT CALLBACK SearchEditSubclassProc(HWND edit, UINT message, WPARAM wp, LPARAM lp,
                                        UINT_PTR subclassId, DWORD_PTR referenceData) {
    if (message == WM_GETDLGCODE) {
        return DefSubclassProc(edit, message, wp, lp) | DLGC_WANTTAB;
    }
    if (message == WM_KEYDOWN && wp == VK_TAB &&
        (GetKeyState(VK_SHIFT) & 0x8000) == 0) {
        if (g.replace && IsWindowEnabled(g.replace)) {
            const int caret = GetWindowTextLengthW(g.replace);
            SetFocus(g.replace);
            SendMessageW(g.replace, EM_SETSEL, caret, caret);
            return 0;
        }
    }
    if (message == WM_NCDESTROY)
        RemoveWindowSubclass(edit, SearchEditSubclassProc, subclassId);
    return DefSubclassProc(edit, message, wp, lp);
}
'@
$win = Replace-LiteralOnce $win 'constexpr UINT RL_WM_INLINE_EDIT_END' ($searchSubclass + $nl + 'constexpr UINT RL_WM_INLINE_EDIT_END') "search edit Tab navigation handler"
$searchCreation = '    g.search = Control(w, L"EDIT", L"", ES_AUTOHSCROLL | WS_BORDER, RL_ID_SEARCH);'
$searchCreationNew = $searchCreation + $nl + '    SetWindowSubclass(g.search, SearchEditSubclassProc, 1, 0);'
$win = Replace-LiteralOnce $win $searchCreation $searchCreationNew "install search-to-replacement Tab behavior"
if (!$win.Contains('SearchEditSubclassProc') -or !$win.Contains('DLGC_WANTTAB') -or
    !$win.Contains('SetWindowSubclass(g.search, SearchEditSubclassProc, 1, 0);')) {
    throw "Search edit Tab navigation code is incomplete."
}
if (!$win.Contains('RandomPrefixRuleRestored') -or
    !$win.Contains('RenameRule randomRule{L"^", L"$RANDOM4", true, true, true};') -or
    !$win.Contains('L"파일명 앞에 무작위 4자리 숫자 추가"')) {
    throw "The random four-digit prefix rule was not restored."
}
Write-Text $winPath $win

# Switch the installer to the requested machine-wide Program Files location.
$issPath = Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss 'DefaultDirName={localappdata}\Programs\RenameLite' 'DefaultDirName=C:\Program Files\RenameLite' "Program Files default directory"
$iss = Replace-LiteralOnce $iss 'PrivilegesRequired=lowest' 'PrivilegesRequired=admin' "require elevation for Program Files install"
Write-Text $issPath $iss

# Bump product/build validation to 0.1.11 and add focused assertions.
$validatorPath = Join-Path $SourceRoot "tests/validate-package.py"
$validator = Read-Text $validatorPath
$validator = $validator.Replace('0.1.10', '0.1.11')
$validator = Replace-LiteralOnce $validator 'print("All RenameLite 0.1.11 source checks passed.")' @'
check('L"^"' in win and 'L"$RANDOM4"' in win and 'RandomPrefixRuleRestored' in win and
      'RenameRule randomRule{L"^", L"$RANDOM4", true, true, true};' in win,
      "one-time restored, active random four-digit prefix rule")
check("SearchEditSubclassProc" in win and "DLGC_WANTTAB" in win and
      "SetWindowSubclass(g.search, SearchEditSubclassProc, 1, 0)" in win and
      "SetFocus(g.replace)" in win,
      "Tab from search pattern moves the caret into replacement")
check("DefaultDirName=C:\\Program Files\\RenameLite" in installer and
      "PrivilegesRequired=admin" in installer,
      "installer defaults to elevated C:\\Program Files\\RenameLite")
print("All RenameLite 0.1.11 source checks passed.")
'@ "add 0.1.11 regression checks"
# The previous version's installer path assertions must now expect Program Files.
$validator = $validator.Replace('DefaultDirName={localappdata}\\Programs\\RenameLite', 'DefaultDirName=C:\\Program Files\\RenameLite')
$validator = $validator.Replace('PrivilegesRequired=lowest', 'PrivilegesRequired=admin')
Write-Text $validatorPath $validator

$cmakePath = Join-Path $SourceRoot "CMakeLists.txt"
$cmake = Read-Text $cmakePath
$cmake = Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.10 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.11 LANGUAGES CXX)' "CMake product version"
Write-Text $cmakePath $cmake

$guidePath = Join-Path $SourceRoot "packaging/사용안내.txt"
$guide = Read-Text $guidePath
$guide = $guide.Replace('0.1.10', '0.1.11')
$guide = $guide.Replace('기본 설치 위치는 %LOCALAPPDATA%\Programs\RenameLite 입니다.',
                        '기본 설치 위치는 C:\Program Files\RenameLite 입니다.')
$guide = $guide.Replace('무작위 네 자리 숫자 추가는 검색 패턴 ^, 바꿀 내용 $RANDOM4 규칙을 직접 추가해 사용할 수 있습니다.',
                        '기본 규칙으로 파일명 앞에 무작위 네 자리 숫자를 추가합니다. 검색 패턴은 ^, 바꿀 내용은 $RANDOM4 입니다. 이 규칙은 필요하지 않으면 목록에서 삭제할 수 있습니다.')
$guide = $guide.Replace('파일 목록은 Ctrl+마우스 왼쪽 클릭으로 여러 항목을 선택할 수 있고, Delete 키로 선택 항목을 목록에서 제거합니다.',
                        '검색 패턴 입력 중 Tab 키를 누르면 바꿀 내용 입력란으로 이동합니다. 파일 목록은 Ctrl+마우스 왼쪽 클릭으로 여러 항목을 선택할 수 있고, Delete 키로 선택 항목을 목록에서 제거합니다.')
Write-Text $guidePath $guide

$readmePath = Join-Path $SourceRoot "README.md"
if (Test-Path $readmePath) {
    $readme = Read-Text $readmePath
    $readme = $readme.Replace('## 0.1.10', '## 0.1.11')
    $readme = $readme.Replace('%LOCALAPPDATA%\Programs\RenameLite', 'C:\Program Files\RenameLite')
    $tick = [char]96
    $oldRandomDescription = '- 규칙 활성화 체크박스를 제거했으며 저장된 사용자 규칙은 항상 적용됩니다. $RANDOM4 토큰은 사용자가 직접 규칙으로 추가할 때 사용할 수 있습니다.'
    $readme = $readme.Replace($oldRandomDescription,
        '- 기본 규칙으로 파일명 앞에 무작위 4자리 숫자를 추가합니다. 검색 패턴은 ' + $tick + '^' + $tick + ', 바꿀 내용은 ' + $tick + '$RANDOM4' + $tick + ' 입니다. 필요하지 않으면 규칙 목록에서 삭제할 수 있습니다.')
    $readme += $nl + '- 검색 패턴 입력 중 Tab 키를 누르면 바꿀 내용 입력란으로 이동합니다.' + $nl
    Write-Text $readmePath $readme
}

$changelog = @'
RenameLite 0.1.11
- Restore the built-in active random four-digit filename prefix rule (^ -> $RANDOM4), once per existing installation. The migration marker prevents it from returning after the user deletes it.
- Tab from the search-pattern edit moves focus and caret to the replacement edit.
- Change the default installer directory to C:\Program Files\RenameLite and require administrator elevation.
- Preserve the 0.1.10 rule activation removal, Ctrl+click multi-selection, Delete pending-list removal and all confirmed 0.1.9 behaviors.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.11.txt") $changelog
Write-Output "Applied RenameLite 0.1.11 random rule, Tab navigation and Program Files installer changes."
