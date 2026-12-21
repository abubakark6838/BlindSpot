# panic.ps1 - force every feature OFF from the PC side, then print STATE.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/abubakark6838/BlindSpot/main/panic.ps1 | iex"
#
# Why: when the phone toggle stops turning ESP off, this separates the two
# causes. If the boxes disappear after this, the DLL is fine and the phone app
# is not sending (or is connected to another payload instance). If they stay,
# a second payload instance is drawing - check `listeners` in status.ps1.
$ErrorActionPreference = 'Stop'

try {
    $c = New-Object System.Net.Sockets.TcpClient
    $c.Connect('127.0.0.1', 47821)
    $s = $c.GetStream()
    $enc = New-Object System.Text.UTF8Encoding($false)
    $w = New-Object System.IO.StreamWriter($s, $enc)
    $w.NewLine = "`n"
    $w.AutoFlush = $true
    $r = New-Object System.IO.StreamReader($s, $enc)

    function Send([string]$line) {
        $w.WriteLine($line)
        $rep = $r.ReadLine()
        Write-Host ('{0} -> {1}' -f $line, $rep)
    }

    Send 'AUTH operator-probe'
    foreach ($f in 'esp', 'box', 'line', 'skeleton', 'health', 'name', 'distance',
                   'weapon', 'snapline', 'offscreen', 'glow', 'aim', 'stream') {
        Send "SET $f 0"
    }
    Send 'STATE'
    $c.Close()
} catch {
    Write-Host "control channel failed: $($_.Exception.Message)"
    Write-Host 'Is the payload running? (status.ps1)'
}
