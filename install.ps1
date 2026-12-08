# Installs Ashes 2 Access into Ashes of the Singularity II. Run with the game closed.
#   install.ps1              install or update (safe to run again, also after a game update)
#   install.ps1 -Uninstall   remove the mod and put back the original files
param([switch]$Uninstall, [string]$GameDir = "C:\Program Files (x86)\Steam\steamapps\common\Ashes II")
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$bin = Join-Path $GameDir "bin"
$scripts = Join-Path $GameDir "Assets\Scripts"
$backup = Join-Path $here "backup-game-files"
if (-not (Test-Path (Join-Path $bin "Ashes2.exe"))) { throw "Ashes2.exe not found in $bin" }
if (Get-Process Ashes2 -ErrorAction SilentlyContinue) { throw "Close the game first." }

$marker = "-- A2Access hook"
# Each top-level UI script gets one line at the start of its Update function.
$hooks = @{
    "AppStateMainMenu.lua" = "MainMenu"
    "GameView.lua"         = "GameView"
    "Options.lua"          = "Options"
    "SaveBrowser.lua"      = "SaveBrowser"
}

$utf8 = New-Object System.Text.UTF8Encoding($false)
function Read-Lines($path) { return [IO.File]::ReadAllText($path, $utf8) -split "`r?`n" }
function Write-Lines($path, $lines) { [IO.File]::WriteAllText($path, ($lines -join "`r`n"), $utf8) }
function Remove-Hook($path) {
    $lines = Read-Lines $path
    $kept = @($lines | Where-Object { $_ -notlike "*$marker*" })
    if ($kept.Count -ne $lines.Count) { Write-Lines $path $kept; return $true }
    return $false
}

if ($Uninstall) {
    foreach ($f in $hooks.Keys) { if (Remove-Hook (Join-Path $scripts $f)) { "Unhooked $f" } }
    Remove-Item -LiteralPath (Join-Path $scripts "A2Access.lua") -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $scripts "A2AccessData.lua") -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $scripts "A2Scanner.lua") -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $bin "nvdaControllerClient.dll") -ErrorAction SilentlyContinue
    $orig = Join-Path $backup "XInput9_1_0.dll"
    if (Test-Path $orig) { Copy-Item $orig (Join-Path $bin "XInput9_1_0.dll") -Force; "Restored XInput9_1_0.dll" }
    else { Remove-Item -LiteralPath (Join-Path $bin "XInput9_1_0.dll") -ErrorAction SilentlyContinue }
    "Ashes 2 Access removed."
    return
}

New-Item -ItemType Directory -Force $backup | Out-Null
# The game ships a 32-bit XInput9_1_0.dll in bin that the 64-bit game cannot use. Keep it once.
$x = Join-Path $bin "XInput9_1_0.dll"
if ((Test-Path $x) -and -not (Test-Path (Join-Path $backup "XInput9_1_0.dll"))) {
    $bytes = [IO.File]::ReadAllBytes($x); $pe = [BitConverter]::ToInt32($bytes, 0x3c)
    if ([BitConverter]::ToUInt16($bytes, $pe + 4) -eq 0x14c) { Copy-Item $x $backup; "Backed up the game's XInput9_1_0.dll" }
}
Copy-Item (Join-Path $here "build\XInput9_1_0.dll") $bin -Force
Copy-Item (Join-Path $here "nvda\nvdaControllerClient.dll") $bin -Force
Copy-Item (Join-Path $here "lua\A2Access.lua") $scripts -Force
Copy-Item (Join-Path $here "lua\A2Scanner.lua") $scripts -Force
if (Test-Path (Join-Path $here "lua\A2AccessData.lua")) { Copy-Item (Join-Path $here "lua\A2AccessData.lua") $scripts -Force }

foreach ($f in $hooks.Keys) {
    $path = Join-Path $scripts $f
    $lines = Read-Lines $path
    $saved = Join-Path $backup $f
    if (-not ($lines -like "*$marker*")) { Copy-Item -LiteralPath $path $saved -Force }
    $lines = @($lines | Where-Object { $_ -notlike "*$marker*" })
    $at = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^\s*function\s+Update\s*\(') { $at = $i; break } }
    if ($at -lt 0) { Write-Warning "No Update function in $f; not hooked"; continue }
    $hook = "    pcall(function() require(`"A2Access`").Tick(`"$($hooks[$f])`") end) $marker"
    $new = @($lines[0..$at]) + $hook + @($lines[($at + 1)..($lines.Count - 1)])
    # Init goes after any leading Luau directive lines (--!strict), before the script's own code.
    $top = 0
    while ($top -lt $new.Count -and $new[$top] -match '^--!') { $top++ }
    $init = "pcall(function() require(`"A2Access`").Init(`"$($hooks[$f])`") end) $marker"
    if ($top -gt 0) { $new = @($new[0..($top - 1)]) + $init + @($new[$top..($new.Count - 1)]) }
    else { $new = @($init) + $new }
    Write-Lines $path $new
    "Hooked $f"
}
"Ashes 2 Access installed. Log: $env:LOCALAPPDATA\Ashes2 Access\a2access.log"
