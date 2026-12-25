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

# Keep saved rules, but never auto-select one when the program opens.
# ShowRule() already clears both editor controls and disables them when selectedRule is -1.
$winPath = Join-Path $SourceRoot "src/win/RenameLiteWin.cpp"
$win = Read-Text $winPath
$win = Replace-RegexOnce $win '(?m)^\s*g\.selectedRule = g\.ruleData\.empty\(\) \? -1 : 0;$' '    g.selectedRule = -1;' "start with no selected saved rule"
if (!$win.Contains('    g.selectedRule = -1;')) { throw "Startup rule selection was not cleared." }
Write-Text $winPath $win

# Route list-box notifications by the actual sender HWND rather than its numeric ID.
# This guarantees a rule selection is recognized after startup deliberately clears selection.
$win = Read-Text $winPath
$win = Replace-LiteralOnce $win 'if (id == RL_ID_RULES && code == LBN_SELCHANGE)' 'if (reinterpret_cast<HWND>(lp) == g.rules && code == LBN_SELCHANGE)' "identify saved-rule selection by sender window"
$win = Replace-LiteralOnce $win 'if (id == RL_ID_RULES && code == LBN_DBLCLK)' 'if (reinterpret_cast<HWND>(lp) == g.rules && code == LBN_DBLCLK)' "identify saved-rule double-click by sender window"
if (!$win.Contains('reinterpret_cast<HWND>(lp) == g.rules && code == LBN_SELCHANGE') -or
    !$win.Contains('reinterpret_cast<HWND>(lp) == g.rules && code == LBN_DBLCLK')) {
    throw "Saved-rule list notifications are not routed by their actual sender window."
}
Write-Text $winPath $win

# Remove the 0.1.14 temporary-copy mechanism. The existing app-data file must remain
# in %LOCALAPPDATA%\RenameLite while only the old program directory is replaced.
$issPath = Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss = Read-Text $issPath
$iss = Replace-RegexOnce $iss '(?s)function BackupRenameLiteUserData\(\): Boolean;.*?(?=function InitializeSetup\(\): Boolean;)' '' "remove external user-data backup and restore functions"
$iss = Replace-RegexOnce $iss '(?m)^[ \t]*UserDataBackupCreated: Boolean;[ \t]*\r?\n' '' "remove temporary-backup state"
$iss = Replace-RegexOnce $iss '(?s)\r?\n  if not BackupRenameLiteUserData\(\) then\r?\n  begin\r?\n.*?\r?\n  end;\r?\n\r?\n(?=  if not RunPreviousRenameLiteUninstaller\(HKLM)' ($nl + $nl) "remove pre-uninstall backup call"
$iss = Replace-RegexOnce $iss '(?m)^[ \t]*if CurStep = ssPostInstall then\r?\n[ \t]*RestoreRenameLiteUserData\(\);[ \t]*\r?\n' '' "remove post-install restoration call"

$directCleanup = @'
function NormalizeRenameLiteInstallPath(const Value: String): String;
begin
  Result := Trim(Value);
  while (Length(Result) > 3) and (Result[Length(Result)] = '\') do
    Delete(Result, Length(Result), 1);
end;

function RunPreviousRenameLiteUninstaller(RootKey: Integer; const ScopeName: String): Boolean;
var
  InstallDirectory, ExpectedDirectory: String;
begin
  Result := True;
  if not RegKeyExists(RootKey, RenameLiteUninstallKey) then
    Exit;

  InstallDirectory := '';
  if not RegQueryStringValue(RootKey, RenameLiteUninstallKey, 'InstallLocation', InstallDirectory) or
     (Trim(InstallDirectory) = '') then
  begin
    if RootKey = HKLM then
      InstallDirectory := 'C:\Program Files\RenameLite'
    else
      InstallDirectory := ExpandConstant('{localappdata}\Programs\RenameLite');
    Log('Old ' + ScopeName + ' entry has no InstallLocation; using the known default install directory.');
  end;

  if RootKey = HKLM then
    ExpectedDirectory := 'C:\Program Files\RenameLite'
  else
    ExpectedDirectory := ExpandConstant('{localappdata}\Programs\RenameLite');

  InstallDirectory := NormalizeRenameLiteInstallPath(InstallDirectory);
  ExpectedDirectory := NormalizeRenameLiteInstallPath(ExpectedDirectory);
  if CompareText(InstallDirectory, ExpectedDirectory) <> 0 then
  begin
    Log('Refusing to delete an unexpected old ' + ScopeName + ' install directory: ' + InstallDirectory);
    Result := False;
    Exit;
  end;

  { Delete only the application directory. User settings live in a separate
    LocalAppData folder and are deliberately never copied, removed or rewritten. }
  if DirExists(InstallDirectory) then
  begin
    if not DelTree(InstallDirectory, True, True, True) then
    begin
      Log('Could not remove the previous ' + ScopeName + ' application directory: ' + InstallDirectory);
      Result := False;
      Exit;
    end;
  end;

  if RegKeyExists(RootKey, RenameLiteUninstallKey) and
     (not RegDeleteKeyIncludingSubkeys(RootKey, RenameLiteUninstallKey)) then
  begin
    Log('Could not remove the previous ' + ScopeName + ' uninstall registration.');
    Result := False;
    Exit;
  end;

  Log('Removed the previous ' + ScopeName + ' application directory and registration without running its uninstaller. Existing user data was left in place.');
end;

'@
$iss = Replace-RegexOnce $iss '(?s)function RunPreviousRenameLiteUninstaller\(RootKey: Integer; const ScopeName: String\): Boolean;.*?(?=function InitializeSetup\(\): Boolean;)' $directCleanup "replace legacy uninstaller execution with safe application-folder cleanup"
$iss = $iss.Replace("RunPreviousRenameLiteUninstaller", "RemovePreviousRenameLiteInstall")
if ($iss.Contains("RunPreviousRenameLiteUninstaller") -or $iss.Contains("BackupRenameLiteUserData") -or $iss.Contains("RestoreRenameLiteUserData") -or
    $iss.Contains("RenameLiteUpdateBackup") -or $iss.Contains("UserDataBackupCreated")) {
    throw "The old external backup-folder mechanism remains in the installer script."
}
if (!$iss.Contains("DelTree(InstallDirectory, True, True, True)") -or
    !$iss.Contains("RegDeleteKeyIncludingSubkeys") -or
    $iss.Contains("ShellExec('runas', ExePath") -or
    $iss.Contains("Exec(ExePath")) {
    throw "The in-place settings-preserving cleanup implementation is incomplete or still runs the old uninstaller."
}
Write-Text $issPath $iss

# Update regression assertions for startup-empty editors and in-place settings preservation.
$validatorPath = Join-Path $SourceRoot "tests/validate-package.py"
$validator = Read-Text $validatorPath
$validator = $validator.Replace("0.1.15", "0.1.16")
$replacementMigrationCheck = @'
check("RemovePreviousRenameLiteInstall" in installer and "InitializeSetup()" in installer and
      "RemovePreviousRenameLiteInstall(HKLM" in installer and "RemovePreviousRenameLiteInstall(HKCU" in installer and
      "DelTree(InstallDirectory, True, True, True)" in installer and
      "Exec(ExePath" not in installer and "ShellExec('runas', ExePath" not in installer,
      "installer removes only known legacy app folders and registry entries without invoking old uninstallers")
'@
$validator = Replace-RegexOnce $validator '(?s)check\("RunPreviousRenameLiteUninstaller" in installer and "InitializeSetup\(\)" in installer and\s*"RunPreviousRenameLiteUninstaller\(HKLM" in installer and "RunPreviousRenameLiteUninstaller\(HKCU" in installer,\s*"installer removes legacy all-users and per-user installations before reinstalling"\)' $replacementMigrationCheck "update legacy-install validator for in-place settings preservation"
$replacementDataCheck = @'
check("RemovePreviousRenameLiteInstall" in installer and "DelTree(InstallDirectory, True, True, True)" in installer and
      "BackupRenameLiteUserData" not in installer and "RestoreRenameLiteUserData" not in installer and
      "UserDataBackupCreated" not in installer and "RenameLiteUpdateBackup" not in installer and
      "RestoreRenameLiteUserData()" not in installer,
      "user regex/settings data remains in its original AppData file without a backup folder or restore cycle")
'@
$validator = Replace-RegexOnce $validator '(?s)check\("BackupRenameLiteUserData" in installer.*?"existing regex/settings data is backed up before old uninstall and restored after installation"\)' $replacementDataCheck "replace obsolete backup-folder static assertion"
$checks = @'
check("reinterpret_cast<HWND>(lp) == g.rules && code == LBN_SELCHANGE" in win and
      "reinterpret_cast<HWND>(lp) == g.rules && code == LBN_DBLCLK" in win,
      "saved-rule selection and double-click notifications are routed by the actual list control handle")
check("g.selectedRule = -1;" in win and "g.selectedRule = g.ruleData.empty() ? -1 : 0;" not in win,
      "saved regex rules are retained but no rule is auto-selected, leaving both editor fields empty at startup")
check("RemovePreviousRenameLiteInstall" in installer and "DelTree(InstallDirectory, True, True, True)" in installer and
      "RegDeleteKeyIncludingSubkeys" in installer and
      "BackupRenameLiteUserData" not in installer and "RestoreRenameLiteUserData" not in installer and
      "RenameLiteUpdateBackup" not in installer and "UserDataBackupCreated" not in installer and
      "Exec(ExePath" not in installer and "ShellExec('runas', ExePath" not in installer,
      "update replaces only known legacy program folders and registrations without running an uninstaller or copying user data")
'@
if ($validator.Contains("saved regex rules are retained but no rule is auto-selected")) {
    throw "The 0.1.16 regression checks already exist."
}
$validator = $validator.TrimEnd() + $nl + $nl + $checks + $nl +
    'print("All RenameLite 0.1.16 startup and in-place update checks passed.")'
Write-Text $validatorPath $validator

$cmakePath = Join-Path $SourceRoot "CMakeLists.txt"
$cmake = Read-Text $cmakePath
$cmake = Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.15 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.16 LANGUAGES CXX)' "CMake product version"
Write-Text $cmakePath $cmake

$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss '#define ProductVersion "0.1.15"' '#define ProductVersion "0.1.16"' "installer product version"
$iss = Replace-LiteralOnce $iss 'VersionInfoVersion=0.1.15.0' 'VersionInfoVersion=0.1.16.0' "Windows file version"
Write-Text $issPath $iss

$guidePath = Join-Path $SourceRoot "packaging/사용안내.txt"
$guide = Read-Text $guidePath
$guide = $guide.Replace("0.1.15", "0.1.16")
$oldGuide = '13. 업데이트 설치 전에 %LOCALAPPDATA%\RenameLite\RenameLite.dat 를 별도 백업 위치에 보관하고, 설치 후 복원하므로 저장된 정규식과 사용자 설정을 유지합니다.'
$newGuide = '13. 업데이트 시 기존 프로그램 폴더와 제거 등록만 정리합니다. 저장된 정규식과 설정은 %LOCALAPPDATA%\RenameLite\RenameLite.dat 원래 위치에 그대로 유지하며 별도 백업 폴더를 만들지 않습니다.'
if ($guide.Contains($oldGuide)) { $guide = $guide.Replace($oldGuide, $newGuide) }
elseif (!$guide.Contains($newGuide)) { throw "Could not update the previous backup explanation in the Korean guide." }
$guide += $nl + "16. 프로그램을 실행하면 저장된 정규식 규칙은 유지되지만 '검색 패턴'과 '바꿀 내용' 입력란은 비어 있고, 규칙을 선택하면 해당 내용이 표시됩니다."
Write-Text $guidePath $guide

$readmePath = Join-Path $SourceRoot "README.md"
if (Test-Path $readmePath) {
    $readme = Read-Text $readmePath
    $readme = $readme.Replace("0.1.15", "0.1.16")
    $readme = $readme.Replace('- 업데이트 전 %LOCALAPPDATA%\RenameLite\RenameLite.dat를 별도 백업 폴더에 보관하고 새 설치 후 복원합니다.',
        '- 업데이트 시 기존 프로그램 폴더와 제거 등록만 정리합니다. %LOCALAPPDATA%\RenameLite\RenameLite.dat는 원래 위치에서 그대로 유지하며 별도 백업 폴더를 만들지 않습니다.')
    $readme += $nl + "## 0.1.16" + $nl + $nl +
      "- 프로그램 시작 시 저장된 정규식 규칙을 자동 선택하지 않아 '검색 패턴'과 '바꿀 내용' 입력란이 비어 있습니다. 규칙 데이터는 그대로 유지됩니다." + $nl +
      "- 업데이트 시 이전 제거 프로그램을 실행하지 않고 알려진 기존 설치 폴더와 레지스트리 등록만 정리합니다." + $nl +
      "- 사용자 데이터는 %LOCALAPPDATA%\RenameLite\RenameLite.dat 원래 위치에 계속 남으며 RenameLiteUpdateBackup 폴더를 생성하지 않습니다." + $nl
    Write-Text $readmePath $readme
}

$changelog = @'
RenameLite 0.1.16
- Start with no saved rule selected, keeping "검색 패턴" and "바꿀 내용" empty until the user selects a rule.
- Keep the saved regex/rule collection loaded and available; no saved data is reset.
- Route saved-rule list notifications by their HWND so selecting a rule reliably repopulates the editor fields.
- Stop launching legacy uninstallers during upgrades because earlier uninstallers can delete the user-data file.
- Remove only the known old application directories and their uninstall registry entries.
- Leave %LOCALAPPDATA%\RenameLite\RenameLite.dat in place; do not create RenameLiteUpdateBackup or copy/restore the settings file.
- Add Windows GUI and installer smoke checks for empty startup fields, preserved in-place settings, old-folder cleanup and no legacy-uninstaller execution.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.16.txt") $changelog

Write-Output "Applied RenameLite 0.1.16: empty startup editors and in-place user-data preservation without an external backup folder."
