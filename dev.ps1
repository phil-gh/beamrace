# Dev setup (Windows; dev.sh on Linux), once: links the client, the dev extension and the server plugin into BeamNG's
# user folder (junctions, no admin rights). Then save a file and it reloads in the running game. -Remove takes the links
# away again.
param(
  [string]$UserDir = "$env:LOCALAPPDATA\BeamNG\BeamNG.drive\current",
  [switch]$Remove
)
$ErrorActionPreference = 'Stop'
$mods = Join-Path $UserDir 'mods\unpacked'
if (-not (Test-Path $mods)) { throw "no mods folder at $mods (pass -UserDir)" }

function Unlink($path) {                    # (removes the link only, never what it points to)
  $item = Get-Item $path -Force -ErrorAction SilentlyContinue
  if ($item -and $item.LinkType -ne 'Junction') { throw "$path is a real folder, not a link: move it away first" }
  if ($item) { cmd /c rmdir "$path" }
}

# the earlier layout: a real beamrace_dev folder with links inside (the game on Linux does not mount that)
$old = Join-Path $mods 'beamrace_dev'
$item = Get-Item $old -Force -ErrorAction SilentlyContinue
if ($item -and -not $item.LinkType) {
  foreach ($n in 'lua', 'scripts', 'beamraceServer') { Unlink (Join-Path $old $n) }
  if (-not (Get-ChildItem $old -Force)) { Remove-Item $old }
}

# (links at the top only: the game mounts a mod folder that is a link, not links inside a mod folder)
$links = [ordered]@{
  'mods\unpacked\beamrace'     = 'client'
  'mods\unpacked\beamrace_dev' = 'dev'
  'beamraceServer'             = 'server'
}
foreach ($l in $links.GetEnumerator()) {
  $path = Join-Path $UserDir $l.Key
  Unlink $path
  if ($Remove) { continue }
  New-Item -ItemType Junction -Path $path -Target (Join-Path $PSScriptRoot $l.Value) | Out-Null
}
if ($Remove) { 'links removed' } else { "linked into $UserDir" }
