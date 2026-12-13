# Print what the board sends over its USB serial port for a few seconds.
#   powershell -File read_uart.ps1 [-Port COM5] [-Seconds 4] [-Send "+"]
# -Send writes those characters first, one every 100 ms.
param([string]$Port = 'COM5', [double]$Seconds = 4, [string]$Send = '')
$p = New-Object System.IO.Ports.SerialPort $Port, 115200, 'None', 8, 'One'
try {
    $p.Open()
    # the board's USB bridge hands over about 4 KB it buffered while nobody was listening: drop that
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 800) { $null = $p.ReadExisting(); Start-Sleep -Milliseconds 50 }
    foreach ($c in $Send.ToCharArray()) { $p.Write([string]$c); Start-Sleep -Milliseconds 100 }
    $p.DiscardInBuffer()
    $sw = [Diagnostics.Stopwatch]::StartNew(); $buf = ''
    while ($sw.Elapsed.TotalSeconds -lt $Seconds) { $buf += $p.ReadExisting(); Start-Sleep -Milliseconds 50 }
    $buf
} finally { if ($p.IsOpen) { $p.Close() } }
