# Dev setup, once: links the client, the dev extension and the server plugin into BeamNG's user folder (junctions, no
# admin rights). Then save a file and it reloads in the running game. -Remove takes the links away again.
param(
  [string]$UserDir = "$env:LOCALAPPDATA\BeamNG\BeamNG.drive\current",
  [switch]$Remove
)
$ErrorActionPreference = 'Stop'
$mods = Join-Path $UserDir 'mods\unpacked'
if (-not (Test-Path $mods)) { throw "no mods folder at $mods (pass -UserDir)" }
$links = [ordered]@{
  'beamrace'                     = 'client'
  'beamrace_dev\lua'             = 'dev\lua'
  'beamrace_dev\scripts'         = 'dev\scripts'
  'beamrace_dev\beamraceServer'  = 'server'
}
foreach ($l in $links.GetEnumerator()) {
  $path = Join-Path $mods $l.Key
  $item = Get-Item $path -Force -ErrorAction SilentlyContinue
  if ($item -and $item.LinkType -ne 'Junction') { throw "$path is a real folder, not a link: move it away first" }
  if ($item) { cmd /c rmdir "$path" }        # (removes the link only, never what it points to)
  if ($Remove) { continue }
  New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
  New-Item -ItemType Junction -Path $path -Target (Join-Path $PSScriptRoot $l.Value) | Out-Null
}
$dev = Join-Path $mods 'beamrace_dev'
if ($Remove -and (Test-Path $dev) -and -not (Get-ChildItem $dev -Force)) { Remove-Item $dev }
if ($Remove) { 'links removed' } else { "linked into $mods" }
