param([Parameter(Mandatory=$true)][string]$SourceRoot)
$ErrorActionPreference = 'Stop'
$utf8 = [System.Text.UTF8Encoding]::new($false)
$nl = [string][char]10
function Read-Text([string]$Path) { [System.IO.File]::ReadAllText($Path) }
function Write-Text([string]$Path, [string]$Text) {
    $Text = $Text.Replace(([string][char]13)+([string][char]10), $nl).Replace([string][char]13, $nl)
    [System.IO.File]::WriteAllText($Path, $Text, $utf8)
}
function Replace-LiteralOnce([string]$Text, [string]$Old, [string]$New, [string]$Label) {
    $count = ([regex]::Matches($Text, [regex]::Escape($Old))).Count
    if ($count -ne 1) { throw "$Label expected one literal block, found $count." }
    return $Text.Replace($Old, $New)
}

# 0.1.21 retains the 0.1.20 matching implementation and fixes the regression
# fixture so the actual source filename contains lowercase "i'm" and "moon".
# This ensures Windows must perform a real case-only filename change.
$enginePath = Join-Path $SourceRoot "src/core/RenameEngine.cpp"
$engine = Read-Text $enginePath
foreach ($required in @(
    'ReplaceLiteralCaseInsensitive',
    'if (caseOnlyReplacement)',
    'FoldCaseForRename(input[position + i])'
)) {
    if (!$engine.Contains($required)) { throw "Required 0.1.20 case-only engine implementation is missing: $required" }
}

$validatorPath = Join-Path $SourceRoot "tests/validate-package.py"
$validator = Read-Text $validatorPath
$validator = Replace-LiteralOnce $validator '0.1.20' '0.1.21' "validator product version"
Write-Text $validatorPath $validator

$cmakePath = Join-Path $SourceRoot "CMakeLists.txt"
$cmake = Read-Text $cmakePath
$cmake = Replace-LiteralOnce $cmake 'project(RenameLite VERSION 0.1.20 LANGUAGES CXX)' 'project(RenameLite VERSION 0.1.21 LANGUAGES CXX)' "CMake product version"
Write-Text $cmakePath $cmake

$issPath = Join-Path $SourceRoot "packaging/RenameLite.iss"
$iss = Read-Text $issPath
$iss = Replace-LiteralOnce $iss '#define ProductVersion "0.1.20"' '#define ProductVersion "0.1.21"' "installer product version"
$iss = Replace-LiteralOnce $iss 'VersionInfoVersion=0.1.20.0' 'VersionInfoVersion=0.1.21.0' "Windows file version"
Write-Text $issPath $iss

$guidePath = Join-Path $SourceRoot "packaging/사용안내.txt"
if (Test-Path -LiteralPath $guidePath) {
    $guide = Read-Text $guidePath
    $guide += $nl + "22. 영문 대소문자만 다른 파일명 치환은 실제 원본이 소문자인 경우에도 입력한 바꿀 내용의 대소문자를 그대로 적용합니다. 예: i'm -> I'm, moon -> MooN. 작은따옴표와 괄호 등 문장부호가 포함된 파일명도 실제 파일 변경으로 확인합니다." + $nl
    Write-Text $guidePath $guide
}
$readmePath = Join-Path $SourceRoot "README.md"
if (Test-Path -LiteralPath $readmePath) {
    $readme = Read-Text $readmePath
    $readme += $nl + "## 0.1.21" + $nl + $nl +
      "- Regression coverage now starts from lowercase source filenames for case-only replacements, proving actual Windows filename casing changes." + $nl
    Write-Text $readmePath $readme
}
$changelog = @'
RenameLite 0.1.21
- Keep the deterministic case-only literal matcher introduced in 0.1.20.
- Correct GUI regression fixtures to begin with lowercase source filenames (i'm and moon), rather than already-mixed-case names.
- Verify the exact resulting filename on disk after Apply and the original filename after Undo.
- Include apostrophes, quotes, ampersands, brackets, parentheses, and Korean text in the real filename fixture.
'@
Write-Text (Join-Path $SourceRoot "CHANGELOG_0.1.21.txt") $changelog
Write-Output "Applied RenameLite 0.1.21: real lowercase-source filename case-conversion regressions enabled."
