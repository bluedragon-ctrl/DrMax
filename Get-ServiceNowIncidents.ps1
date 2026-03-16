<#
.SYNOPSIS
    Downloads the last 7 days of ServiceNow incidents and saves them as JSON.

.DESCRIPTION
    Queries the ServiceNow Table API for incidents opened in the past 7 days
    using Basic authentication. Results are saved to incidents_<date>.json.

.ENVIRONMENT VARIABLES
    SNOW_INSTANCE  ServiceNow instance hostname (e.g. mycompany.service-now.com)
    SNOW_USER      ServiceNow username
    SNOW_PASS      ServiceNow password

.EXAMPLE
    $env:SNOW_INSTANCE = "mycompany.service-now.com"
    $env:SNOW_USER     = "api_user"
    $env:SNOW_PASS     = "secret"
    pwsh ./Get-ServiceNowIncidents.ps1
#>

[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# 1. Validate environment variables
# ---------------------------------------------------------------------------
$instance = $env:SNOW_INSTANCE
$user     = $env:SNOW_USER
$pass     = $env:SNOW_PASS

$missing = @()
if (-not $instance) { $missing += 'SNOW_INSTANCE' }
if (-not $user)     { $missing += 'SNOW_USER' }
if (-not $pass)     { $missing += 'SNOW_PASS' }

if ($missing.Count -gt 0) {
    Write-Error "Missing required environment variable(s): $($missing -join ', ')"
    exit 1
}

# Strip trailing slash / protocol if someone included them
$instance = $instance -replace '^https?://', '' -replace '/$', ''

# ---------------------------------------------------------------------------
# 2. Build Basic auth header
# ---------------------------------------------------------------------------
$credBytes  = [System.Text.Encoding]::UTF8.GetBytes("${user}:${pass}")
$b64        = [Convert]::ToBase64String($credBytes)
$headers    = @{
    'Authorization' = "Basic $b64"
    'Accept'        = 'application/json'
}

# ---------------------------------------------------------------------------
# 3. Define query parameters
# ---------------------------------------------------------------------------
$fields = @(
    'number'
    'short_description'
    'state'
    'priority'
    'category'
    'opened_at'
    'resolved_at'
    'assigned_to'
    'caller_id'
) -join ','

# ServiceNow date filter: records opened on or after the start of 7 days ago
$sevenDaysAgo = (Get-Date).AddDays(-7).ToString('yyyy-MM-dd')
$query        = "opened_at>=$sevenDaysAgo 00:00:00"

$baseParams = @{
    sysparm_query         = $query
    sysparm_fields        = $fields
    sysparm_display_value = 'true'
    sysparm_exclude_reference_link = 'true'
}

$pageSize = 1000
$baseUrl  = "https://$instance/api/now/table/incident"

# ---------------------------------------------------------------------------
# 4. Paginate and collect all records
# ---------------------------------------------------------------------------
$allIncidents = [System.Collections.Generic.List[object]]::new()
$offset = 0

Write-Host "Connecting to https://$instance ..."
Write-Host "Fetching incidents opened since $sevenDaysAgo ..."

do {
    $params = $baseParams.Clone()
    $params['sysparm_limit']  = $pageSize
    $params['sysparm_offset'] = $offset

    # Build query string manually for compatibility with PS 5.1+
    $qs = ($params.GetEnumerator() | ForEach-Object {
        "$([Uri]::EscapeDataString($_.Key))=$([Uri]::EscapeDataString($_.Value.ToString()))"
    }) -join '&'

    $url = "${baseUrl}?${qs}"

    try {
        $response = Invoke-RestMethod -Uri $url -Headers $headers -Method Get
    }
    catch {
        $statusCode = $_.Exception.Response.StatusCode.value__
        Write-Error "ServiceNow API request failed (HTTP $statusCode): $_"
        exit 1
    }

    $batch = $response.result
    if (-not $batch -or $batch.Count -eq 0) { break }

    $allIncidents.AddRange([object[]]$batch)
    Write-Host "  Fetched $($allIncidents.Count) incident(s) so far..."

    $offset += $pageSize

} while ($batch.Count -eq $pageSize)   # if a full page came back, there may be more

# ---------------------------------------------------------------------------
# 5. Save to JSON
# ---------------------------------------------------------------------------
$outputFile = "incidents_$(Get-Date -Format 'yyyy-MM-dd').json"

$output = [ordered]@{
    generated_at    = (Get-Date -Format 'o')
    instance        = $instance
    period_start    = "$sevenDaysAgo 00:00:00"
    period_end      = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    total_count     = $allIncidents.Count
    incidents       = $allIncidents
}

$output | ConvertTo-Json -Depth 5 | Set-Content -Path $outputFile -Encoding UTF8

Write-Host ""
Write-Host "Done. $($allIncidents.Count) incident(s) saved to: $outputFile"
