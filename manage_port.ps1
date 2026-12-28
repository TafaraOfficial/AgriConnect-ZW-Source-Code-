param(
    [ValidateSet("start", "stop", "status", "restart")]
    [string]$Action = "start",
    [ValidateRange(1, 65535)]
    [int]$Port = 5000,
    [ValidateRange(1, 600)]
    [int]$StartupTimeoutSeconds = 60
)

$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $root

$pidFile = Join-Path $root ".agriconnect-app.pid"
$stdoutFile = Join-Path $root ".agriconnect-app.stdout.log"
$stderrFile = Join-Path $root ".agriconnect-app.stderr.log"
$pythonExe = Join-Path $root ".venv\Scripts\python.exe"
$url = "http://127.0.0.1:$Port/"
$healthUrl = "$url" + "health"

function Get-AppProcess {
    if (-not (Test-Path $pidFile)) {
        return $null
    }

    $pidValue = (Get-Content $pidFile -Raw).Trim()
    if (-not [int]::TryParse($pidValue, [ref]$null)) {
        Remove-Item $pidFile -Force -ErrorAction SilentlyContinue
        return $null
    }

    $process = Get-Process -Id ([int]$pidValue) -ErrorAction SilentlyContinue
    if ($null -ne $process -and $process.HasExited) {
        Remove-Item $pidFile -Force -ErrorAction SilentlyContinue
        return $null
    }
    return $process
}

function Test-AppUrl {
    try {
        $response = Invoke-WebRequest -Uri $healthUrl -UseBasicParsing -TimeoutSec 3
        return [int]$response.StatusCode
    }
    catch {
        return $null
    }
}

function Stop-App {
    $process = Get-AppProcess
    if ($null -eq $process) {
        Remove-Item $pidFile -Force -ErrorAction SilentlyContinue
        Write-Host "AgriConnect ZW is not running."
        return
    }

    Stop-Process -Id $process.Id -Force
    Remove-Item $pidFile -Force -ErrorAction SilentlyContinue
    Write-Host "Stopped AgriConnect ZW (PID $($process.Id))."
}

function Start-App {
    $existing = Get-AppProcess
    if ($null -ne $existing) {
        $statusCode = Test-AppUrl
        if ($null -ne $statusCode) {
            Write-Host "AgriConnect ZW is already running (PID $($existing.Id), HTTP $statusCode)."
            return
        }
    }

    if (-not (Test-Path $pythonExe)) {
        throw "Virtual environment not found at $pythonExe. Run .\run_all.ps1 once to create it."
    }

    Remove-Item $stdoutFile, $stderrFile -Force -ErrorAction SilentlyContinue
    $arguments = "-c ""from app import create_app; from app.models import init_db; app=create_app(); app.run(host='0.0.0.0', port=$Port, debug=False, use_reloader=False)"""

    $process = Start-Process -FilePath $pythonExe `
        -ArgumentList $arguments `
        -WorkingDirectory $root `
        -RedirectStandardOutput $stdoutFile `
        -RedirectStandardError $stderrFile `
        -PassThru

    Set-Content -Path $pidFile -Value $process.Id -Encoding ASCII

    $startupDeadline = [DateTime]::UtcNow.AddSeconds($StartupTimeoutSeconds)
    while ([DateTime]::UtcNow -lt $startupDeadline) {
        $statusCode = Test-AppUrl
        if ($null -ne $statusCode) {
            Write-Host "AgriConnect ZW is running at $url"
            Write-Host "Forwarded port: $Port (use VS Code Ports to open it publicly or copy the address)"
            Write-Host "PID: $($process.Id)"
            return
        }

        if ($process.HasExited) {
            Remove-Item $pidFile -Force -ErrorAction SilentlyContinue
            Write-Host "AgriConnect ZW exited during startup. Log:"
            Get-Content $stdoutFile, $stderrFile -ErrorAction SilentlyContinue
            throw "Application startup failed."
        }

        Start-Sleep -Milliseconds 500
    }

    Stop-Process -Id $process.Id -Force
    Remove-Item $pidFile -Force -ErrorAction SilentlyContinue
    Write-Host "Application did not become ready. Log:"
    Get-Content $stdoutFile, $stderrFile -ErrorAction SilentlyContinue
    throw "Timed out waiting for a healthy response from $healthUrl after $StartupTimeoutSeconds seconds."
}

switch ($Action) {
    "start" { Start-App }
    "stop" { Stop-App }
    "restart" {
        Stop-App
        Start-App
    }
    "status" {
        $process = Get-AppProcess
        $statusCode = Test-AppUrl
        if ($null -ne $process -and $null -ne $statusCode) {
            Write-Host "RUNNING  PID=$($process.Id)  HTTP=$statusCode  URL=$url"
        }
        elseif ($null -ne $process) {
            Write-Host "STARTED  PID=$($process.Id)  HTTP=unreachable  URL=$url"
            exit 1
        }
        else {
            Write-Host "STOPPED  URL=$url"
            exit 1
        }
    }
}
