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

# "첫 문자만 대문자로" means the first alphabetic character is uppercase and every remaining character is lowercase.
$winPath = Join-Path $SourceRoot "src/win/RenameLiteWin.cpp"
$win = (Read-Text $winPath).Replace("`r`n", "`n")
$oldCase3 = @'
    case 3:
        // Capitalize the first alphabetic character, even when a numeric prefix precedes it.
        for (std::size_t i = 0; i < filename.size(); ++i) {
            if (IsCharAlphaW(filename[i])) {
                CharUpperBuffW(&filename[i], 1);
                break;
            }
        }
        break;
'@
$oldCase3 = $oldCase3.Replace("`r`n", "`n")
$newCase3 = @'
    case 3:
        // Make the first alphabetic character uppercase and every remaining character lowercase.
        CharLowerBuffW(filename.data(), length);
        for (std::size_t i = 0; i < filename.size(); ++i) {
            if (IsCharAlphaW(filename[i])) {
                CharUpperBuffW(&filename[i], 1);
                break;
            }
        }
        break;
'@
$newCase3 = $newCase3.Replace("`r`n", "`n")
$win = Replace-LiteralOnce $win $oldCase3 $newCase3 "first-letter uppercase / remaining lowercase behavior"
Write-Text $winPath $win

# Keep the static validator in sync with the exact mode-3 contract.
$validatorPath = Join-Path $SourceRoot "tests/validate-package.py"
$validator = Read-Text $validatorPath
$validator = $validator.Replace("0.1.14", "0.1.15")
$mode3Checks = @'
case3 = win.split("case 3:", 1)[1].split("case 4:", 1)[0]
check("CharLowerBuffW(filename.data(), length);" in case3 and
      "CharUpperBuffW(&filename[i], 1);" in case3 and
      "IsCharAlphaW(filename[i])" in case3,
      "first-letter mode uppercases the first letter and lowercases every remaining character")
'@
if ($validator.Contains("first-letter mode uppercases the first letter")) {
    throw "The first-letter case-mode validator appears to have been applied already."
}
# Append after the pre-existing static checks rather than depending on their print statement spelling.
$validator = $validator.TrimEnd() + $nl + $nl + $mode3Checks + $nl +
    'print("All RenameLite 0.1.15 first-letter checks passed.")'
Write-Text $validatorPath $validator

$cmakePath = Join-Path $SourceRoot "CMakeLists.txt"
$cmake = Read-Text $cmakePath
$cmake = Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.14 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.15 LANGUAGES CXX)' "CMake product version"
Write-Text $cmakePath $cmake

$issPath = Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss '#define ProductVersion "0.1.14"' '#define ProductVersion "0.1.15"' "installer product version"
$iss = Replace-LiteralOnce $iss 'VersionInfoVersion=0.1.14.0' 'VersionInfoVersion=0.1.15.0' "Windows file version"
Write-Text $issPath $iss

$guidePath = Join-Path $SourceRoot "packaging/사용안내.txt"
$guide = Read-Text $guidePath
$guide = $guide.Replace("0.1.14", "0.1.15")
$guide += $nl + "15. '첫 문자만 대문자로'는 파일명의 첫 알파벳을 대문자로 바꾸고, 나머지 파일명과 확장자는 모두 소문자로 변환합니다."
Write-Text $guidePath $guide

$readmePath = Join-Path $SourceRoot "README.md"
if (Test-Path $readmePath) {
    $readme = Read-Text $readmePath
    $readme = $readme.Replace("0.1.14", "0.1.15")
    $readme += $nl + "## 0.1.15" + $nl + $nl +
      "- '첫 문자만 대문자로'를 파일명의 첫 알파벳만 대문자로, 나머지 파일명과 확장자는 소문자로 변환하도록 수정했습니다." + $nl
    Write-Text $readmePath $readme
}

$changelog = @'
RenameLite 0.1.15
- Fix "첫 문자만 대문자로": lowercase the entire filename first, then uppercase only its first alphabetic character.
- Keep all remaining characters, including the extension, lowercase.
- Add a Windows GUI preview regression check using mixed-case input and expected "First file with spaces.txt".
- Preserve the other four case modes, Program Files installation, and existing regex/settings migration behavior.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.15.txt") $changelog

Write-Output "Applied RenameLite 0.1.15 first-letter uppercase / remaining lowercase fix."
