$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$envFile = Join-Path $root ".env.local"
$defines = @()
if (Test-Path $envFile) {
  Get-Content $envFile | ForEach-Object {
    if ($_ -match '^([A-Z0-9_]+)=(.+)$') {
      $defines += "--dart-define=$($matches[1])=$($matches[2])"
    }
  }
}

$env:Path = "$env:Path;D:\tools\flutter\bin"
flutter build web --release @defines
