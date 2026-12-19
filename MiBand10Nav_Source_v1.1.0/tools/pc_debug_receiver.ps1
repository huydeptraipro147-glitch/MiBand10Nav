param(
    [int]$Port = 8765
)

$ErrorActionPreference = "Stop"
$logDir = Join-Path (Split-Path -Parent $PSScriptRoot) "logs"
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$logFile = Join-Path $logDir ("iphone_debug_" + (Get-Date -Format "yyyyMMdd_HHmmss") + ".log")

$ips = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*" } |
    Select-Object -ExpandProperty IPAddress

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "  MiBand10Nav - PC Wireless Serial Debug Monitor" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan
foreach ($ip in $ips) {
    Write-Host "  Nhap URL nay tren iPhone: http://$($ip):$Port/log" -ForegroundColor Green
}
Write-Host "  File luu log: $logFile" -ForegroundColor DarkGray
Write-Host "  Nhan Ctrl+C de dung." -ForegroundColor DarkGray
Write-Host "==========================================================" -ForegroundColor Cyan

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://+:$Port/")
try {
    $listener.Start()
} catch {
    Write-Host "Khong mo duoc http://+:$Port/ (thu fallback localhost). Hay mo PowerShell bang Run as Administrator hoac mo port $Port trong Windows Firewall." -ForegroundColor Yellow
    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add("http://localhost:$Port/")
    $listener.Start()
}

try {
    while ($listener.IsListening) {
        $context = $listener.GetContext()
        $req = $context.Request
        $res = $context.Response

        $reader = New-Object System.IO.StreamReader($req.InputStream, [System.Text.Encoding]::UTF8)
        $body = $reader.ReadToEnd()
        $reader.Close()

        if (-not [string]::IsNullOrWhiteSpace($body)) {
            Add-Content -Path $logFile -Value $body -Encoding UTF8
            foreach ($line in ($body -split "`r?`n")) {
                if ([string]::IsNullOrWhiteSpace($line)) { continue }
                $color = "White"
                if ($line -match "\[ERR\]") { $color = "Red" }
                elseif ($line -match "\[WARN\]") { $color = "Yellow" }
                elseif ($line -match "\[BLE\]") { $color = "Green" }
                elseif ($line -match "\[INFO\]") { $color = "Cyan" }
                Write-Host $line -ForegroundColor $color
            }
        }

        $ack = [System.Text.Encoding]::UTF8.GetBytes("OK")
        $res.StatusCode = 200
        $res.ContentLength64 = $ack.Length
        $res.OutputStream.Write($ack, 0, $ack.Length)
        $res.Close()
    }
} finally {
    $listener.Stop()
}
