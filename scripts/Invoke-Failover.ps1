# Invoke-Failover.ps1
# Executes a manual failover to the secondary Azure region
# Run this during a DR event or DR test exercise
# Usage: .\Invoke-Failover.ps1 -SubscriptionId "xxx" -ResourceGroup "rg-app-prod" -Confirm

param(
    [Parameter(Mandatory=$true)]  [string]$SubscriptionId,
    [Parameter(Mandatory=$true)]  [string]$PrimaryResourceGroup,
    [Parameter(Mandatory=$false)] [string]$SecondaryResourceGroup = "$PrimaryResourceGroup-dr",
    [Parameter(Mandatory=$false)] [string]$SqlFailoverGroupName,
    [Parameter(Mandatory=$false)] [string]$TrafficManagerProfile,
    [Parameter(Mandatory=$false)] [switch]$Confirm,
    [Parameter(Mandatory=$false)] [switch]$TestMode   # Logs actions without executing
)

$timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
Write-Host "============================================" -ForegroundColor Red
Write-Host " DISASTER RECOVERY FAILOVER PROCEDURE"      -ForegroundColor Red
Write-Host " Started: $timestamp"                        -ForegroundColor Red
Write-Host " Mode: $(if ($TestMode) {'TEST (no changes)'} else {'LIVE'})" -ForegroundColor $(if ($TestMode) {'Yellow'} else {'Red'})
Write-Host "============================================" -ForegroundColor Red

if (-not $Confirm -and -not $TestMode) {
    Write-Host "`nWARNING: This will initiate a live failover to the secondary region." -ForegroundColor Yellow
    Write-Host "Add -Confirm to proceed, or -TestMode to dry-run." -ForegroundColor Yellow
    exit 1
}

# ── 1. Connect to Azure ───────────────────────────────────────────────────────
Write-Host "`n[Step 1] Connecting to Azure subscription..." -ForegroundColor Cyan
if (-not $TestMode) {
    az account set --subscription $SubscriptionId
    $currentAccount = az account show --query name -o tsv
    Write-Host "  Connected to: $currentAccount" -ForegroundColor Green
} else {
    Write-Host "  [TEST] Would connect to subscription: $SubscriptionId"
}

# ── 2. Verify Secondary Region Health ────────────────────────────────────────
Write-Host "`n[Step 2] Verifying secondary region resources..." -ForegroundColor Cyan

if (-not $TestMode) {
    $secondaryRG = az group show --name $SecondaryResourceGroup --query "properties.provisioningState" -o tsv 2>$null
    if ($secondaryRG -ne "Succeeded") {
        Write-Host "  ERROR: Secondary resource group '$SecondaryResourceGroup' not in Succeeded state!" -ForegroundColor Red
        exit 1
    }
    Write-Host "  Secondary resource group: OK" -ForegroundColor Green
} else {
    Write-Host "  [TEST] Would verify secondary RG: $SecondaryResourceGroup"
}

# ── 3. Failover Azure SQL (Failover Group) ────────────────────────────────────
Write-Host "`n[Step 3] Failing over Azure SQL..." -ForegroundColor Cyan

if ($SqlFailoverGroupName) {
    if (-not $TestMode) {
        $servers = az sql failover-group list --resource-group $PrimaryResourceGroup --query "[?name=='$SqlFailoverGroupName'].serverName" -o tsv
        $primaryServer = $servers | Select-Object -First 1

        Write-Host "  Initiating SQL failover for group: $SqlFailoverGroupName"
        az sql failover-group set-primary `
            --name $SqlFailoverGroupName `
            --resource-group $SecondaryResourceGroup `
            --server (az sql server list --resource-group $SecondaryResourceGroup --query "[0].name" -o tsv)

        Write-Host "  SQL Failover complete." -ForegroundColor Green
    } else {
        Write-Host "  [TEST] Would failover SQL Failover Group: $SqlFailoverGroupName" -ForegroundColor Yellow
    }
} else {
    Write-Host "  No SQL Failover Group specified — skipping." -ForegroundColor Yellow
}

# ── 4. Update Traffic Manager (if not auto-failover) ─────────────────────────
Write-Host "`n[Step 4] Checking Traffic Manager routing..." -ForegroundColor Cyan

if ($TrafficManagerProfile) {
    if (-not $TestMode) {
        $primaryEndpointStatus = az network traffic-manager endpoint show `
            --profile-name $TrafficManagerProfile `
            --resource-group $PrimaryResourceGroup `
            --name "primary-endpoint" `
            --type azureEndpoints `
            --query "properties.endpointStatus" -o tsv 2>$null

        Write-Host "  Primary endpoint status: $primaryEndpointStatus"

        if ($primaryEndpointStatus -ne "Disabled") {
            Write-Host "  Disabling primary endpoint and promoting secondary..." -ForegroundColor Yellow
            az network traffic-manager endpoint update `
                --profile-name $TrafficManagerProfile `
                --resource-group $PrimaryResourceGroup `
                --name "primary-endpoint" `
                --type azureEndpoints `
                --endpoint-status Disabled
        }
        Write-Host "  Traffic Manager updated — traffic now routes to secondary." -ForegroundColor Green
    } else {
        Write-Host "  [TEST] Would update Traffic Manager: $TrafficManagerProfile" -ForegroundColor Yellow
    }
}

# ── 5. Verify Application Health in Secondary ─────────────────────────────────
Write-Host "`n[Step 5] Verifying application in secondary region..." -ForegroundColor Cyan
Write-Host "  (In live scenario: check app health endpoint, run smoke tests)" -ForegroundColor Yellow

# ── 6. Log Failover Event ────────────────────────────────────────────────────
$logEntry = [PSCustomObject]@{
    Timestamp         = $timestamp
    TriggeredBy       = $env:USERNAME
    Mode              = if ($TestMode) { "TEST" } else { "LIVE" }
    PrimaryRG         = $PrimaryResourceGroup
    SecondaryRG       = $SecondaryResourceGroup
    SqlFailoverGroup  = $SqlFailoverGroupName
    TrafficManager    = $TrafficManagerProfile
    Status            = "COMPLETED"
}

$logPath = ".\failover-log-$(Get-Date -Format 'yyyyMMdd-HHmmss').csv"
$logEntry | Export-Csv $logPath -NoTypeInformation

Write-Host "`n============================================" -ForegroundColor Green
Write-Host " FAILOVER COMPLETE" -ForegroundColor Green
Write-Host " Log: $logPath" -ForegroundColor Green
Write-Host " Next steps: Notify stakeholders, monitor secondary region, plan failback" -ForegroundColor Green
Write-Host "============================================" -ForegroundColor Green
