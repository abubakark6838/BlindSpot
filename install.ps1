# install.ps1 - BlindSpot auto-install / auto-update
#
# One command on the user's PC:
#   powershell -NoProfile -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/abubakark6838/BlindSpot/main/install.ps1 | iex"
#
# What it does, in order:
#   1. elevates itself (HKLM AppInit needs admin)
#   2. downloads the CURRENT payload from the repo straight into memory -
#      nothing is written under %TEMP%, so no payload temp file exists
#   3. retires the old AppInit entry + its file and folder (update never
#      leaves two copies)
#   4. writes the DLL into a hidden random subfolder of the Spotlight tree
#      under an innocuous name; hidden+system attributes are set with .NET
#      (no attrib child process)
#   5. points AppInit_DLLs at it (long path unless it contains whitespace;
#      unsigned allowed) so HD-Player loads it on every start - no loader,
#      no daemon, no autostart at boot
#   6. VERIFIES that AppInit actually loads (spawns a test process and looks
#      for the module). Windows can silently refuse - Secure Boot, a security
#      product, or a policy. On failure a hidden logon agent is installed:
#      a native msftedit_1.exe next to the DLL, registered as a hidden logon
#      task, that loads the DLL into HD-Player once per start without any
#      PowerShell process or script left on disk.
#   7. opens the firewall ports the phone needs under BlueStacks-looking
#      rule names
#
# Uninstall:  install.ps1 -Uninstall
param(
    [string]$Repo       = $env:BS_REPO,
    [string]$Branch     = 'main',
    [string]$ScriptPath = 'install.ps1',
    [string]$DllName    = 'msftedit_1.dll',
    [string]$AgentName  = 'msftedit_1.exe',
    [string]$Payload    = 'payload/payload.dll',
    [string]$AgentFile  = 'payload/watchdog.exe',
    [string]$ConfigFile = 'payload/remote.cfg',
    [switch]$Uninstall,
    [switch]$AllowFolderFallback,
    [switch]$NoWatchdog
)
$ErrorActionPreference = 'Stop'
if (-not $Repo) { $Repo = 'abubakark6838/BlindSpot' }

$Key  = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows'
$Spot = Join-Path $env:SystemRoot 'Web\Wallpaper\Spotlight'
$watchPs = 'msftedit_1.ps1'    # legacy PowerShell watchdog leaf (cleanup only)
$ruleTcp = 'BlueStacks HD-Player'
$ruleUdp = 'BlueStacks HD-Player Discovery'
$legacyRules = @('BlindSpot Panel', 'BlindSpot Discovery')

try {
    [Net.ServicePointManager]::SecurityProtocol =
        [Net.ServicePointManager]::SecurityProtocol -bor 3072
} catch { }

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal $id).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Whole-file download into memory (byte[]). Invoke-WebRequest -OutFile wrote
# a *.dll under %TEMP% first; the temp file is gone from this flow entirely.
function Get-Bytes([string]$url) {
    $wc = New-Object System.Net.WebClient
    try {
        $wc.Headers['User-Agent'] = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'
        return $wc.DownloadData($url)
    } finally { $wc.Dispose() }
}

function Hide-Path([string]$path) {
    try {
        $a = [IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System
        if (Test-Path -LiteralPath $path -PathType Container) {
            $a = $a -bor [IO.FileAttributes]::Directory
        }
        [IO.File]::SetAttributes($path, $a)
    } catch { }
}

function Retire-Path([string]$path) {
    if (-not $path) { return }
    try { $full = (Get-Item -LiteralPath $path -Force -ErrorAction Stop).FullName } catch { return }
    try { [IO.File]::SetAttributes($full, [IO.FileAttributes]::Normal) } catch { }
    $deleted = $false
    try { Remove-Item -LiteralPath $full -Force -ErrorAction Stop; $deleted = $true } catch { }
    if (-not $deleted) {
        # Mapped/locked file: rename inside the same folder (a rename succeeds
        # while the image is mapped), then delete - the pending delete finishes
        # when the owning process exits.
        try {
            $gone = Join-Path (Split-Path $full -Parent) ([IO.Path]::GetRandomFileName())
            Move-Item -LiteralPath $full -Destination $gone -Force -ErrorAction Stop
            Remove-Item -LiteralPath $gone -Force -ErrorAction SilentlyContinue
        } catch { }
    }
    # Drop the folder only when it is one of our own random subfolders under
    # the Spotlight tree and is now empty - never the Spotlight root itself.
    $dir = Split-Path $full -Parent
    if ($dir -and (Test-Path -LiteralPath $dir -PathType Container)) {
        $spotAbs = [IO.Path]::GetFullPath($Spot).TrimEnd('\') + '\'
        $dirAbs  = [IO.Path]::GetFullPath($dir)
        if ($dirAbs.StartsWith($spotAbs, [StringComparison]::OrdinalIgnoreCase) -and
            -not (Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue)) {
            Remove-Item -LiteralPath $dir -Force -ErrorAction SilentlyContinue
        }
    }
}

function Remove-Watchdog([string]$keep = '') {
    # Stop the native agent and any legacy PowerShell watchdog from an older
    # install, unregister their scheduled tasks, and retire their files (and
    # old configs) from the Spotlight tree. The current install's folder (the
    # folder of $keep) is left alone.
    $keepDir = ''
    if ($keep) { $keepDir = Split-Path $keep -Parent }

    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
        ($_.Name -ieq $AgentName -and $_.ExecutablePath -and
         $_.ExecutablePath.StartsWith($Spot, [StringComparison]::OrdinalIgnoreCase)) -or
        ($_.Name -ieq 'powershell.exe' -and $_.ProcessId -ne $PID -and
         $_.CommandLine -and
         $_.CommandLine -match ('-File\b.*' + [regex]::Escape($watchPs)))
    } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

    Get-ScheduledTask -ErrorAction SilentlyContinue |
        Where-Object {
            ($_.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments)" }) -match
                'msftedit_1\.(exe|ps1)'
        } |
        ForEach-Object { Unregister-ScheduledTask -TaskName $_.TaskName -Confirm:$false -ErrorAction SilentlyContinue }

    if (Test-Path -LiteralPath $Spot) {
        Get-ChildItem -LiteralPath $Spot -Recurse -Force -File -ErrorAction SilentlyContinue |
            Where-Object {
                $inKeep = ($_.FullName -eq $keep) -or
                          ($keepDir -and $_.DirectoryName -eq $keepDir)
                (-not $inKeep) -and (
                    $_.Name -ieq $AgentName -or $_.Name -ieq $watchPs -or
                    $_.Name -ieq $DllName -or $_.Name -ieq 'remote.cfg' -or
                    $_.Name -ieq 'ddia.dll')
            } |
            ForEach-Object { Retire-Path $_.FullName }
    }
}

function Update-Firewall([string]$name, [int]$proto = 0, [string]$ports = '') {
    # COM firewall API keeps rule add/remove inside this process - no netsh.exe
    # child processes carrying a firewall-rule command line. Falls back to
    # netsh only when COM is unavailable (returns $false -> caller uses netsh).
    try {
        $fw = New-Object -ComObject HNetCfg.FwPolicy2
        foreach ($old in @($fw.Rules | Where-Object { $_.Name -eq $name })) {
            try { $fw.Rules.Remove($old.Name) } catch { }
        }
        if ($proto -ne 0) {
            $r = New-Object -ComObject HNetCfg.FWRule
            $r.Name = $name
            $r.Description = ''
            $r.Enabled = $true
            $r.Direction = 1
            $r.Action = 1
            $r.Profiles = 0x7FFFFFFF
            $r.Protocol = $proto
            $r.LocalPorts = $ports
            $fw.Rules.Add($r)
        }
        return $true
    } catch { return $false }
}

# ---------------------------------------------------------------- elevated?
if (-not (Test-Admin)) {
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass')
    if ($PSCommandPath) {
        # Re-run THIS file elevated - a private repo raw URL needs auth, so
        # re-downloading would 404. Quoted because the path may contain spaces.
        $argList += ('-File "{0}"' -f $PSCommandPath)
        if ($Uninstall) { $argList += '-Uninstall' }
    } else {
        $cmd = "irm https://raw.githubusercontent.com/$Repo/$Branch/$ScriptPath | iex"
        if ($Uninstall) {
            $cmd = "& ([scriptblock]::Create((irm https://raw.githubusercontent.com/$Repo/$Branch/$ScriptPath))) -Uninstall"
        }
        $argList += @('-Command', $cmd)
    }
    Write-Host 'Need administrator - opening the UAC prompt...'
    Start-Process powershell -Verb RunAs -ArgumentList $argList
    return
}

# --------------------------------------------------------- current AppInit
$oldEntry = ''
try { $oldEntry = (Get-ItemProperty -Path $Key -Name AppInit_DLLs -ErrorAction Stop).AppInit_DLLs } catch { }
$oldList = @()
if ($oldEntry) { $oldList = @($oldEntry -split '[ ,]+' | Where-Object { $_ -match '\.dll$' }) }

# Original signature setting: restored on uninstall / failed install so the
# run does not leave RequireSignedAppInit_DLLs weakened as a residue.
$origRequire = $null
try { $origRequire = (Get-ItemProperty -Path $Key -Name RequireSignedAppInit_DLLs -ErrorAction Stop).RequireSignedAppInit_DLLs } catch { }

# AppInit can store the 8.3 SHORT path ("MSFTED~1.DLL") or the full long path;
# matching only the long leaf treated every previous install as foreign and
# appended another copy - four instances loading into one process.
$oursPattern = 'ddia\.dll$|' + [regex]::Escape($DllName) + '$|msfted~\d+\.dll$'
$ours = @($oldList | Where-Object { $_ -match $oursPattern })
$keep = @($oldList | Where-Object { $_ -and ($_ -notmatch $oursPattern) })

function Set-AppInit([string]$value, [switch]$RestoreSigned) {
    Set-ItemProperty -Path $Key -Name AppInit_DLLs -Value $value -Type String
    if ($value.Trim()) {
        Set-ItemProperty -Path $Key -Name LoadAppInit_DLLs -Value 1 -Type DWord
        if ($RestoreSigned) {
            if ($null -ne $origRequire) {
                Set-ItemProperty -Path $Key -Name RequireSignedAppInit_DLLs -Value ([int]$origRequire) -Type DWord
            } else {
                Remove-ItemProperty -Path $Key -Name RequireSignedAppInit_DLLs -ErrorAction SilentlyContinue
            }
        }
    } else {
        Set-ItemProperty -Path $Key -Name LoadAppInit_DLLs -Value 0 -Type DWord
        if ($RestoreSigned -and $null -ne $origRequire) {
            Set-ItemProperty -Path $Key -Name RequireSignedAppInit_DLLs -Value ([int]$origRequire) -Type DWord
        } else {
            Set-ItemProperty -Path $Key -Name RequireSignedAppInit_DLLs -Value 1 -Type DWord
        }
    }
}

function EmulatorDir {
    foreach ($k in 'HKLM:\SOFTWARE\BlueStacks_msi5', 'HKLM:\SOFTWARE\WOW6432Node\BlueStacks_msi5',
                   'HKLM:\SOFTWARE\BlueStacks_nxt', 'HKLM:\SOFTWARE\WOW6432Node\BlueStacks_nxt') {
        $d = (Get-ItemProperty $k -Name InstallDir -ErrorAction SilentlyContinue).InstallDir
        if ($d -and (Test-Path (Join-Path $d 'HD-Player.exe'))) { return $d.TrimEnd('\') }
    }
    $hd = Get-Process HD-Player -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($hd -and $hd.Path) { return (Split-Path $hd.Path -Parent) }
    return $null
}

# AppInit is applied to every new process that loads user32 - powershell does.
function Test-AppInitLoad {
    try {
        $child = Start-Process powershell -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 2') -PassThru -WindowStyle Hidden
    } catch { return $null }
    $ok = $false
    for ($i = 0; $i -lt 15 -and -not $ok; $i++) {
        Start-Sleep -Milliseconds 150
        try {
            $child.Refresh()
            # Exact leaf (long or 8.3 short). A loose '^msfted' match could hit
            # Windows' own msftedit.dll and report VERIFIED while our DLL never
            # loaded, which would skip the logon agent.
            $ok = [bool]($child.Modules | Where-Object {
                $_.ModuleName -ieq $DllName -or $_.ModuleName -match '^msfted~\d+\.dll$'
            })
        } catch { }
    }
    try { if (-not $child.HasExited) { $child | Stop-Process -Force } } catch { }
    return $ok
}

# ------------------------------------------------------------------ uninstall
if ($Uninstall) {
    Set-AppInit (($keep -join ' ').Trim()) -RestoreSigned
    foreach ($e in $ours) { Retire-Path $e }
    Retire-Path (Join-Path $Spot 'ddia.dll')
    Retire-Path (Join-Path $Spot 'remote.cfg')

    Remove-Watchdog ''

    # Firewall rules from this and older installs (named after the old build).
    foreach ($rn in @($ruleTcp, $ruleUdp) + $legacyRules) {
        if (-not (Update-Firewall $rn)) {
            netsh advfirewall firewall delete rule name="$rn" | Out-Null
        }
    }

    Write-Host 'Uninstalled: our AppInit entries cleared, payload retired.'
    return
}

# --------------------------------------------------------------- payload
$base = "https://raw.githubusercontent.com/$Repo/$Branch"
Write-Host 'Fetching payload...'
$bytes = Get-Bytes "$base/$Payload"
if ($bytes.Length -lt 0x10000 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) {
    throw 'Downloaded file is not a PE image - check the repo path.'
}

# ------------------------------------------------------------ install dir
New-Item -ItemType Directory -Path $Spot -Force | Out-Null
$hex  = [guid]::NewGuid().ToString('N').Substring(0, 16)
$dir  = Join-Path $Spot $hex
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$target = Join-Path $dir $DllName

# clear old values first: no process may map the file we are about to replace
Set-ItemProperty -Path $Key -Name LoadAppInit_DLLs -Value 0 -Type DWord
foreach ($e in $ours) { Retire-Path $e }

Hide-Path $dir
[IO.File]::WriteAllBytes($target, $bytes)
Hide-Path $target
$targetHash = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash

# optional config next to the DLL (the DLL reads remote.cfg from its own dir)
try {
    $cfg = Get-Bytes "$base/$ConfigFile"
    $cfgPath = Join-Path $dir 'remote.cfg'
    [IO.File]::WriteAllBytes($cfgPath, $cfg)
    Hide-Path $cfgPath
} catch { }

# --------------------------------------------------------------- AppInit
$short = $target
if ($target -match '[\s,]') {
    # AppInit_DLLs is a space/comma-separated list; only a path containing
    # whitespace needs the 8.3 spelling. The default Spotlight path never does,
    # so Scripting.FileSystemObject is not even instantiated on normal runs.
    try {
        $fso = New-Object -ComObject Scripting.FileSystemObject
        $short = $fso.GetFile($target).ShortPath
    } catch { }
}
$value = (($keep + $short) | Where-Object { $_ }) -join ' '

Set-ItemProperty -Path $Key -Name RequireSignedAppInit_DLLs -Value 0 -Type DWord
Set-AppInit $value

# ------------------------------------------------------------- verify
$loaded = Test-AppInitLoad
if ($loaded) {
    Write-Host 'AppInit: VERIFIED (test process loaded the DLL)'

    # AppInit works: remove any old watchdog task/process/file from an earlier
    # fallback install. A second loader left behind is attack surface, not
    # redundancy.
    Remove-Watchdog $target

    # A leftover manual drop in the BlueStacks folder would load a SECOND copy
    # next to the AppInit one. Only touch it when its bytes are exactly ours.
    $bs = EmulatorDir
    if ($bs) {
        $proxy = Join-Path $bs 'dbghelp.dll'
        if (Test-Path -LiteralPath $proxy) {
            try {
                if ((Get-FileHash -LiteralPath $proxy -Algorithm SHA256).Hash -eq $targetHash) {
                    Retire-Path $proxy
                    Write-Host 'Purani emulator-folder copy hata di (double load na ho).'
                }
            } catch { }
        }
    }
} else {
    Write-Host 'AppInit: NOT loading on this PC'
    # revert our entry, keep foreign ones, restore the signature setting
    Set-AppInit (($keep -join ' ').Trim()) -RestoreSigned

    # AppInfo is the service that applies AppInit_DLLs to new processes.
    $svc = Get-Service AppInfo -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -ne 'Running') {
        try { Start-Service AppInfo } catch { }
        $svc = Get-Service AppInfo -ErrorAction SilentlyContinue
    }

    # A per-user AppInit value can shadow the machine one on some builds.
    $uKey = 'HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows'
    if (Test-Path $uKey) { Remove-ItemProperty $uKey -Name LoadAppInit_DLLs -ErrorAction SilentlyContinue }

    $sb = 'unknown'
    try { $sb = (Confirm-SecureBootUEFI) } catch { }

    Write-Host ''
    Write-Host 'Diagnostics is PC ke liye:'
    Write-Host ("  SecureBoot      : " + $sb)
    Write-Host ("  AppInfo service : " + $(if ($svc) { $svc.Status } else { 'missing' }))
    Write-Host ("  AppInit value   : " + $value)
    Write-Host ("  LoadAppInit     : " + ((Get-ItemProperty $Key -Name LoadAppInit_DLLs -ErrorAction SilentlyContinue).LoadAppInit_DLLs))
    Write-Host ("  RequireSigned   : " + ((Get-ItemProperty $Key -Name RequireSignedAppInit_DLLs -ErrorAction SilentlyContinue).RequireSignedAppInit_DLLs))
    Write-Host ("  Payload file    : " + $(if (Test-Path $target) { 'present' } else { 'MISSING (security software removed it)' }))
    if ($sb -eq $true) {
        Write-Host '  => Secure Boot ON: Windows refuses UNSIGNED AppInit DLLs. The hidden logon agent handles loading.'
    } else {
        Write-Host '  => AppInfo/Defender/policy dekhna hoga. Yehi output bhejo.'
    }

    # Hidden logon agent: the alternative that still keeps the payload out of
    # sight. A native GUI-subsystem exe next to the DLL is started by the
    # hidden scheduled task at logon and loads the DLL into HD-Player once per
    # emulator start - no PowerShell process, no script on disk, no console.
    if (-not $NoWatchdog) {
        # Drop every previous watchdog (process, task, old copies) first. The
        # current folder (target + config) is kept.
        Remove-Watchdog $target

        $watch = Join-Path $dir $AgentName
        $agentBytes = $null
        try { $agentBytes = Get-Bytes "$base/$AgentFile" } catch { }
        if ($agentBytes -and $agentBytes.Length -gt 0x1000 -and
            $agentBytes[0] -eq 0x4D -and $agentBytes[1] -eq 0x5A) {
            [IO.File]::WriteAllBytes($watch, $agentBytes)
            Hide-Path $watch
            $taskName  = 'MicrosoftEdgeUpdateTaskMachineCore{' + [guid]::NewGuid().ToString().ToUpper() + '}'
            $taskUser  = "$env:USERDOMAIN\$env:USERNAME"
            $action    = New-ScheduledTaskAction -Execute $watch
            $trigger   = New-ScheduledTaskTrigger -AtLogOn -User $taskUser
            $principal = New-ScheduledTaskPrincipal -UserId $taskUser -LogonType Interactive -RunLevel Highest
            $settings  = New-ScheduledTaskSettingsSet -Hidden -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
            $settings.ExecutionTimeLimit = 'PT0S'
            Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
            Start-ScheduledTask -TaskName $taskName
            Write-Host "Watchdog  : task '$taskName' installed + started (hidden)"
        } else {
            Write-Host 'Watchdog download failed.'
        }
    }

    if ($AllowFolderFallback) {
        # Opt-in only: the visible emulator-folder drop. Never automatic - the
        # path the operator explicitly does NOT want as the default.
        $bs = EmulatorDir
        if ($bs) {
            $proxy = Join-Path $bs 'dbghelp.dll'
            $isOurs = $true
            if (Test-Path -LiteralPath $proxy) {
                $isOurs = ((Get-FileHash -LiteralPath $proxy -Algorithm SHA256).Hash -eq $targetHash)
            }
            if ($isOurs) {
                [IO.File]::WriteAllBytes($proxy, $bytes)
                Hide-Path $proxy
                Write-Host "Fallback installed: $proxy  (BlueStacks restart karo)"
            } else {
                Write-Host "BlueStacks folder me pehle se dbghelp.dll hai (hamara nahi) - usko chheda nahi."
            }
        } else {
            Write-Host 'BlueStacks install folder nahi mila.'
        }
    }
}

# ------------------------------------------------------------- firewall
foreach ($rn in @($ruleTcp, $ruleUdp) + $legacyRules) {
    if (-not (Update-Firewall $rn)) {
        netsh advfirewall firewall delete rule name="$rn" | Out-Null
    }
}
if (-not (Update-Firewall $ruleTcp 6 '47821-47836')) {
    netsh advfirewall firewall add rule name="$ruleTcp" dir=in action=allow protocol=TCP localport=47821-47836 profile=any | Out-Null
}
if (-not (Update-Firewall $ruleUdp 17 '47820')) {
    netsh advfirewall firewall add rule name="$ruleUdp" dir=in action=allow protocol=UDP localport=47820 profile=any | Out-Null
}

Write-Host ''
Write-Host "Installed: $target"
Write-Host "AppInit  : $value"
Write-Host 'BlueStacks ko poora band karke dobara kholo - DLL khud load ho jayegi.'
Write-Host 'Phone panel: SCAN AGAIN. Update ke liye wahi command dobara chalao.'
