<#
.SYNOPSIS
  Mirrors backend source files (src/ and index.js) between tis_rms_server/backend
  and TIS_RIS_Server_Manager/backend/app, then rebuilds the Server Manager bundle.

.PARAMETER Direction
  'to-server-manager' (default): tis_rms_server/backend -> TIS_RIS_Server_Manager/backend/app
  'from-server-manager':         TIS_RIS_Server_Manager/backend/app -> tis_rms_server/backend

.PARAMETER SkipBuild
  Skip running `npm run build` in Server Manager after syncing.

.EXAMPLE
  .\sync_backend.ps1
  .\sync_backend.ps1 -Direction from-server-manager
#>
[CmdletBinding()]
param(
  [ValidateSet('to-server-manager', 'from-server-manager')]
  [string]$Direction = 'to-server-manager',
  [string]$ServerManagerBackend = 'F:\SoftwareDevelopment\Capstone\TIS_RIS_Server_Manager\backend\app',
  [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
$TisBackend = Join-Path $PSScriptRoot 'backend'

if (-not (Test-Path $TisBackend)) {
  throw "tis_rms_server backend not found at: $TisBackend"
}
if (-not (Test-Path $ServerManagerBackend)) {
  throw "Server Manager backend not found at: $ServerManagerBackend"
}

$srcRoot = if ($Direction -eq 'to-server-manager') { $TisBackend } else { $ServerManagerBackend }
$dstRoot = if ($Direction -eq 'to-server-manager') { $ServerManagerBackend } else { $TisBackend }

Write-Host "Syncing backend ($Direction):" -ForegroundColor Cyan
Write-Host "  Source: $srcRoot"
Write-Host "  Target: $dstRoot"

# 1. Copy index.js
Copy-Item (Join-Path $srcRoot 'index.js') (Join-Path $dstRoot 'index.js') -Force

# 2. Mirror src/ cleanly (copies new/updated files and removes deleted ones)
$srcDir = Join-Path $srcRoot 'src'
$dstDir = Join-Path $dstRoot 'src'
robocopy $srcDir $dstDir /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) {
  throw "robocopy failed with exit code $LASTEXITCODE"
}

# 3. Verify parity via normalized SHA-256
function Get-NormHash([string]$Path) {
  $text = [IO.File]::ReadAllText($Path) -replace "`r`n", "`n"
  $bytes = [Text.Encoding]::UTF8.GetBytes($text)
  $sha = [Security.Cryptography.SHA256]::Create()
  return [BitConverter]::ToString($sha.ComputeHash($bytes))
}

$srcFiles = Get-ChildItem $srcDir -Recurse -File
$diffs = 0
foreach ($f in $srcFiles) {
  $rel = $f.FullName.Substring($srcDir.Length + 1)
  $other = Join-Path $dstDir $rel
  if (-not (Test-Path $other) -or (Get-NormHash $f.FullName) -ne (Get-NormHash $other)) {
    Write-Warning "Mismatch after sync: $rel"
    $diffs++
  }
}
if ((Get-NormHash (Join-Path $srcRoot 'index.js')) -ne (Get-NormHash (Join-Path $dstRoot 'index.js'))) {
  Write-Warning "Mismatch after sync: index.js"
  $diffs++
}

Write-Host "Parity check: $($srcFiles.Count) src files + index.js, diffs=$diffs" -ForegroundColor Green

# 4. Rebuild Server Manager esbuild bundle
if (-not $SkipBuild) {
  Write-Host "Rebuilding Server Manager bundle (npm run build)..." -ForegroundColor Cyan
  Push-Location $ServerManagerBackend
  try {
    npm run build
    if ($LASTEXITCODE -ne 0) {
      throw "npm run build failed with exit code $LASTEXITCODE"
    }
  } finally {
    Pop-Location
  }
}

Write-Host "Backend sync complete." -ForegroundColor Green
