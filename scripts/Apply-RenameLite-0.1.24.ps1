param([Parameter(Mandatory=$true)][string]$SourceRoot)
$ErrorActionPreference = 'Stop'
$utf8 = [System.Text.UTF8Encoding]::new($false)
$nl = [string][char]10

function Read-Text([string]$Path) {
    return [System.IO.File]::ReadAllText($Path).Replace(([string][char]13)+([string][char]10),$nl).Replace([string][char]13,$nl)
}
function Write-Text([string]$Path,[string]$Text) {
    $Text=$Text.Replace(([string][char]13)+([string][char]10),$nl).Replace([string][char]13,$nl)
    [System.IO.File]::WriteAllText($Path,$Text,$utf8)
}
function Replace-LiteralOnce([string]$Text,[string]$Old,[string]$New,[string]$Label) {
    $count=([regex]::Matches($Text,[regex]::Escape($Old))).Count
    if($count -ne 1){throw "$Label expected exactly one source match, found $count."}
    return $Text.Replace($Old,$New)
}

$winPath=Join-Path $SourceRoot "src/win/RenameLiteWin.cpp"
$win=Read-Text $winPath

# SHChangeNotify is declared by the Windows Shell headers and implemented by Shell32.
if(!$win.Contains('#include <shlobj.h>')) {
    $windowsIncludes=[regex]::Matches($win,'(?im)^[ \t]*#include\s+[<"]windows\.h[>"][ \t]*$')
    if($windowsIncludes.Count -ne 1) {
        throw "Expected exactly one Windows.h include to anchor the Shell API header; found $($windowsIncludes.Count)."
    }
    $includeLine=$windowsIncludes[0].Value
    $win=$win.Replace($includeLine,$includeLine+$nl+'#include <shlobj.h>')
}
# Resolve SHChangeNotify dynamically through Shell32.dll to avoid import-library
# or header declaration conflicts in the host project.

# The exact 0.1.22 final-commit loop is retained. Notifications are appended
# after every destination has passed exact-case verification, so a transaction
# that rolls back never tells Explorer that an uncommitted rename succeeded.
# Insert immediately before the first success return after the exact-name checks.
# There may be an earlier return true for an empty transaction; skip it.
$notifyBlock = @'
    // Notify Windows Explorer only after the complete transaction has committed.
    using ShellChangeNotifyFunction = void (WINAPI*)(LONG, UINT, LPCVOID, LPCVOID);
    HMODULE shell32Module = LoadLibraryW(L"shell32.dll");
    if (shell32Module) {
        const auto shellChangeNotify = reinterpret_cast<ShellChangeNotifyFunction>(
            GetProcAddress(shell32Module, "SHChangeNotify"));
        if (shellChangeNotify) {
            for (const auto& stage : st) {
                shellChangeNotify(
                    SHCNE_RENAMEITEM,
                    SHCNF_PATHW | SHCNF_FLUSHNOWAIT,
                    static_cast<LPCVOID>(stage.from.c_str()),
                    static_cast<LPCVOID>(stage.to.c_str()));
            }
        }
        FreeLibrary(shell32Module);
    }
'@
$transactionStart=$win.IndexOf('bool RunMoveTransaction(')
$verifyIndex=$win.IndexOf('if (!HasExactFilenameOnDisk(s.to))',$transactionStart)
if($transactionStart -lt 0 -or $verifyIndex -lt $transactionStart) {
    throw "Could not locate the exact-case verification inside RunMoveTransaction."
}
$successReturnIndex=$win.IndexOf('return true;',$verifyIndex)
if($successReturnIndex -lt $verifyIndex) {
    throw "Could not locate the successful transaction return after exact-case verification."
}
$returnLineStart=$win.LastIndexOf($nl,$successReturnIndex)
if($returnLineStart -lt $verifyIndex) {
    throw "The successful transaction return is not on its own line."
}
$returnLineStart++
$returnIndent=$win.Substring($returnLineStart,$successReturnIndex-$returnLineStart)
if($returnIndent -notmatch '^[ \t]*$') {
    throw "The successful transaction return line contains unexpected preceding code."
}
if($win.Contains('SHChangeNotify(')) {
    throw "A Shell notification call already exists; refusing to insert a duplicate."
}
$win=$win.Insert($returnLineStart,$nl+$notifyBlock.TrimEnd()+$nl)

# Advance the visible build marker while preserving the existing disk-verification wording.
$oldMessage='MessageBoxW(g.window,(std::wstring(L"RenameLite 0.1.23\r\n")+std::to_wstring(moves.size())+L"개 파일의 이름을 변경했고, 요청한 대소문자가 디스크에 기록된 것을 확인했습니다.\r\n되돌리기 버튼으로 복원할 수 있습니다.").c_str(),L"완료 - RenameLite 0.1.23",MB_OK|MB_ICONINFORMATION);'
$newMessage='MessageBoxW(g.window,(std::wstring(L"RenameLite 0.1.24\r\n")+std::to_wstring(moves.size())+L"개 파일의 이름을 변경했고, 요청한 대소문자가 디스크에 기록된 것을 확인했습니다.\r\nWindows 탐색기에 변경 사항을 통지했습니다.\r\n되돌리기 버튼으로 복원할 수 있습니다.").c_str(),L"완료 - RenameLite 0.1.24",MB_OK|MB_ICONINFORMATION);'
$win=Replace-LiteralOnce $win $oldMessage $newMessage "0.1.24 completion dialog and Shell notification status"

foreach($required in @(
    '#include <shlobj.h>',
    'using ShellChangeNotifyFunction = void (WINAPI*)(LONG, UINT, LPCVOID, LPCVOID);',
    'LoadLibraryW(L"shell32.dll")',
    'GetProcAddress(shell32Module, "SHChangeNotify")',
    'shellChangeNotify(',
    'SHCNE_RENAMEITEM',
    'SHCNF_PATHW | SHCNF_FLUSHNOWAIT',
    'stage.from.c_str()',
    'stage.to.c_str()',
    'L"완료 - RenameLite 0.1.24"'
)) {
    if(!$win.Contains($required)){throw "Required 0.1.24 Windows Shell notification code is missing: $required"}
}
if(([regex]::Matches($win,'GetProcAddress\(shell32Module, "SHChangeNotify"\)')).Count -ne 1) {
    throw "Expected one transaction-level Shell notification resolver."
}
Write-Text $winPath $win

# Keep all package metadata and the internal package validator in sync.
$validatorPath=Join-Path $SourceRoot "tests/validate-package.py"
$validator=Read-Text $validatorPath
if(!$validator.Contains("0.1.23")){throw "The 0.1.23 package validator version marker was not found."}
$validator=$validator.Replace("0.1.23","0.1.24")
Write-Text $validatorPath $validator

$cmakePath=Join-Path $SourceRoot "CMakeLists.txt"
$cmake=Read-Text $cmakePath
$cmake=Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.23 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.24 LANGUAGES CXX)' "CMake product version"
Write-Text $cmakePath $cmake

$issPath=Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss=Read-Text $issPath
$iss=Replace-LiteralOnce $iss '#define ProductVersion "0.1.23"' '#define ProductVersion "0.1.24"' "installer product version"
$iss=Replace-LiteralOnce $iss 'VersionInfoVersion=0.1.23.0' 'VersionInfoVersion=0.1.24.0' "Windows file version"
Write-Text $issPath $iss

$guidePath=Join-Path $SourceRoot "packaging/사용안내.txt"
if(Test-Path -LiteralPath $guidePath){
    $guide=Read-Text $guidePath
    $guide += $nl + "25. 파일 이름 변경 및 실제 파일명 검증이 모두 성공한 뒤 Windows Shell에 이전 경로와 새 경로를 통지합니다. 따라서 Windows 탐색기가 변경된 파일명을 즉시 반영하도록 유도하며, 롤백되는 실패 트랜잭션은 통지하지 않습니다." + $nl
    Write-Text $guidePath $guide
}
$readmePath=Join-Path $SourceRoot "README.md"
if(Test-Path -LiteralPath $readmePath){
    $readme=Read-Text $readmePath
    $readme += $nl + "## 0.1.24" + $nl + $nl +
      "- Notify Windows Shell of each completed file rename with SHChangeNotify after the full transaction succeeds." + $nl +
      "- Do not emit Shell notifications for intermediate temporary moves or transactions that roll back." + $nl
    Write-Text $readmePath $readme
}
$changelog=@'
RenameLite 0.1.24
- Notify Windows Shell after all file moves have committed and exact destination names have been verified.
- Send SHCNE_RENAMEITEM with the original and final full paths so Explorer can refresh without manual F5.
- Do not notify Shell about temporary staging paths or failed transactions that are rolled back.
- Keep the existing case-only matcher, two-stage move transaction, and exact on-disk verification unchanged.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.24.txt") $changelog

Write-Output "Applied RenameLite 0.1.24: post-commit Windows Shell rename notifications."
