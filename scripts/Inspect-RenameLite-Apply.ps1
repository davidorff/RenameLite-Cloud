param([Parameter(Mandatory=$true)][string]$SourceRoot)
$ErrorActionPreference = 'Stop'
$patterns = @(
  'std::filesystem::rename',
  'filesystem::rename',
  'fs::rename',
  'MoveFileEx',
  'MoveFileW',
  'FileRenameInfo',
  'RenameItem',
  'rename\(',
  'previewApplied',
  'result\.changed',
  '\.changed\s*=',
  'changedCount',
  'successCount',
  '변경 완료',
  '파일의 이름을 변경'
)
$files = @(Get-ChildItem -LiteralPath $SourceRoot -Recurse -File | Where-Object { $_.Extension -in @('.cpp','.h','.hpp') })
foreach ($file in $files) {
  $lines = [System.IO.File]::ReadAllLines($file.FullName)
  $hits = New-Object System.Collections.Generic.SortedSet[int]
  for ($i=0; $i -lt $lines.Length; $i++) {
    foreach ($pattern in $patterns) {
      if ($lines[$i] -match $pattern) {
        for ($j=[Math]::Max(0,$i-7); $j -le [Math]::Min($lines.Length-1,$i+10); $j++) { [void]$hits.Add($j) }
        break
      }
    }
  }
  if ($hits.Count -gt 0) {
    Write-Output ("===== SOURCE " + $file.FullName.Substring($SourceRoot.Length + 1) + " =====")
    $previous=-2
    foreach ($lineNo in $hits) {
      if ($lineNo -gt $previous+1) { Write-Output ("--- lines " + ($lineNo+1) + " ---") }
      Write-Output (("{0,5}: {1}" -f ($lineNo+1), $lines[$lineNo]))
      $previous=$lineNo
    }
  }
}
