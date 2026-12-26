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
$oldMessage='MessageBoxW(g.window,(std::to_wstring(moves.size())+L"개 파일의 이름을 변경했습니다.\r\n되돌리기 버튼으로 복원할 수 있습니다.").c_str(),L"완료",MB_OK|MB_ICONINFORMATION);'
$newMessage='MessageBoxW(g.window,(std::wstring(L"RenameLite 0.1.23\r\n")+std::to_wstring(moves.size())+L"개 파일의 이름을 변경했고, 요청한 대소문자가 디스크에 기록된 것을 확인했습니다.\r\n되돌리기 버튼으로 복원할 수 있습니다.").c_str(),L"완료 - RenameLite 0.1.23",MB_OK|MB_ICONINFORMATION);'
$win=Replace-LiteralOnce $win $oldMessage $newMessage "versioned and truthful Apply completion dialog"

# Fail closed when a future patch accidentally reverts the runtime confirmation text.
if(!$win.Contains('RenameLite 0.1.23') -or
   !$win.Contains('요청한 대소문자가 디스크에 기록된 것을 확인했습니다.') -or
   !$win.Contains('완료 - RenameLite 0.1.23')) {
    throw "The 0.1.23 build marker and exact-case confirmation are missing from the Apply success dialog."
}
Write-Text $winPath $win

$validatorPath=Join-Path $SourceRoot "tests/validate-package.py"
$validator=Read-Text $validatorPath
$validator=$validator.Replace("0.1.22","0.1.23")
$validator += $nl + @'
check('L"RenameLite 0.1.23\\r\\n"' in win and
      'L"요청한 대소문자가 디스크에 기록된 것을 확인했습니다.' in win and
      'L"완료 - RenameLite 0.1.23"' in win,
      "Apply success dialog identifies the running 0.1.23 binary and states exact-case disk verification")
'@ + $nl
Write-Text $validatorPath $validator

$cmakePath=Join-Path $SourceRoot "CMakeLists.txt"
$cmake=Read-Text $cmakePath
$cmake=Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.22 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.23 LANGUAGES CXX)' "CMake version"
Write-Text $cmakePath $cmake

$issPath=Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss=Read-Text $issPath
$iss=Replace-LiteralOnce $iss '#define ProductVersion "0.1.22"' '#define ProductVersion "0.1.23"' "installer version"
$iss=Replace-LiteralOnce $iss 'VersionInfoVersion=0.1.22.0' 'VersionInfoVersion=0.1.23.0' "Windows file version"
Write-Text $issPath $iss

$guidePath=Join-Path $SourceRoot "packaging/사용안내.txt"
if(Test-Path -LiteralPath $guidePath){
  $guide=Read-Text $guidePath
  $guide += $nl + "24. 적용 완료 창에 실행 중인 프로그램 버전(RenameLite 0.1.23)을 표시합니다. 표시된 버전이 없으면 이전 실행 프로세스가 작업을 처리하고 있을 수 있습니다." + $nl
  Write-Text $guidePath $guide
}
$readmePath=Join-Path $SourceRoot "README.md"
if(Test-Path -LiteralPath $readmePath){
  $readme=Read-Text $readmePath
  $readme += $nl + "## 0.1.23" + $nl + $nl +
    "- Display an explicit 0.1.23 build marker in the Apply completion dialog so an older single-instance process can be distinguished." + $nl +
    "- State that the requested filename casing was verified on disk before showing the successful completion dialog." + $nl
  Write-Text $readmePath $readme
}
$changelog=@'
RenameLite 0.1.23
- Display the running executable version in the Apply completion dialog.
- State that requested filename casing was verified on disk before reporting successful completion.
- Use a mixed-case source fixture (Moon) in Windows GUI case-only rename tests.
- Reject no-op test expectations and assert that the exact original directory entry disappears after Apply.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.23.txt") $changelog
Write-Output "Applied RenameLite 0.1.23: explicit build identity and truthful case-verification completion message."
