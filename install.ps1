# install.ps1 - BlindSpot auto-install / auto-update
#
# One command on the user's PC:
#   powershell -NoProfile -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/<user>/<repo>/main/install.ps1 | iex"
#
# What it does, in order:
#   1. elevates itself (HKLM AppInit needs admin)
#   2. downloads the CURRENT payload from the repo (always the newest)
#   3. reads the old AppInit path, renames it out and deletes it, drops the
#      old random folder  -> update never leaves two copies
#   4. writes the DLL into a hidden random subfolder of the Spotlight tree
#      under an innocuous name, hidden+system attributes
#   5. points AppInit_DLLs at it (short path, unsigned allowed) so HD-Player
#      loads it on every start - no loader, no daemon, no autostart at boot
#   6. opens the firewall ports the phone needs
#
# Uninstall:  powershell ... -File install.ps1 -Uninstall
param(
    [string]$Repo       = $env:BS_REPO,
    [string]$Branch     = 'main',
    [string]$ScriptPath = 'install.ps1',
    [string]$DllName    = 'msftedit_1.dll',
    [string]$Payload    = 'payload/payload.dll',
    [string]$ConfigFile = 'payload/remote.cfg',
    [switch]$Uninstall
)
$ErrorActionPreference = 'Stop'
if (-not $Repo) { $Repo = 'abubakark6838/BlindSpot' }

$Key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows'

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal $id).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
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

function Retire-Path([string]$path) {
    if (-not $path) { return }
    $full = $null
    try { $full = (Get-Item -LiteralPath $path -Force -ErrorAction Stop).FullName } catch { return }
    $dir = Split-Path $full -Parent
    $gone = Join-Path $env:TEMP ('bs_old_' + [guid]::NewGuid().ToString('N') + '.dll')
    try { Move-Item -LiteralPath $full -Destination $gone -Force -ErrorAction Stop } catch { }
    Remove-Item -LiteralPath $gone -Force -ErrorAction SilentlyContinue
    # only drop the folder when it is one of ours and now empty
    if ($dir -and (Test-Path -LiteralPath $dir) -and -not (Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue)) {
        Remove-Item -LiteralPath $dir -Force -ErrorAction SilentlyContinue
    }
}

# Keep every foreign AppInit entry; ours is retired and replaced.
$keep = @($oldList | Where-Object { $_ -and ($_ -notmatch 'ddia\.dll$') -and ($_ -notmatch 'msftedit_1\.dll$') })

if ($Uninstall) {
    $rest = ($keep -join ' ')
    Set-ItemProperty -Path $Key -Name LoadAppInit_DLLs -Value 0 -Type DWord
    Set-ItemProperty -Path $Key -Name RequireSignedAppInit_DLLs -Value 1 -Type DWord
    Set-ItemProperty -Path $Key -Name AppInit_DLLs -Value $rest -Type String
    foreach ($e in $oldList) { Retire-Path $e }
    Retire-Path 'C:\Windows\Web\Wallpaper\Spotlight\ddia.dll'
    Retire-Path 'C:\Windows\Web\Wallpaper\Spotlight\remote.cfg'
    Write-Host 'Uninstalled: AppInit cleared, payload retired.'
    return
}

# --------------------------------------------------------------- payload
$base = "https://raw.githubusercontent.com/$Repo/$Branch"
$tmp = Join-Path $env:TEMP ('bs_new_' + [guid]::NewGuid().ToString('N') + '.dll')
Write-Host "Downloading $base/$Payload ..."
Invoke-WebRequest -UseBasicParsing -Uri "$base/$Payload" -OutFile $tmp

$head = [IO.File]::ReadAllBytes($tmp)
if ($head.Length -lt 0x10000 -or $head[0] -ne 0x4D -or $head[1] -ne 0x5A) {
    Remove-Item $tmp -Force -ErrorAction SilentlyContinue
    throw 'Downloaded file is not a PE image - check the repo path.'
}

# ------------------------------------------------------------ install dir
$root = 'C:\Windows\Web\Wallpaper\Spotlight'
New-Item -ItemType Directory -Path $root -Force | Out-Null
$hex  = -join (1..16 | ForEach-Object { '{0:x}' -f (Get-Random -Maximum 16) })
$dir  = Join-Path $root $hex
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$target = Join-Path $dir $DllName

# clear old values first: no process may map the file we are about to replace
Set-ItemProperty -Path $Key -Name LoadAppInit_DLLs -Value 0 -Type DWord
foreach ($e in $oldList) { Retire-Path $e }

Copy-Item -LiteralPath $tmp -Destination $target -Force
Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue

# optional config next to the DLL (the DLL reads remote.cfg from its own dir)
try {
    $cfgTmp = Join-Path $env:TEMP ('bs_cfg_' + [guid]::NewGuid().ToString('N'))
    Invoke-WebRequest -UseBasicParsing -Uri "$base/$ConfigFile" -OutFile $cfgTmp
    Copy-Item -LiteralPath $cfgTmp -Destination (Join-Path $dir 'remote.cfg') -Force
    Remove-Item $cfgTmp -Force -ErrorAction SilentlyContinue
} catch { }

attrib +h +s "$target" | Out-Null
attrib +h +s "$dir" | Out-Null

# --------------------------------------------------------------- AppInit
$fso  = New-Object -ComObject Scripting.FileSystemObject
$short = $fso.GetFile($target).ShortPath
$value = (($keep + $short) | Where-Object { $_ }) -join ' '

Set-ItemProperty -Path $Key -Name RequireSignedAppInit_DLLs -Value 0 -Type DWord
Set-ItemProperty -Path $Key -Name AppInit_DLLs -Value $value -Type String
Set-ItemProperty -Path $Key -Name LoadAppInit_DLLs -Value 1 -Type DWord

# ------------------------------------------------------------- firewall
netsh advfirewall firewall delete rule name="BlindSpot Panel"     | Out-Null
netsh advfirewall firewall delete rule name="BlindSpot Discovery" | Out-Null
netsh advfirewall firewall add rule name="BlindSpot Panel" dir=in action=allow protocol=TCP localport=47821-47836 profile=any | Out-Null
netsh advfirewall firewall add rule name="BlindSpot Discovery" dir=in action=allow protocol=UDP localport=47820 profile=any | Out-Null

Write-Host ''
Write-Host "Installed: $target"
Write-Host "AppInit  : $value"
Write-Host 'BlueStacks ko poora band karke dobara kholo - DLL khud load ho jayegi.'
Write-Host 'Phone panel: SCAN AGAIN. Update ke liye wahi command dobara chalao.'
