# PowerShell Test Helper Functions for Traefik with Plugins
# These functions can be reused across multiple test files

# Test configuration constants
$script:DefaultTimeout = 15
$script:DefaultRetryInterval = 2
$script:BaseUrl = "http://localhost:8000"
$script:TraefikApiUrl = "http://localhost:8080"
$script:TestTimeout = 30

function Invoke-TestRequest {
    param(
        [string]$Uri,
        [string]$Method = "GET",
        [hashtable]$Headers = @{},
        [int]$TimeoutSec = 10,
        [int]$MaxRetries = 3
    )

    $retryCount = 0
    do {
        try {
            return Invoke-WebRequest -Uri $Uri -Method $Method -Headers $Headers -TimeoutSec $TimeoutSec -UseBasicParsing
        }
        catch {
            $retryCount++
            if ($retryCount -eq $MaxRetries) {
                throw $_
            }
            Start-Sleep -Seconds 2
        }
    } while ($retryCount -lt $MaxRetries)
}

# Value of a request header as the whoami backend received it; $null when absent.
function Get-WhoamiHeader {
    param(
        [Parameter(Mandatory)]
        [string]$Content,
        [Parameter(Mandatory)]
        [string]$Name
    )

    $match = [regex]::Match($Content, "(?im)^$([regex]::Escape($Name)):[ ]*([^\r\n]*)")
    if ($match.Success) { return $match.Groups[1].Value }
    return $null
}

function Get-TraefikContainerName {
    # Discover by service suffix so it works across different
    # docker-compose project names (local vs CI).
    $name = docker ps --format "{{.Names}}" | Where-Object { $_ -like "*-traefik-1" } | Select-Object -First 1
    if (-not $name) {
        throw "Traefik container not found (searched for '*-traefik-1'; optionally set TRAEFIK_CONTAINER_NAME env var)"
    }
    return $name
}

<#
.SYNOPSIS
    Makes HTTP requests with comprehensive error handling

.DESCRIPTION
    A robust wrapper around Invoke-WebRequest with consistent error handling,
    timeout management, and optional security bypass for testing scenarios

.PARAMETER Uri
    The URL to make the request to

.PARAMETER Method
    HTTP method (GET, POST, etc.)

.PARAMETER Headers
    Hash table of headers to include

.PARAMETER Body
    Request body content

.PARAMETER TimeoutSec
    Request timeout in seconds

.PARAMETER AllowInsecure
    Skip certificate validation for HTTPS
#>
function Invoke-SafeWebRequest {
    param(
        [Parameter(Mandatory)]
        [string]$Uri,
        [string]$Method = "GET",
        [hashtable]$Headers = @{},
        [string]$Body = $null,
        [int]$TimeoutSec = 10,
        [switch]$AllowInsecure
    )
    
    try {
        $params = @{
            Uri = $Uri
            Method = $Method
            Headers = $Headers
            TimeoutSec = $TimeoutSec
            UseBasicParsing = $true
            SkipHttpErrorCheck = $true
        }
        
        if ($Body) {
            $params.Body = $Body
        }
        
        if ($AllowInsecure) {
            $params.SkipCertificateCheck = $true
        }
        
        return Invoke-WebRequest @params
    }
    catch {
        Write-Host "Request failed: $($_.Exception.Message)" -ForegroundColor Yellow
        throw
    }
}

<#
.SYNOPSIS
    Waits for a service to become ready by checking its health endpoint

.DESCRIPTION
    Polls a service endpoint until it returns a successful response or timeout is reached.
    Uses exponential backoff for efficient waiting.

.PARAMETER Url
    The health check URL for the service

.PARAMETER ServiceName
    Human-readable name for logging

.PARAMETER TimeoutSeconds
    Maximum time to wait before giving up

.PARAMETER RetryInterval
    Time between retry attempts in seconds
#>
function Wait-ForService {
    param(
        [Parameter(Mandatory)]
        [string]$Url,
        [Parameter(Mandatory)]
        [string]$ServiceName,
        [int]$TimeoutSeconds = 30,
        [int]$RetryInterval = 2
    )
    
    Write-Host "Waiting for $ServiceName to be ready..." -ForegroundColor Cyan
    $elapsed = 0
    
    do {
        try {
            $response = Invoke-SafeWebRequest -Uri $Url -TimeoutSec 10
            if ($response.StatusCode -eq 200) {
                Write-Host "✅ $ServiceName is ready!" -ForegroundColor Green
                return $true
            }
        }
        catch {
            # Service not ready yet, continue waiting
        }
        
        Start-Sleep $RetryInterval
        $elapsed += $RetryInterval
        
        if ($elapsed % 10 -eq 0) {
            Write-Host "  Still waiting for $ServiceName... ($elapsed/$TimeoutSeconds seconds)" -ForegroundColor Gray
        }
        
    } while ($elapsed -lt $TimeoutSeconds)
    
    Write-Host "❌ $ServiceName failed to become ready within $TimeoutSeconds seconds" -ForegroundColor Red
    return $false
}

<#
.SYNOPSIS
    Tests multiple services for readiness

.PARAMETER Services
    Array of service objects with Url and Name properties

.PARAMETER TimeoutSeconds
    Per-service timeout in seconds
#>
function Wait-ForAllServices {
    param(
        [Parameter(Mandatory)]
        [array]$Services,
        [int]$TimeoutSeconds = 30
    )
    
    Write-Host "`n🔄 Waiting for all services to be ready..." -ForegroundColor Cyan
    
    $servicesReady = @()
    foreach ($service in $Services) {
        $servicesReady += (Wait-ForService -Url $service.Url -ServiceName $service.Name -TimeoutSeconds $TimeoutSeconds)
    }
    
    if ($servicesReady -contains $false) {
        throw "One or more services failed to start properly"
    }
    
    Write-Host "✅ All services are ready for testing!`n" -ForegroundColor Green
    return $true
}

function Get-TraefikAccessLogEntries {
    param(
        [Parameter(Mandatory)]
        [string]$TraefikContainerName
    )

    $accessLogContent = docker exec $TraefikContainerName cat /var/log/traefik/access.log 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to read traefik access log from container: $TraefikContainerName"
    }

    $logLines = $accessLogContent -split "`n" | Where-Object { $_.Trim() -ne "" }

    $entries = @()
    foreach ($line in $logLines) {
        try {
            $entry = $line | ConvertFrom-Json
            $entries += $entry
        } catch {
            # Skip malformed JSON lines
        }
    }

    return $entries
}

function Get-LastAccessLogEntryForPath {
    param(
        [Parameter(Mandatory)]
        [array]$Entries,
        [Parameter(Mandatory)]
        [string]$PathPrefix
    )

    $matches = $Entries | Where-Object { $_.RequestPath -like "$PathPrefix*" }
    if (-not $matches -or $matches.Count -eq 0) {
        return $null
    }

    return $matches[-1]
}

<#
.SYNOPSIS
    Measures response time for a given endpoint

.PARAMETER Url
    URL to test response time for

.PARAMETER MaxResponseTimeMs
    Maximum acceptable response time in milliseconds
#>
function Test-ResponseTime {
    param(
        [Parameter(Mandatory)]
        [string]$Url,
        [int]$MaxResponseTimeMs = 5000
    )
    
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $response = Invoke-SafeWebRequest -Uri $Url
    $stopwatch.Stop()
    
    $response.StatusCode | Should -Be 200
    $stopwatch.ElapsedMilliseconds | Should -BeLessThan $MaxResponseTimeMs
    
    Write-Host "Response time: $($stopwatch.ElapsedMilliseconds)ms" -ForegroundColor Cyan
    return $stopwatch.ElapsedMilliseconds
}



# Helper functions are available when dot-sourced
# No Export-ModuleMember needed for dot-sourcing
