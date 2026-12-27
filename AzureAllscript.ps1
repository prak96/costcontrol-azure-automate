
#requires -Modules Az.Accounts, Az.Resources, Az.Compute, Az.Aks, Az.PostgreSql, Az.Websites

<#
.SYNOPSIS
Centralized Azure Start/Stop Automation.

.SUPPORTED RESOURCES
1. Virtual Machines
2. PostgreSQL Flexible Servers
3. AKS Clusters
4. App Services
5. Function Apps

Azure SQL Database and SQL Managed Instance are reported
separately because their operations are service-specific.

.EXAMPLES
.\Invoke-AzureStartStopAll.ps1 -Action Stop
.\Invoke-AzureStartStopAll.ps1 -Action Start
.\Invoke-AzureStartStopAll.ps1 -Action Stop -SubscriptionId "SUB-ID"
.\Invoke-AzureStartStopAll.ps1 -Action Stop -ResourceGroup "rg-dev"
.\Invoke-AzureStartStopAll.ps1 -Action Stop -Environment Development
.\Invoke-AzureStartStopAll.ps1 -Action Stop -WhatIf
#>

[CmdletBinding(SupportsShouldProcess=$true, ConfirmImpact="High")]
param(
    [Parameter(Mandatory)]
    [ValidateSet("Start","Stop")]
    [string]$Action,

    [string[]]$SubscriptionId,

    [string]$ResourceGroup,

    [string]$Environment,

    [string]$Application,

    [ValidateSet("All","VM","PostgreSQL","AKS","WebApp")]
    [string]$ResourceType = "All",

    [ValidateSet("ManagedIdentity","Interactive")]
    [string]$Authentication = "ManagedIdentity",

    [switch]$IncludeUntagged,

    [switch]$IncludeProduction,

    [string]$OutputPath = (Join-Path $env:TEMP "AzureStartStop")
)

$ErrorActionPreference = "Stop"

# ------------------------------------------------
# 1. Initialize
# ------------------------------------------------

New-Item -Path $OutputPath -ItemType Directory -Force |
    Out-Null

$Timestamp = Get-Date -Format "yyyyMMdd-HHmmss"

$LogFile = Join-Path $OutputPath "Execution-$Timestamp.log"
$CsvFile = Join-Path $OutputPath "Report-$Timestamp.csv"

$Results = [System.Collections.Generic.List[object]]::new()

function Write-Log {
    param(
        [string]$Message,
        [string]$Level = "INFO"
    )

    $Entry = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') [$Level] $Message"

    Add-Content -Path $LogFile -Value $Entry
    Write-Output $Entry
}

# ------------------------------------------------
# 2. Authentication
# ------------------------------------------------

try {

    if ($Authentication -eq "ManagedIdentity") {
        Connect-AzAccount -Identity -ErrorAction Stop | Out-Null
    }
    else {
        Connect-AzAccount -ErrorAction Stop | Out-Null
    }

    Write-Log "Azure authentication successful."

}
catch {
    throw "Azure authentication failed: $($_.Exception.Message)"
}

# ------------------------------------------------
# 3. Subscription Discovery
# ------------------------------------------------

if ($SubscriptionId) {

    $Subscriptions = foreach ($Id in $SubscriptionId) {

        $Sub = Get-AzSubscription |
            Where-Object Id -eq $Id

        if (-not $Sub) {
            Write-Log "Subscription not found: $Id" "ERROR"
            continue
        }

        $Sub
    }

}
else {
    $Subscriptions = Get-AzSubscription |
        Where-Object State -eq "Enabled"
}

# ------------------------------------------------
# 4. Resource Type Mapping
# ------------------------------------------------

$SupportedTypes = @(
    "Microsoft.Compute/virtualMachines",
    "Microsoft.DBforPostgreSQL/flexibleServers",
    "Microsoft.ContainerService/managedClusters",
    "Microsoft.Web/sites"
)

# ------------------------------------------------
# 5. Process Subscriptions
# ------------------------------------------------

foreach ($Sub in $Subscriptions) {

    try {

        Set-AzContext -SubscriptionId $Sub.Id -Scope Process |
            Out-Null

        Write-Log "Subscription: $($Sub.Name)"

        $Resources = Get-AzResource `
            -ErrorAction Stop

        $Resources = $Resources |
            Where-Object {
                $_.ResourceType -in $SupportedTypes
            }

        if ($ResourceGroup) {
            $Resources = $Resources |
                Where-Object ResourceGroupName -eq $ResourceGroup
        }

        if ($Environment) {
            $Resources = $Resources |
                Where-Object {
                    $_.Tags["Environment"] -eq $Environment
                }
        }

        if ($Application) {
            $Resources = $Resources |
                Where-Object {
                    $_.Tags["Application"] -eq $Application
                }
        }

        # Default: Only explicitly opted-in resources.
        if (-not $IncludeUntagged) {
            $Resources = $Resources |
                Where-Object {
                    $_.Tags["AutoShutdown"] -eq "Yes"
                }
        }

        # Production protection.
        if (-not $IncludeProduction) {
            $Resources = $Resources |
                Where-Object {
                    $_.Tags["Environment"] -ne "Production"
                }
        }

        # Resource type filter.
        if ($ResourceType -ne "All") {

            $TypeMap = @{
                VM = "Microsoft.Compute/virtualMachines"
                PostgreSQL = "Microsoft.DBforPostgreSQL/flexibleServers"
                AKS = "Microsoft.ContainerService/managedClusters"
                WebApp = "Microsoft.Web/sites"
            }

            $Resources = $Resources |
                Where-Object {
                    $_.ResourceType -eq $TypeMap[$ResourceType]
                }
        }

        Write-Log "Eligible resources: $($Resources.Count)"

        # ----------------------------------------
        # 6. Start / Stop Operations
        # ----------------------------------------

        foreach ($Resource in $Resources) {

            $Status = "Success"
            $Message = ""

            try {

                $Name = $Resource.Name
                $RG = $Resource.ResourceGroupName
                $Type = $Resource.ResourceType

                Write-Log "$Action : $Name ($Type)"

                if (-not $PSCmdlet.ShouldProcess(
                    "$($Sub.Name)/$RG/$Name",
                    "$Action Azure Resource"
                )) {
                    $Results.Add([PSCustomObject]@{
                        Subscription = $Sub.Name
                        ResourceGroup = $RG
                        Resource = $Name
                        Type = $Type
                        Action = $Action
                        Status = "Skipped"
                        Message = "WhatIf or confirmation declined"
                    })
                    continue
                }

                switch ($Type) {

                    # Virtual Machines
                    "Microsoft.Compute/virtualMachines" {

                        if ($Action -eq "Start") {

                            Start-AzVM `
                                -ResourceGroupName $RG `
                                -Name $Name `
                                -NoWait `
                                -ErrorAction Stop

                        }
                        else {

                            Stop-AzVM `
                                -ResourceGroupName $RG `
                                -Name $Name `
                                -Force `
                                -NoWait `
                                -ErrorAction Stop

                        }
                    }

                    # PostgreSQL Flexible Server
                    "Microsoft.DBforPostgreSQL/flexibleServers" {

                        if ($Action -eq "Start") {

                            Start-AzPostgreSqlFlexibleServer `
                                -ResourceGroupName $RG `
                                -Name $Name `
                                -ErrorAction Stop

                        }
                        else {

                            Stop-AzPostgreSqlFlexibleServer `
                                -ResourceGroupName $RG `
                                -Name $Name `
                                -ErrorAction Stop

                        }
                    }

                    # AKS
                    "Microsoft.ContainerService/managedClusters" {

                        if ($Action -eq "Start") {

                            Start-AzAksCluster `
                                -ResourceGroupName $RG `
                                -Name $Name `
                                -NoWait `
                                -ErrorAction Stop

                        }
                        else {

                            Stop-AzAksCluster `
                                -ResourceGroupName $RG `
                                -Name $Name `
                                -NoWait `
                                -ErrorAction Stop

                        }
                    }

                    # App Services and Function Apps
                    "Microsoft.Web/sites" {

                        $Kind = $Resource.Kind

                        if ($Action -eq "Start") {

                            Start-AzWebApp `
                                -ResourceGroupName $RG `
                                -Name $Name `
                                -ErrorAction Stop

                        }
                        else {

                            Stop-AzWebApp `
                                -ResourceGroupName $RG `
                                -Name $Name `
                                -ErrorAction Stop

                        }
                    }

                }

                $Message = "Operation submitted successfully"

            }
            catch {

                $Status = "Failed"
                $Message = $_.Exception.Message

                Write-Log "$Name failed: $Message" "ERROR"
            }

            $Results.Add([PSCustomObject]@{
                Subscription = $Sub.Name
                ResourceGroup = $RG
                Resource = $Name
                Type = $Type
                Action = $Action
                Status = $Status
                Message = $Message
            })

        }

    }
    catch {

        Write-Log "Subscription processing failed: $($_.Exception.Message)" "ERROR"

    }

}

# ------------------------------------------------
# 7. Generate Execution Report
# ------------------------------------------------

$Results | Export-Csv `
    -Path $CsvFile `
    -NoTypeInformation

$Success = @($Results | Where-Object Status -eq "Success").Count
$Failed = @($Results | Where-Object Status -eq "Failed").Count
$Skipped = @($Results | Where-Object Status -eq "Skipped").Count

Write-Log "===================================="
Write-Log "AZURE AUTOMATION SUMMARY"
Write-Log "Action: $Action"
Write-Log "Successful: $Success"
Write-Log "Failed: $Failed"
Write-Log "Skipped: $Skipped"
Write-Log "Report: $CsvFile"
Write-Log "===================================="

Write-Output $Results
