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

$issPath = Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss '#define ProductVersion "0.1.10"' '#define ProductVersion "0.1.12"' "installer product version"
$iss = Replace-LiteralOnce $iss 'DefaultDirName=C:\Program Files\RenameLite' 'DefaultDirName={localappdata}\Programs\RenameLite' "per-user default install directory"
$iss = Replace-LiteralOnce $iss 'PrivilegesRequired=admin' 'PrivilegesRequired=lowest' "per-user install privilege"
$iss = Replace-LiteralOnce $iss 'AppVersion={#ProductVersion}' ("AppVersion={#ProductVersion}" + $nl +
    'VersionInfoVersion=0.1.12.0' + $nl +
    'VersionInfoProductVersion={#ProductVersion}') "explicit installer version metadata"

# Install-time migration: silently remove both possible legacy install scopes
# (HKLM machine-wide and HKCU per-user) before installing this per-user copy.
$cleanupCode = @'
function RunPreviousRenameLiteUninstaller(RootKey: Integer; const ScopeName: String): Boolean;
var
  UninstallCommand, ExePath, Parameters: String;
  QuotePos, ResultCode: Integer;
  Started: Boolean;
begin
  Result := True;
  if not RegKeyExists(RootKey, RenameLiteUninstallKey) then
    Exit;

  if not RegQueryStringValue(RootKey, RenameLiteUninstallKey, 'UninstallString', UninstallCommand) then
  begin
    Log('Old ' + ScopeName + ' uninstall entry has no UninstallString; removing stale registration.');
    if not RegDeleteKeyIncludingSubkeys(RootKey, RenameLiteUninstallKey) then
      Result := False;
    Exit;
  end;

  UninstallCommand := Trim(UninstallCommand);
  ExePath := '';
  Parameters := '';
  if (Length(UninstallCommand) > 0) and (UninstallCommand[1] = '"') then
  begin
    QuotePos := Pos('"', Copy(UninstallCommand, 2, Length(UninstallCommand)));
    if QuotePos <= 0 then
    begin
      Log('Invalid quoted uninstall command for old ' + ScopeName + ' installation.');
      Result := False;
      Exit;
    end;
    ExePath := Copy(UninstallCommand, 2, QuotePos - 1);
    Parameters := Trim(Copy(UninstallCommand, QuotePos + 2, Length(UninstallCommand)));
  end
  else
  begin
    QuotePos := Pos(' ', UninstallCommand);
    if QuotePos > 0 then
    begin
      ExePath := Copy(UninstallCommand, 1, QuotePos - 1);
      Parameters := Trim(Copy(UninstallCommand, QuotePos + 1, Length(UninstallCommand)));
    end
    else
      ExePath := UninstallCommand;
  end;

  if (ExePath = '') or (not FileExists(ExePath)) then
  begin
    Log('Old ' + ScopeName + ' uninstaller is missing; removing its stale uninstall registration.');
    if not RegDeleteKeyIncludingSubkeys(RootKey, RenameLiteUninstallKey) then
      Result := False;
    Exit;
  end;

  Parameters := Trim(Parameters + ' /VERYSILENT /SUPPRESSMSGBOXES /NORESTART');
  ResultCode := -1;
  if RootKey = HKLM then
  begin
    { The legacy all-users installer requires elevation to remove Program Files files and HKLM data. }
    Started := ShellExec('runas', ExePath, Parameters, ExtractFileDir(ExePath),
                         SW_HIDE, ewWaitUntilTerminated, ResultCode);
  end
  else
  begin
    Started := Exec(ExePath, Parameters, ExtractFileDir(ExePath),
                    SW_HIDE, ewWaitUntilTerminated, ResultCode);
    { Some earlier builds were registered per-user but installed under Program Files. }
    if not Started then
      Started := ShellExec('runas', ExePath, Parameters, ExtractFileDir(ExePath),
                           SW_HIDE, ewWaitUntilTerminated, ResultCode);
  end;

  if (not Started) or (ResultCode <> 0) then
  begin
    Log('Could not completely uninstall old ' + ScopeName + ' RenameLite installation. Exit code: ' + IntToStr(ResultCode));
    Result := False;
    Exit;
  end;

  if RegKeyExists(RootKey, RenameLiteUninstallKey) then
    if not RegDeleteKeyIncludingSubkeys(RootKey, RenameLiteUninstallKey) then
    begin
      Log('Could not remove the old ' + ScopeName + ' RenameLite uninstall registration.');
      Result := False;
      Exit;
    end;

  Log('Removed old ' + ScopeName + ' RenameLite installation.');
end;

function InitializeSetup(): Boolean;
begin
  Result := False;

  if not RunPreviousRenameLiteUninstaller(HKLM, 'all-users') then
  begin
    MsgBox('기존 전체 사용자용 RenameLite를 제거하지 못했습니다.' + #13#10 +
           '관리자 권한 요청을 승인했는지 확인한 뒤 다시 실행하세요.',
           mbError, MB_OK);
    Exit;
  end;

  if not RunPreviousRenameLiteUninstaller(HKCU, 'current-user') then
  begin
    MsgBox('기존 사용자별 RenameLite 설치를 완전히 정리하지 못했습니다.',
           mbError, MB_OK);
    Exit;
  end;

  { Clean any leftover per-user Explorer registrations before writing the new ones. }
  if RegKeyExists(HKCU, 'Software\Classes\*\shell\RenameLite') then
    RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\*\shell\RenameLite');
  if RegKeyExists(HKCU, 'Software\Classes\Directory\shell\RenameLite') then
    RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\Directory\shell\RenameLite');

  Result := True;
end;

'@
$codeAnchor = @'
var
  LegacyDataPage: TInputFileWizardPage;

procedure InitializeWizard();
'@
$codeReplacement = @'
const
  RenameLiteUninstallKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{D6F7DA6C-8C91-4A0A-A9B6-8C8D6647EAE6}_is1';

var
  LegacyDataPage: TInputFileWizardPage;

'@ + $cleanupCode + @'
procedure InitializeWizard();
'@
$iss = Replace-LiteralOnce $iss $codeAnchor $codeReplacement "install-time cleanup of both previous install scopes"
Write-Text $issPath $iss

# Keep the application's user data intact; only installation files and registrations are replaced.
$validatorPath = Join-Path $SourceRoot "tests/validate-package.py"
$validator = Read-Text $validatorPath
$validator = $validator.Replace('0.1.11', '0.1.12')
$oldScopeCheck = @'
check("DefaultDirName=C:\\Program Files\\RenameLite" in installer and
      "PrivilegesRequired=admin" in installer,
      "installer defaults to elevated C:\\Program Files\\RenameLite")
'@
$newScopeChecks = @'
check("DefaultDirName={localappdata}\\Programs\\RenameLite" in installer and
      "PrivilegesRequired=lowest" in installer,
      "installer defaults to a per-user installation without admin elevation")
check('AppVersion={#ProductVersion}' in installer and 'VersionInfoVersion=0.1.12.0' in installer and
      'VersionInfoProductVersion={#ProductVersion}' in installer and '#define ProductVersion "0.1.12"' in installer,
      "installer and Windows version metadata both report RenameLite 0.1.12")
check("RunPreviousRenameLiteUninstaller" in installer and "InitializeSetup()" in installer and
      "RunPreviousRenameLiteUninstaller(HKLM" in installer and "RunPreviousRenameLiteUninstaller(HKCU" in installer,
      "installer removes legacy all-users and per-user installations before reinstalling")
check("RenameLiteUninstallKey" in installer and "RegDeleteKeyIncludingSubkeys" in installer and
      "Software\\Classes\\*\\shell\\RenameLite" in installer,
      "legacy uninstall and Explorer registration remnants are cleaned")
'@
if (!$validator.Contains($oldScopeCheck)) { throw "Could not locate 0.1.11 Program Files static assertion." }
$validator = $validator.Replace($oldScopeCheck, $newScopeChecks)
$validator = $validator.Replace('DefaultDirName=C:\\Program Files\\RenameLite', 'DefaultDirName={localappdata}\\Programs\\RenameLite')
$validator = $validator.Replace('PrivilegesRequired=admin', 'PrivilegesRequired=lowest')
Write-Text $validatorPath $validator

$cmakePath = Join-Path $SourceRoot "CMakeLists.txt"
$cmake = Read-Text $cmakePath
$cmake = Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.11 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.12 LANGUAGES CXX)' "CMake product version"
Write-Text $cmakePath $cmake

$guidePath = Join-Path $SourceRoot "packaging/사용안내.txt"
$guide = Read-Text $guidePath
$guide = $guide.Replace('0.1.11', '0.1.12')
$guide = $guide.Replace('기본 설치 위치는 C:\Program Files\RenameLite 입니다.',
                        '기본 설치 위치는 %LOCALAPPDATA%\Programs\RenameLite 입니다. 설치 시 기존 전체 사용자용 및 사용자별 RenameLite 설치를 먼저 제거한 뒤 사용자별로 새로 설치합니다.')
Write-Text $guidePath $guide

$readmePath = Join-Path $SourceRoot "README.md"
if (Test-Path $readmePath) {
    $readme = Read-Text $readmePath
    $readme = $readme.Replace('0.1.11', '0.1.12')
    $readme = $readme.Replace('C:\Program Files\RenameLite', '%LOCALAPPDATA%\Programs\RenameLite')
    $readme += $nl + '## 0.1.12' + $nl + $nl +
      '- 설치할 때 기존 RenameLite의 전체 사용자용(HKLM) 및 사용자별(HKCU) 등록을 확인하고 제거한 뒤 사용자별로 새로 설치합니다.' + $nl +
      '- 기본 설치 폴더는 %LOCALAPPDATA%\Programs\RenameLite 입니다.' + $nl +
      '- Inno Setup AppVersion 및 Windows 파일 버전 메타데이터를 0.1.12로 명시합니다.' + $nl +
      '- 사용자 설정, 정규식 규칙, Undo 데이터가 있는 %LOCALAPPDATA%\RenameLite\RenameLite.dat 는 보존합니다.' + $nl
    Write-Text $readmePath $readme
}

$changelog = @'
RenameLite 0.1.12
- Return the installer to per-user scope: %LOCALAPPDATA%\Programs\RenameLite, PrivilegesRequired=lowest.
- Before installing, remove any existing RenameLite entry under both HKLM (all users) and HKCU (current user), running the previous uninstaller and requesting elevation only when the old all-users installation requires it.
- Remove leftover per-user RenameLite Explorer menu registrations before creating the current ones.
- Preserve %LOCALAPPDATA%\RenameLite\RenameLite.dat, including saved regexes, preferences and Undo data.
- Set AppVersion, VersionInfoVersion and VersionInfoProductVersion to 0.1.12 for correct version display.
- Preserve the restored random four-digit rule, Tab navigation, Ctrl multi-selection, Delete list removal and existing confirmed features.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.12.txt") $changelog
Write-Output "Applied RenameLite 0.1.12 per-user clean reinstall and version metadata."
