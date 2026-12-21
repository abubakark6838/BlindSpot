# status.ps1 - one-shot live status of the BlindSpot payload.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/abubakark6838/BlindSpot/main/status.ps1 | iex"
#
# Reads Local\EdgeUpdSt (published by the DLL inside HD-Player) and prints the
# same fields the loader's --status shows, including the hex-aim counters that
# say WHY aimbot did nothing (snap/matrix/cam/target/collider/slot/write).

$code = @'
using System;
using System.Runtime.InteropServices;
public static class BsSt {
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] public static extern IntPtr OpenFileMapping(uint a, bool i, string n);
  [DllImport("kernel32.dll", SetLastError=true)] public static extern IntPtr MapViewOfFile(IntPtr h, uint a, uint hi, uint lo, UIntPtr s);
  [DllImport("kernel32.dll")] public static extern bool UnmapViewOfFile(IntPtr p);
  [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr h);
}
'@
Add-Type -TypeDefinition $code

$h = [BsSt]::OpenFileMapping(0x0004, $false, 'Local\EdgeUpdSt')
if ($h -eq [IntPtr]::Zero) {
    Write-Host 'payload: NOT loaded (no status mapping)'
} else {
    $p = [BsSt]::MapViewOfFile($h, 0x0004, 0, 0, [UIntPtr]::new(132))
    if ($p -eq [IntPtr]::Zero) {
        Write-Host 'payload: mapping open failed'
    } else {
        $m = [System.Runtime.InteropServices.Marshal]
        $u = { param($o) $m::ReadInt32($p, $o) }
        $failBytes = @(); for ($i = 0; $i -lt 24; $i++) { $b = $m::ReadByte($p, 48 + $i); if ($b -eq 0) { break }; $failBytes += $b }
        $fail = -join ($failBytes | ForEach-Object { [char]$_ })
        $stateName = switch (& $u 72) { 3 { 'LOCKED' } 2 { 'selecting' } 1 { 'waiting' } default { 'off' } }
        Write-Host ('payload  : LIVE  stage={0} hook={1} overlay={2} esp={3} aim={4} frames={5}' -f (& $u 4), (& $u 8), (& $u 12), (& $u 16), (& $u 20), (& $u 24))
        Write-Host ('license  : {0}' -f $(if ((& $u 40) -eq 1) { 'ARMED (valid session)' } else { 'not armed - no valid session, offsets inactive' }))
        Write-Host ('fail     : {0}' -f $(if ($fail) { $fail } else { '-' }))
        Write-Host ('hex      : state={0} entries={1} cand={2} target=0x{3:X} reason={4} writes={5}' -f $stateName, (& $u 76), (& $u 80), (& $u 84), (& $u 88), (& $u 92))
        Write-Host ('counters : attempts={0} snap={1} matrix={2} cam={3} target={4} collider={5} slot={6} write={7} restore={8}' -f (& $u 96), (& $u 100), (& $u 104), (& $u 108), (& $u 112), (& $u 116), (& $u 120), (& $u 124), (& $u 128))
        [BsSt]::UnmapViewOfFile($p) | Out-Null
    }
    [BsSt]::CloseHandle($h) | Out-Null
}

$hd = Get-Process HD-Player -ErrorAction SilentlyContinue | Select-Object -First 1
if ($hd) { Write-Host ('HD-Player: pid={0} started={1}' -f $hd.Id, $hd.StartTime) } else { Write-Host 'HD-Player: not running' }
$ports = Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object { $_.LocalPort -ge 47820 -and $_.LocalPort -le 47836 } | Select-Object -ExpandProperty LocalPort
Write-Host ('listeners: {0}' -f $(if ($ports) { ($ports -join ',') } else { 'none' }))
