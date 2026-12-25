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

# Native combo-box: keep all five options inside the drop-down list's actual height.
$winPath = Join-Path $SourceRoot "src/win/RenameLiteWin.cpp"
$win = Read-Text $winPath
# Use a fixed-height drop-down list. CBS_NOINTEGRALHEIGHT disables CB_SETMINVISIBLE,
# so the visible list height is controlled directly by the combo's 160px height.
$win = Replace-LiteralOnce $win 'CBS_DROPDOWNLIST | WS_VSCROLL | WS_TABSTOP' 'CBS_DROPDOWNLIST | CBS_NOINTEGRALHEIGHT | WS_VSCROLL | WS_TABSTOP' "explicit case-mode drop-down list sizing"
$win = Replace-LiteralOnce $win 'MoveWindow(g.caseMode, rightX, y + 58, 300, 30, TRUE);' 'MoveWindow(g.caseMode, rightX, y + 58, 320, 160, TRUE);' "five-row case-mode popup height"
$win = Replace-LiteralOnce $win '    SendMessageW(g.caseMode, CB_SETMINVISIBLE, 5, 0);' '' "remove incompatible minimum-visible message"
if ($win.Contains('SendMessageW(g.caseMode, CB_SETMINVISIBLE')) {
    throw "CB_SETMINVISIBLE must not be combined with CBS_NOINTEGRALHEIGHT."
}
Write-Text $winPath $win

# Restore machine-wide Program Files installation and preserve the user's real regex/settings database.
$issPath = Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss 'DefaultDirName={localappdata}\Programs\RenameLite' 'DefaultDirName=C:\Program Files\RenameLite' "machine-wide Program Files directory"
$iss = Replace-LiteralOnce $iss 'PrivilegesRequired=lowest' 'PrivilegesRequired=admin' "administrator requirement for Program Files"

$backupFunctions = @'
function BackupRenameLiteUserData(): Boolean;
var
  SourcePath, BackupDirectory, BackupPath: String;
begin
  Result := True;
  UserDataBackupCreated := False;
  SourcePath := ExpandConstant('{localappdata}\RenameLite\RenameLite.dat');
  BackupDirectory := ExpandConstant('{localappdata}\RenameLiteUpdateBackup');
  BackupPath := BackupDirectory + '\RenameLite.dat';

  if not FileExists(SourcePath) then
  begin
    Log('No existing RenameLite user data file was found; update backup is not needed.');
    Exit;
  end;

  if not ForceDirectories(BackupDirectory) then
  begin
    Log('Could not create the RenameLite user-data backup directory.');
    Result := False;
    Exit;
  end;

  if not FileCopy(SourcePath, BackupPath, False) then
  begin
    Log('Could not back up RenameLite.dat; aborting before old installation removal.');
    Result := False;
    Exit;
  end;

  UserDataBackupCreated := True;
  Log('Backed up RenameLite.dat before running the previous uninstaller.');
end;

procedure RestoreRenameLiteUserData();
var
  DestinationPath, BackupPath: String;
begin
  if not UserDataBackupCreated then
    Exit;

  DestinationPath := ExpandConstant('{localappdata}\RenameLite\RenameLite.dat');
  BackupPath := ExpandConstant('{localappdata}\RenameLiteUpdateBackup\RenameLite.dat');

  if not ForceDirectories(ExtractFileDir(DestinationPath)) then
  begin
    Log('ERROR: Could not recreate the RenameLite user-data directory.');
    MsgBox('기존 정규식 설정을 복원할 폴더를 만들지 못했습니다.' + #13#10 +
           '백업 파일은 다음 위치에 보존되어 있습니다:' + #13#10 + BackupPath,
           mbError, MB_OK);
    Abort;
  end;

  if not FileCopy(BackupPath, DestinationPath, False) then
  begin
    Log('ERROR: Could not restore RenameLite.dat after installation.');
    MsgBox('기존 정규식 설정을 복원하지 못했습니다.' + #13#10 +
           '백업 파일은 삭제하지 않고 다음 위치에 보존했습니다:' + #13#10 + BackupPath,
           mbError, MB_OK);
    Abort;
  end;

  Log('Restored RenameLite.dat after the new application files were installed.');
end;

'@
$iss = Replace-LiteralOnce $iss 'function InitializeSetup(): Boolean;' ($backupFunctions + 'function InitializeSetup(): Boolean;') "add user-data backup and restore functions"

$varAnchor = 'var' + $nl + '  LegacyDataPage: TInputFileWizardPage;'
$iss = Replace-LiteralOnce $iss $varAnchor ($varAnchor + $nl + '  UserDataBackupCreated: Boolean;') "installer data-backup state"

$setupStart = '  Result := False;' + $nl + $nl + "  if not RunPreviousRenameLiteUninstaller(HKLM, 'all-users') then"
$setupStartReplacement = '  Result := False;' + $nl + $nl +
    '  if not BackupRenameLiteUserData() then' + $nl +
    '  begin' + $nl +
    '    MsgBox(''기존 정규식 및 사용자 설정을 안전하게 백업하지 못해 업데이트를 중단했습니다.'', mbError, MB_OK);' + $nl +
    '    Exit;' + $nl +
    '  end;' + $nl + $nl +
    "  if not RunPreviousRenameLiteUninstaller(HKLM, 'all-users') then"
$iss = Replace-LiteralOnce $iss $setupStart $setupStartReplacement "backup user settings before uninstalling the previous version"

$eventPattern = '(?m)^procedure CurStepChanged\(CurStep: TSetupStep\);'
$eventMatches = [regex]::Matches($iss, $eventPattern)
$restoreCall = '  if CurStep = ssPostInstall then' + $nl + '    RestoreRenameLiteUserData();' + $nl
if ($eventMatches.Count -gt 1) {
    throw "The installer contains multiple CurStepChanged handlers; refusing to overwrite existing setup logic."
}
if ($eventMatches.Count -eq 1) {
    $eventStart = $eventMatches[0].Index
    $remaining = $iss.Substring($eventStart + $eventMatches[0].Length)
    $nextDeclaration = [regex]::Match($remaining, '(?m)^(?:procedure|function)\s+\w+')
    $boundary = if ($nextDeclaration.Success) { $eventStart + $eventMatches[0].Length + $nextDeclaration.Index } else { $iss.Length }
    $eventEnd = $iss.LastIndexOf('end;', $boundary - 1, $boundary - $eventStart)
    if ($eventEnd -lt $eventStart) { throw "Could not locate the end of the existing CurStepChanged handler." }
    $eventBody = $iss.Substring($eventStart, $eventEnd - $eventStart)
    if (!$eventBody.Contains('RestoreRenameLiteUserData')) {
        $iss = $iss.Insert($eventEnd, $restoreCall)
    }
} else {
    $curStepHandler = @'
procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
    RestoreRenameLiteUserData();
end;

'@
    $iss = Replace-LiteralOnce $iss 'procedure InitializeWizard();' ($curStepHandler + 'procedure InitializeWizard();') "add post-install settings restoration event"
}
if (([regex]::Matches($iss, 'procedure CurStepChanged\(CurStep: TSetupStep\);')).Count -ne 1) {
    throw "Installer CurStepChanged handler was not merged correctly."
}
Write-Text $issPath $iss

# Update static validator for version, machine-wide install scope, visible combo height and settings preservation.
$validatorPath = Join-Path $SourceRoot "tests/validate-package.py"
$validator = Read-Text $validatorPath
$validator = $validator.Replace("0.1.13", "0.1.14")

# Refresh the earlier 0.1.13 static check to match the explicit popup-height implementation.
$nativeComboDescription = "native five-item case conversion drop-down is present"
$nativeComboDescriptionIndex = $validator.IndexOf($nativeComboDescription)
if ($nativeComboDescriptionIndex -lt 0) { throw "Could not find the original native case-menu validation check." }
$nativeComboCheckStart = $validator.LastIndexOf("check(", $nativeComboDescriptionIndex)
$nativeComboCheckEnd = $validator.IndexOf(")", $nativeComboDescriptionIndex)
if ($nativeComboCheckStart -lt 0 -or $nativeComboCheckEnd -lt $nativeComboDescriptionIndex) { throw "Could not isolate the original native case-menu validation check." }
$newNativeComboCheck = 'check("RL_ID_CASE_MODE = 121" in win and "CBS_DROPDOWNLIST" in win and "CBS_NOINTEGRALHEIGHT" in win and "MoveWindow(g.caseMode, rightX, y + 58, 320, 160, TRUE)" in win and "CB_SETMINVISIBLE" not in win, "' + $nativeComboDescription + '")'
$validator = $validator.Substring(0, $nativeComboCheckStart) + $newNativeComboCheck + $validator.Substring($nativeComboCheckEnd + 1)
$validator = $validator.Replace('DefaultDirName={localappdata}\\\\Programs\\\\RenameLite', 'DefaultDirName=C:\\\\Program Files\\\\RenameLite')
$validator = $validator.Replace('PrivilegesRequired=lowest', 'PrivilegesRequired=admin')
$validator = $validator.Replace('installer defaults to a per-user installation without admin elevation', 'installer defaults to C:\\\\Program Files\\\\RenameLite with administrator elevation')
# Replace the older generic install-directory check with an exact assertion for the requested default.
$installPathDescription = "installer defaults specifically to the RenameLite program folder"
$descriptionIndex = $validator.IndexOf($installPathDescription)
if ($descriptionIndex -lt 0) { throw "Could not find the existing default install-directory assertion." }
$checkStart = $validator.LastIndexOf("check(", $descriptionIndex)
$checkEnd = $validator.IndexOf(")", $descriptionIndex)
if ($checkStart -lt 0 -or $checkEnd -lt $descriptionIndex) { throw "Could not isolate the default install-directory assertion." }
$newInstallPathCheck = "check(r'DefaultDirName=C:\Program Files\RenameLite' in installer, " + '"' + $installPathDescription + '"' + ")"
$validator = $validator.Substring(0, $checkStart) + $newInstallPathCheck + $validator.Substring($checkEnd + 1)

# Update the former per-user privilege assertion to require both Program Files and elevation.
$adminInstallDescription = 'installer defaults to C:\\\\Program Files\\\\RenameLite with administrator elevation'
$adminDescriptionIndex = $validator.IndexOf($adminInstallDescription)
if ($adminDescriptionIndex -lt 0) { throw "Could not find the administrator install-scope assertion." }
$adminCheckStart = $validator.LastIndexOf("check(", $adminDescriptionIndex)
$adminCheckEnd = $validator.IndexOf(")", $adminDescriptionIndex)
if ($adminCheckStart -lt 0 -or $adminCheckEnd -lt $adminDescriptionIndex) { throw "Could not isolate the administrator install-scope assertion." }
$newAdminInstallCheck = 'check(r''DefaultDirName=C:\Program Files\RenameLite'' in installer and "PrivilegesRequired=admin" in installer, "' + $adminInstallDescription + '")'
$validator = $validator.Substring(0, $adminCheckStart) + $newAdminInstallCheck + $validator.Substring($adminCheckEnd + 1)

$caseAndInstallChecks = @'
check("CBS_NOINTEGRALHEIGHT" in win and
      "MoveWindow(g.caseMode, rightX, y + 58, 320, 160, TRUE)" in win and
      "SendMessageW(g.caseMode, CB_SETMINVISIBLE" not in win,
      "case-mode drop-down uses an explicitly sized five-row popup list")
check(r"DefaultDirName=C:\Program Files\RenameLite" in installer and
      "PrivilegesRequired=admin" in installer,
      "installer defaults to elevated Program Files with administrator elevation")
check("BackupRenameLiteUserData" in installer and "RestoreRenameLiteUserData" in installer and
      "UserDataBackupCreated" in installer and
      r"{localappdata}\RenameLiteUpdateBackup\RenameLite.dat" in installer and
      "CurStep = ssPostInstall" in installer,
      "existing regex/settings data is backed up before old uninstall and restored after installation")
'@
$validatorPrint = 'print("All RenameLite 0.1.14 source checks passed.")'
$validator = Replace-LiteralOnce $validator $validatorPrint ($caseAndInstallChecks + $nl + $validatorPrint) "0.1.14 combo-height, Program Files and update-preservation checks"
Write-Text $validatorPath $validator

$cmakePath = Join-Path $SourceRoot "CMakeLists.txt"
$cmake = Read-Text $cmakePath
$cmake = Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.13 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.14 LANGUAGES CXX)' "CMake product version"
Write-Text $cmakePath $cmake

$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss '#define ProductVersion "0.1.13"' '#define ProductVersion "0.1.14"' "installer product version"
$iss = Replace-LiteralOnce $iss 'VersionInfoVersion=0.1.13.0' 'VersionInfoVersion=0.1.14.0' "Windows file version"
Write-Text $issPath $iss

$guidePath = Join-Path $SourceRoot "packaging/사용안내.txt"
$guide = Read-Text $guidePath
$guide = $guide.Replace("0.1.13", "0.1.14")
$guide = $guide.Replace('%LOCALAPPDATA%\Programs\RenameLite', 'C:\Program Files\RenameLite')
$guide += $nl + @'
12. 대/소문자 변경 메뉴는 펼쳤을 때 다섯 항목이 모두 보입니다.
13. 업데이트 설치 전에 %LOCALAPPDATA%\RenameLite\RenameLite.dat 를 별도 백업 위치에 보관하고, 설치 후 복원하므로 저장된 정규식과 사용자 설정을 유지합니다.
14. 기본 설치 폴더는 C:\Program Files\RenameLite 이며 설치 시 관리자 권한이 필요합니다.
'@
Write-Text $guidePath $guide

$readmePath = Join-Path $SourceRoot "README.md"
if (Test-Path $readmePath) {
    $readme = Read-Text $readmePath
    $readme = $readme.Replace("0.1.13", "0.1.14")
    $readme = $readme.Replace('%LOCALAPPDATA%\Programs\RenameLite', 'C:\Program Files\RenameLite')
    $readme += $nl + "## 0.1.14" + $nl + $nl +
      "- 대/소문자 변경 콤보박스의 펼침 높이를 수정해 다섯 메뉴 항목이 모두 표시되도록 했습니다." + $nl +
      "- 기본 설치 폴더를 C:\Program Files\RenameLite로 변경하고 관리자 권한 설치로 복원했습니다." + $nl +
      "- 업데이트 전 %LOCALAPPDATA%\RenameLite\RenameLite.dat를 별도 백업 폴더에 보관하고 새 설치 후 복원합니다." + $nl +
      "- 설치·제거 과정에서 저장된 정규식, 사용자 설정 및 Undo 데이터가 초기화되지 않도록 보호합니다." + $nl
    Write-Text $readmePath $readme
}

$changelog = @'
RenameLite 0.1.14
- Fix the native case-mode combo height so all five options are visible when opened.
- Restore the default machine-wide install directory to C:\Program Files\RenameLite.
- Require administrator elevation for the Program Files installation.
- Back up %LOCALAPPDATA%\RenameLite\RenameLite.dat outside the app-data folder before either old uninstaller is run.
- Restore the saved user data after the new application files are installed; abort safely if backup or restore fails.
- Keep the backup file as a recovery copy.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.14.txt") $changelog

Write-Output "Applied RenameLite 0.1.14: five-row case menu, Program Files install and regex/settings preservation."
