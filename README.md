# BlindSpot auto-install / auto-update

One command installs the payload into a hidden folder and arms it so BlueStacks
loads it on every start. Running the same command again updates it: the old copy
is retired and the new one installed.

## Install / update
#
# The repo is PRIVATE, so raw.githubusercontent needs a GitHub login. On a PC
# that is already signed in to GitHub (git credential manager), this command
# does the whole setup:
#
#   powershell -NoProfile -ExecutionPolicy Bypass -Command "$c=Join-Path $env:TEMP 'bsupd'; if(Test-Path $c){Remove-Item $c -Recurse -Force}; git clone https://github.com/abubakark6838/BlindSpot $c; & \"$c\install.ps1\""
#
# For users who are NOT signed in, the repo has to be public (or they need a
# token): a private raw URL returns 404 without auth.
#
# Uninstall: append -Uninstall to the install.ps1 call.

## What it does

1. elevates (UAC) because `AppInit_DLLs` lives in HKLM
2. downloads the newest `payload/payload.dll` from this repo
3. retires the previously installed DLL and its random folder
4. installs to `C:\Windows\Web\Wallpaper\Spotlight\<random>\msftedit_1.dll`
   (hidden + system), name overridable with `-DllName`
5. sets `AppInit_DLLs` (short path, unsigned allowed) so HD-Player loads it
6. opens firewall TCP 47821-47836 + UDP 47820

After install, close BlueStacks fully and reopen it. On the phone: SCAN AGAIN.

## Layout

```
install.ps1            installer/updater (also supports -Uninstall)
install.cmd            local wrapper
payload/payload.dll    the payload (src\bin\dbghelp.dll)
payload/remote.cfg     optional (key=/bind=/port=)
```
