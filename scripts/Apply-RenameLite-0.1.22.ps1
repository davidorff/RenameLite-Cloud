param([Parameter(Mandatory=$true)][string]$SourceRoot)
$ErrorActionPreference = 'Stop'
$utf8 = [System.Text.UTF8Encoding]::new($false)
$nl = [string][char]10

function Read-Text([string]$Path) {
    return [System.IO.File]::ReadAllText($Path).Replace(([string][char]13)+([string][char]10), $nl).Replace([string][char]13, $nl)
}
function Write-Text([string]$Path, [string]$Text) {
    $Text = $Text.Replace(([string][char]13)+([string][char]10), $nl).Replace([string][char]13, $nl)
    [System.IO.File]::WriteAllText($Path, $Text, $utf8)
}
function Replace-LiteralOnce([string]$Text, [string]$Old, [string]$New, [string]$Label) {
    $count = ([regex]::Matches($Text, [regex]::Escape($Old))).Count
    if ($count -ne 1) { throw "$Label expected exactly one source match, found $count." }
    return $Text.Replace($Old, $New)
}

# Keep a per-row record of whether this exact file was actually applied.
$headerPath = Join-Path $SourceRoot "src/core/RenameEngine.h"
$header = Read-Text $headerPath
$header = Replace-LiteralOnce $header '    bool changed{};' "    bool changed{};$nl    bool applied{};" "per-preview applied state"
Write-Text $headerPath $header

$winPath = Join-Path $SourceRoot "src/win/RenameLiteWin.cpp"
$win = Read-Text $winPath

# Windows and some SMB file systems can report a successful move while retaining
# the previous case-preserved directory entry. Verify the exact leaf name by
# enumerating the parent directory rather than relying on case-insensitive exists().
$exactNameHelper = @'
bool HasExactFilenameOnDisk(const std::wstring& fullPath) {
    const fs::path target(fullPath);
    const fs::path parent = target.has_parent_path() ? target.parent_path() : fs::current_path();
    const std::wstring wanted = target.filename().wstring();
    const std::wstring searchPattern = (parent / L"*").wstring();
    WIN32_FIND_DATAW data{};
    HANDLE find = FindFirstFileW(searchPattern.c_str(), &data);
    if (find == INVALID_HANDLE_VALUE) return false;
    bool found = false;
    do {
        if (wanted == data.cFileName) {
            found = true;
            break;
        }
    } while (FindNextFileW(find, &data));
    FindClose(find);
    return found;
}
'@
$win = Replace-LiteralOnce $win 'bool RunMoveTransaction(const std::vector<MovePair>& moves,std::wstring& error){' ($exactNameHelper + $nl + 'bool RunMoveTransaction(const std::vector<MovePair>& moves,std::wstring& error){') "exact on-disk filename verification helper"

$oldCommitLoop = '    for(auto&s:st){if(!MoveFileExW(s.temp.c_str(),s.to.c_str(),MOVEFILE_WRITE_THROUGH)){error=L"새 파일명 적용에 실패했습니다. 변경을 원상 복구합니다. 오류 코드: "+std::to_wstring(GetLastError());for(auto&x:st)if(x.committed)MoveFileExW(x.to.c_str(),x.temp.c_str(),MOVEFILE_WRITE_THROUGH);for(auto it=st.rbegin();it!=st.rend();++it)if(fs::exists(it->temp))MoveFileExW(it->temp.c_str(),it->from.c_str(),MOVEFILE_WRITE_THROUGH);return false;}s.committed=true;}'
$newCommitLoop = @'
    for (auto& s : st) {
        if (!MoveFileExW(s.temp.c_str(), s.to.c_str(), MOVEFILE_WRITE_THROUGH)) {
            error = L"새 파일명 적용에 실패했습니다. 변경을 원상 복구합니다. 오류 코드: " + std::to_wstring(GetLastError());
            for (auto& x : st) if (x.committed) MoveFileExW(x.to.c_str(), x.temp.c_str(), MOVEFILE_WRITE_THROUGH);
            for (auto it = st.rbegin(); it != st.rend(); ++it)
                if (fs::exists(it->temp)) MoveFileExW(it->temp.c_str(), it->from.c_str(), MOVEFILE_WRITE_THROUGH);
            return false;
        }
        s.committed = true;
        if (!HasExactFilenameOnDisk(s.to)) {
            error = L"파일 시스템이 요청한 파일명(대소문자 포함)을 실제로 반영하지 않았습니다. 변경을 원상 복구합니다: " + s.to;
            for (auto& x : st) if (x.committed) MoveFileExW(x.to.c_str(), x.temp.c_str(), MOVEFILE_WRITE_THROUGH);
            for (auto it = st.rbegin(); it != st.rend(); ++it)
                if (fs::exists(it->temp)) MoveFileExW(it->temp.c_str(), it->from.c_str(), MOVEFILE_WRITE_THROUGH);
            return false;
        }
    }
'@
$win = Replace-LiteralOnce $win $oldCommitLoop $newCommitLoop.TrimEnd() "verify exact filename after each final transaction move"

# Do not show every row as completed just because one or more files were renamed.
$oldState = '        std::wstring state = !preview.error.empty() ? L"오류" :' + $nl +
            '            (g.previewApplied ? L"변경 완료" : (preview.changed ? L"변경 예정" : L"변경 없음"));'
$newState = '        std::wstring state = !preview.error.empty() ? L"오류" :' + $nl +
            '            (preview.applied ? L"변경 완료" : (preview.changed ? L"변경 예정" : L"변경 없음"));'
$win = Replace-LiteralOnce $win $oldState $newState "per-file completion status"

$oldCaseStart = 'void ApplyCaseModeToPreview(PreviewResult& preview, int mode) {' + $nl +
                '    if (!preview.error.empty()) return;'
$newCaseStart = 'void ApplyCaseModeToPreview(PreviewResult& preview, int mode) {' + $nl +
                '    preview.applied = false;' + $nl +
                '    if (!preview.error.empty()) return;'
$win = Replace-LiteralOnce $win $oldCaseStart $newCaseStart "reset applied state when preview is recalculated"

$oldApplyState = 'if(p.changed){p.originalPath=p.proposedPath;p.changed=false;}'
$newApplyState = 'if(p.changed){p.applied=true;p.originalPath=p.proposedPath;p.changed=false;}'
$win = Replace-LiteralOnce $win $oldApplyState $newApplyState "mark only the file that was actually renamed as applied"

foreach ($required in @(
    'bool HasExactFilenameOnDisk(const std::wstring& fullPath)',
    'FindFirstFileW(searchPattern.c_str(), &data)',
    'if (!HasExactFilenameOnDisk(s.to))',
    'preview.applied ? L"변경 완료"',
    'preview.applied = false;',
    'p.applied=true'
)) {
    if (!$win.Contains($required)) { throw "Required 0.1.22 Apply verification code is missing: $required" }
}
if ($win.Contains('(g.previewApplied ? L"변경 완료"')) {
    throw "The old batch-wide completion label is still being used for preview rows."
}
Write-Text $winPath $win

# Bump product metadata and keep the already-tested matching engine unchanged.
$validatorPath = Join-Path $SourceRoot "tests/validate-package.py"
$validator = Read-Text $validatorPath
$validator = $validator.Replace("0.1.21", "0.1.22")
Write-Text $validatorPath $validator

$cmakePath = Join-Path $SourceRoot "CMakeLists.txt"
$cmake = Read-Text $cmakePath
$cmake = Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.21 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.22 LANGUAGES CXX)' "CMake product version"
Write-Text $cmakePath $cmake

$issPath = Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss '#define ProductVersion "0.1.21"' '#define ProductVersion "0.1.22"' "installer product version"
$iss = Replace-LiteralOnce $iss 'VersionInfoVersion=0.1.21.0' 'VersionInfoVersion=0.1.22.0' "Windows file version"
Write-Text $issPath $iss

$guidePath = Join-Path $SourceRoot "packaging/사용안내.txt"
if (Test-Path -LiteralPath $guidePath) {
    $guide = Read-Text $guidePath
    $guide += $nl + "23. 파일 이름 변경 후 파일 시스템에서 실제 파일명의 대소문자까지 확인합니다. 확인되지 않으면 성공으로 집계하지 않고 오류를 표시하며, 변경 완료 표시는 실제로 변경된 파일 행에만 적용됩니다." + $nl
    Write-Text $guidePath $guide
}
$readmePath = Join-Path $SourceRoot "README.md"
if (Test-Path -LiteralPath $readmePath) {
    $readme = Read-Text $readmePath
    $readme += $nl + "## 0.1.22" + $nl + $nl +
      "- Verify the exact case-preserved filename from the parent directory after each committed move." + $nl +
      "- Do not count a move as successful when the file system did not persist the requested filename casing." + $nl +
      "- Show 완료 only on preview rows that were actually renamed; unchanged rows remain 변경 없음." + $nl
    Write-Text $readmePath $readme
}
$changelog = @'
RenameLite 0.1.22
- Verify the exact case-preserved directory entry after each final file move.
- Roll back the transaction and show an error if the filesystem reports success but does not persist the requested filename casing.
- Track actual completion per preview row; unchanged files are no longer marked as renamed when another file in the batch changes.
- Keep the existing case-only literal matcher and two-stage temporary rename flow.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.22.txt") $changelog
Write-Output "Applied RenameLite 0.1.22 exact filename verification and per-file completion accounting."
