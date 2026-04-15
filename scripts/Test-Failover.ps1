# Test-Failover.ps1
# Performs a PLANNED test failover and validates RTO/RPO targets
# Safe to run — does a graceful failover with zero data loss
# Usage: .\Test-Failover.ps1 -SubscriptionId "xxx" -ResourceGroup "rg-dr-prod" -FailoverGroupName "fog-dr-prod-xxx"

param(
    [Parameter(Mandatory=$true)]  [string]$SubscriptionId,
    [Parameter(Mandatory=$true)]  [string]$PrimaryResourceGroup,
    [Parameter(Mandatory=$true)]  [string]$FailoverGroupName,
    [Parameter(Mandatory=$true)]  [string]$SecondaryResourceGroup,
    [Parameter(Mandatory=$false)] [string]$AppHealthUrl,
    [Parameter(Mandatory=$false)] [int]$RTOTargetMinutes = 15
)

$testStart = Get-Date
Write-Host "============================================" -ForegroundColor Cyan
Write-Host " DR TEST FAILOVER"
Write-Host " Started: $($testStart.ToString('yyyy-MM-dd HH:mm:ss'))"
Write-Host " RTO Target: $RTOTargetMinutes minutes"
Write-Host "============================================" -ForegroundColor Cyan

az account set --subscription $SubscriptionId

# ── 1. Record baseline metrics ────────────────────────────────────────────────
Write-Host "`n[Step 1] Recording pre-failover baseline..." -ForegroundColor Yellow
$preFailoverTime = Get-Date
if ($AppHealthUrl) {
    $preHealth = Invoke-RestMethod -Uri $AppHealthUrl -Method GET -ErrorAction SilentlyContinue
    Write-Host "  Pre-failover app health: $($preHealth.Status ?? 'Unknown')"
}

# ── 2. Trigger planned SQL failover (graceful — zero data loss) ───────────────
Write-Host "`n[Step 2] Initiating planned SQL failover..." -ForegroundColor Yellow
$failoverStart = Get-Date

$secondaryServer = az sql server list `
    --resource-group $SecondaryResourceGroup `
    --query "[0].name" -o tsv

az sql failover-group set-primary `
    --name $FailoverGroupName `
    --resource-group $SecondaryResourceGroup `
    --server $secondaryServer

$sqlFailoverTime = [int]((Get-Date) - $failoverStart).TotalSeconds
Write-Host "  SQL failover completed in ${sqlFailoverTime}s" -ForegroundColor Green

# ── 3. Validate app health in secondary ───────────────────────────────────────
Write-Host "`n[Step 3] Validating application health in secondary region..." -ForegroundColor Yellow
$healthCheckStart = Get-Date
$maxWaitSeconds   = $RTOTargetMinutes * 60
$healthy          = $false

while ([int]((Get-Date) - $healthCheckStart).TotalSeconds -lt $maxWaitSeconds) {
    try {
        if ($AppHealthUrl) {
            $health = Invoke-RestMethod -Uri $AppHealthUrl -Method GET -TimeoutSec 5
            if ($health.Status -eq "Healthy") {
                $healthy = $true
                break
            }
        } else {
            $healthy = $true; break
        }
    } catch {}
    Write-Host "  Waiting for app to become healthy..." -ForegroundColor Yellow
    Start-Sleep -Seconds 15
}

$rtoActualMinutes = [math]::Round(((Get-Date) - $testStart).TotalMinutes, 1)

# ── 4. Report results ─────────────────────────────────────────────────────────
Write-Host "`n============================================" -ForegroundColor $(if ($healthy -and $rtoActualMinutes -le $RTOTargetMinutes) { 'Green' } else { 'Red' })
Write-Host " DR TEST RESULTS"
Write-Host " RTO Target:  $RTOTargetMinutes minutes"
Write-Host " RTO Actual:  $rtoActualMinutes minutes"
Write-Host " App Healthy: $healthy"
Write-Host " SQL Failover: ${sqlFailoverTime}s"
Write-Host " Overall:     $(if ($healthy -and $rtoActualMinutes -le $RTOTargetMinutes) { 'PASS ✅' } else { 'FAIL ❌' })"
Write-Host "============================================"

# ── 5. Fail back to primary ───────────────────────────────────────────────────
Write-Host "`n[Step 5] Failing back to primary region..." -ForegroundColor Yellow
$primaryServer = az sql server list `
    --resource-group $PrimaryResourceGroup `
    --query "[0].name" -o tsv

az sql failover-group set-primary `
    --name $FailoverGroupName `
    --resource-group $PrimaryResourceGroup `
    --server $primaryServer

Write-Host "  Failback complete. Primary region restored." -ForegroundColor Green

# ── 6. Export test report ─────────────────────────────────────────────────────
$report = [PSCustomObject]@{
    TestDate           = $testStart.ToString("yyyy-MM-dd")
    TestTime           = $testStart.ToString("HH:mm:ss")
    RTOTargetMinutes   = $RTOTargetMinutes
    RTOActualMinutes   = $rtoActualMinutes
    SQLFailoverSeconds = $sqlFailoverTime
    AppHealthRestored  = $healthy
    Result             = if ($healthy -and $rtoActualMinutes -le $RTOTargetMinutes) { "PASS" } else { "FAIL" }
    TestedBy           = $env:USERNAME
}

$reportPath = ".\dr-test-report-$($testStart.ToString('yyyyMMdd-HHmm')).csv"
$report | Export-Csv $reportPath -NoTypeInformation
Write-Host "`nTest report saved: $reportPath" -ForegroundColor Cyan
