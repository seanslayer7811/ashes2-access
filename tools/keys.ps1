# Types keys into the running game as real keystrokes (brings it to the front), then prints the new mod
# log lines. Usage: tools\keys.ps1 Down Down Enter Wait Esc ...
# Names: Up Down Left Right Enter Space Esc Tab Home End PgUp PgDn Del Ins F1..F12, letters, Ctrl+/Shift+ prefix,
# Wait (2.5 s), Wait10 (10 s).
param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Keys)
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class KI {
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
  [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint type);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  public static void Key(byte vk, bool up) {
    uint ext = ((vk >= 0x21 && vk <= 0x28) || vk == 0x2D || vk == 0x2E) ? 1u : 0u;
    keybd_event(vk, (byte)MapVirtualKey(vk, 0), (up ? 2u : 0u) | ext, UIntPtr.Zero);
  }
}
'@
$vk = @{ Up = 0x26; Down = 0x28; Left = 0x25; Right = 0x27; Enter = 0x0D; Space = 0x20; Esc = 0x1B; Tab = 0x09; Home = 0x24; End = 0x23;
         PgUp = 0x21; PgDn = 0x22; Del = 0x2E; Ins = 0x2D; Back = 0x08 }
for ($i = 1; $i -le 12; $i++) { $vk["F$i"] = 0x6F + $i }
$log = "$env:LOCALAPPDATA\Ashes2 Access\a2access.log"
$before = (Get-Content $log).Count
$p = Get-Process Ashes2 -ErrorAction Stop
[KI]::SetForegroundWindow($p.MainWindowHandle) | Out-Null
Start-Sleep -Milliseconds 400
foreach ($k in $Keys) {
    if ($k -eq 'Wait') { Start-Sleep -Milliseconds 2500; continue }
    if ($k -eq 'Wait10') { Start-Sleep -Seconds 10; continue }
    $mod = $null
    if ($k -match '^(Ctrl|Shift|Alt)\+(.+)$') { $mod = @{ Ctrl = 0x11; Shift = 0x10; Alt = 0x12 }[$Matches[1]]; $k = $Matches[2] }
    if ($mod) { [KI]::Key($mod, $false); Start-Sleep -Milliseconds 60 }
    $code = $vk[$k]; if (-not $code -and $k.Length -eq 1) { $code = [int][char]$k.ToUpper() }
    if (-not $code) { Write-Warning "unknown key $k"; continue }
    [KI]::Key($code, $false); Start-Sleep -Milliseconds 90; [KI]::Key($code, $true)
    if ($mod) { Start-Sleep -Milliseconds 60; [KI]::Key($mod, $true) }
    Start-Sleep -Milliseconds 600
}
Start-Sleep -Milliseconds 800
Get-Content $log | Select-Object -Skip $before | Where-Object { $_ -notmatch '^\d+ SPOKEN' }
