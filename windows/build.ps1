# Build bloodPlayer for Windows 11 (local player, no Spotify)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $root

$bloodBin = Join-Path $env:LOCALAPPDATA 'Programs\Blood\bin'
$llvmBin  = Join-Path $env:LOCALAPPDATA 'Programs\LLVM-21\bin'
if (Test-Path $bloodBin) { $env:PATH = "$bloodBin;$env:PATH" }
if (Test-Path $llvmBin)  { $env:PATH = "$llvmBin;$env:PATH" }
$clang = Join-Path $llvmBin 'clang.exe'
if (Test-Path $clang) { $env:BLOOD_CC = $clang }

New-Item -ItemType Directory -Force -Path 'out\fonts' | Out-Null
& blood.exe build --release --opt z --lto full bloodplayer.main -o out\bloodPlayer.exe
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Copy-Item 'app\bloodplayer\fonts\*.ttf' 'out\fonts\' -Force
Copy-Item 'app\bloodplayer\fonts\*.txt' 'out\fonts\' -Force
if (Test-Path 'app\bloodplayer\win\bloodPlayer.ico') {
    & python embed_icon.py 'out\bloodPlayer.exe' 'app\bloodplayer\win\bloodPlayer.ico'
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
Write-Host "Built out\bloodPlayer.exe ($([math]::Round((Get-Item 'out\bloodPlayer.exe').Length / 1MB, 2)) MB)"
