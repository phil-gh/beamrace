# Builds the client mod (beamrace.zip) and installs both halves into a BeamMP server on Windows (install.sh elsewhere).
#   powershell -ExecutionPolicy Bypass -File install.ps1 -Server C:\path\to\BeamMP-Server
# -Server: the server's folder (the one with ServerConfig.toml); default $env:BEAMMP_SERVER, else ..\server.
# It does not run the offline test (test.sh: Git Bash or WSL with luajit and lua5.4).
param([string]$Server = $(if ($env:BEAMMP_SERVER) { $env:BEAMMP_SERVER } else { Join-Path $PSScriptRoot '..\server' }))
$ErrorActionPreference = 'Stop'

$res = Join-Path $Server 'Resources'
if (-not (Test-Path $res)) { throw "no $res - pass -Server with your BeamMP server folder" }
# (the server announces the mods' hashes at its start: a zip changed under it breaks the download for joining players)
if (Get-Process -Name 'BeamMP-Server' -ErrorAction SilentlyContinue) { throw 'the server is running: stop it first' }

New-Item -ItemType Directory -Force (Join-Path $res 'Client'), (Join-Path $res 'Server\BeamRace') | Out-Null
$zip = Join-Path $res 'Client\beamrace.zip'
if (Test-Path $zip) { Remove-Item $zip }

# (not Compress-Archive: Windows PowerShell 5.1's writes '\' into the entry names, the game wants '/')
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$client = (Resolve-Path (Join-Path $PSScriptRoot 'client')).Path
$z = [System.IO.Compression.ZipFile]::Open($zip, 'Create')
try {
  foreach ($dir in 'lua', 'scripts', 'ui') {
    Get-ChildItem -Recurse -File (Join-Path $client $dir) | ForEach-Object {
      $name = $_.FullName.Substring($client.Length + 1).Replace('\', '/')
      [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z, $_.FullName, $name) | Out-Null
    }
  }
} finally { $z.Dispose() }

foreach ($f in 'main.lua', 'presets.json') {
  Copy-Item (Join-Path $PSScriptRoot "server\$f") (Join-Path $res "Server\BeamRace\$f") -Force
}
Write-Host "installed: $zip, $(Join-Path $res 'Server\BeamRace') (main.lua, presets.json)"
