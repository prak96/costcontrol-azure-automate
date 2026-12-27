
<#
.SYNOPSIS
    Azure VM Start/Stop Automation across multiple Resource Groups.

.DESCRIPTION
    - Starts or deallocates ALL VMs in specified Resource Groups.
    - Supports multiple Resource Groups in one subscription.
    - Uses Azure Automation Managed Identity.
    - No tag-based filtering.
    - No Production exclusion.
    - Supports DryRun.
    - Verifies actual VM power state.
    - Records individual VM execution results.

.PARAMETERS
    Action             : Start or Stop
    SubscriptionId     : Target subscription ID
    ResourceGroupNames : Comma-separated Resource Group names
    Authentication     : ManagedIdentity
    DryRun             : True = simulate, False = execute

.EXAMPLE
    Action = Stop
    ResourceGroupNames = rg-dev,rg-test
    DryRun = True
#>

[CmdletBinding()]
param(

    [Parameter(Mandatory = $true)]
    [ValidateSet("Start", "Stop")]
    [string]$Action,

    [Parameter(Mandatory = $true)]
    [string]$SubscriptionId,

    [Parameter(Mandatory = $true)]
    [string]$ResourceGroupNames,

    [ValidateSet("ManagedIdentity")]
    [string]$Authentication = "ManagedIdentity",

    [bool]$DryRun = $true
)

$ErrorActionPreference = "Stop"

# ==================================================
# 1. INITIALIZATION
# ==================================================

$Results = [System.Collections.Generic.List[object]]::new()

$StartedAt = Get-Date

Write-Output ""
Write-Output "=========================================="
Write-Output " AZURE VM START/STOP AUTOMATION"
Write-Output "=========================================="

Write-Output "Action         : $Action"
Write-Output "Subscription   : $SubscriptionId"
Write-Output "Resource Groups: $ResourceGroupNames"
Write-Output "Authentication : $Authentication"
Write-Output "Dry Run        : $DryRun"

# ==================================================
# 2. AZURE AUTHENTICATION
# ==================================================

try {

    Write-Output ""
    Write-Output "Connecting to Azure using Managed Identity..."

    Connect-AzAccount -Identity -ErrorAction Stop |
        Out-Null

    $Context = Set-AzContext `
        -SubscriptionId $SubscriptionId `
        -Scope Process `
        -ErrorAction Stop

    if (-not $Context.Subscription) {
        throw "Unable to establish Azure subscription context."
    }

    Write-Output "Authentication successful."
    Write-Output "Subscription: $($Context.Subscription.Name)"
    Write-Output "Tenant ID: $($Context.Tenant.Id)"

}
catch {

    throw "Azure authentication failed: $($_.Exception.Message)"

}

# ==================================================
# 3. RESOURCE GROUP INPUT VALIDATION
# ==================================================

$RGList = @(
    $ResourceGroupNames -split ',' |
        ForEach-Object { $_.Trim() } |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Select-Object -Unique
)

if ($RGList.Count -eq 0) {

    throw "No valid Resource Groups provided."

}

Write-Output ""
Write-Output "Resource Groups selected: $($RGList.Count)"

# ==================================================
# 4. PROCESS EACH RESOURCE GROUP
# ==================================================

foreach ($RG in $RGList) {

    Write-Output ""
    Write-Output "------------------------------------------"
    Write-Output "RESOURCE GROUP: $RG"
    Write-Output "------------------------------------------"

    try {

        # Validate Resource Group

        $RGObject = Get-AzResourceGroup `
            -Name $RG `
            -ErrorAction Stop

        if (-not $RGObject) {
            throw "Resource Group not found: $RG"
        }

        # Discover ALL VMs in this Resource Group

        $VMs = @(
            Get-AzVM `
                -ResourceGroupName $RG `
                -Status `
                -ErrorAction Stop
        )

        Write-Output "Total VMs discovered: $($VMs.Count)"

        if ($VMs.Count -eq 0) {

            Write-Output "No Virtual Machines found in $RG."
            continue

        }

        # ==================================================
        # 5. PROCESS EACH VM
        # ==================================================

        foreach ($VM in $VMs) {

            $VMName = $VM.Name

            $CurrentState = "Unknown"

            $ExpectedState = if ($Action -eq "Start") {
                "PowerState/running"
            }
            else {
                "PowerState/deallocated"
            }

            $Status = "Pending"
            $Message = ""

            Write-Output ""
            Write-Output "VM: $VMName"

            try {

                # ------------------------------------------
                # GET CURRENT POWER STATE
                # ------------------------------------------

                $PowerStatus = $VM.Statuses |
                    Where-Object {
                        $_.Code -like "PowerState/*"
                    } |
                    Select-Object -First 1

                if ($PowerStatus) {
                    $CurrentState = $PowerStatus.Code
                }

                Write-Output "Current State : $CurrentState"
                Write-Output "Expected State: $ExpectedState"

                # ------------------------------------------
                # CHECK IF OPERATION IS ALREADY COMPLETED
                # ------------------------------------------

                if ($CurrentState -eq $ExpectedState) {

                    $Status = "AlreadyInDesiredState"

                    $Message = "VM is already in the requested state."

                    Write-Output $Message

                }

                # ------------------------------------------
                # HANDLE DRY RUN
                # ------------------------------------------

                elseif ($DryRun) {

                    $Status = "DryRun"

                    $Message = "Simulation only. No Azure resource changes made."

                    Write-Output "DRY RUN: $Action operation would be performed."

                }

                # ------------------------------------------
                # CHECK FOR TRANSITIONAL / UNKNOWN STATES
                # ------------------------------------------

                elseif (
                    $CurrentState -notin @(
                        "PowerState/running",
                        "PowerState/stopped",
                        "PowerState/deallocated"
                    )
                ) {

                    $Status = "Skipped"

                    $Message = "VM is in a transitional or unknown state: $CurrentState"

                    Write-Warning $Message

                }

                # ==================================================
                # 6. EXECUTE START / STOP
                # ==================================================

                else {

                    if ($Action -eq "Start") {

                        Write-Output "Starting VM: $VMName"

                        Start-AzVM `
                            -ResourceGroupName $RG `
                            -Name $VMName `
                            -ErrorAction Stop |
                            Out-Null

                    }

                    elseif ($Action -eq "Stop") {

                        Write-Output "Deallocating VM: $VMName"

                        Stop-AzVM `
                            -ResourceGroupName $RG `
                            -Name $VMName `
                            -Force `
                            -ErrorAction Stop |
                            Out-Null

                    }

                    # ==================================================
                    # 7. VERIFY ACTUAL VM POWER STATE
                    # ==================================================

                    Write-Output "Verifying VM power state..."

                    $Verified = $false

                    for ($Attempt = 1; $Attempt -le 12; $Attempt++) {

                        Start-Sleep -Seconds 10

                        $UpdatedVM = Get-AzVM `
                            -ResourceGroupName $RG `
                            -Name $VMName `
                            -Status `
                            -ErrorAction Stop

                        $UpdatedPowerStatus = $UpdatedVM.Statuses |
                            Where-Object {
                                $_.Code -like "PowerState/*"
                            } |
                            Select-Object -First 1

                        if ($UpdatedPowerStatus) {

                            $CurrentState = $UpdatedPowerStatus.Code

                        }

                        Write-Output "Verification attempt $Attempt : $CurrentState"

                        if ($CurrentState -eq $ExpectedState) {

                            $Verified = $true

                            break

                        }

                    }

                    if ($Verified) {

                        $Status = "Success"

                        $Message = "VM operation completed and power state verified."

                        Write-Output "SUCCESS: $VMName"

                    }
                    else {

                        $Status = "Failed"

                        $Message = "Expected power state was not reached within 120 seconds."

                        Write-Warning $Message

                    }

                }

            }
            catch {

                $Status = "Failed"

                $Message = $_.Exception.Message

                Write-Warning "VM operation failed: $VMName"

                Write-Warning $Message

            }

            # ==================================================
            # 8. RECORD INDIVIDUAL VM RESULT
            # ==================================================

            $Results.Add(

                [PSCustomObject]@{

                    Subscription  = $Context.Subscription.Name

                    ResourceGroup = $RG

                    VMName        = $VMName

                    Action        = $Action

                    PreviousState = if ($PowerStatus) {
                        $PowerStatus.Code
                    }
                    else {
                        "Unknown"
                    }

                    FinalState    = $CurrentState

                    ExpectedState = $ExpectedState

                    Status        = $Status

                    Message       = $Message

                    ExecutionTime = Get-Date

                }

            )

        }

    }

    catch {

        $RGError = $_.Exception.Message

        Write-Warning "Resource Group processing failed: $RGError"

        $Results.Add(

            [PSCustomObject]@{

                Subscription  = $Context.Subscription.Name

                ResourceGroup = $RG

                VMName        = "-"

                Action        = $Action

                PreviousState = "-"

                FinalState    = "-"

                ExpectedState = "-"

                Status        = "Failed"

                Message       = $RGError

                ExecutionTime = Get-Date

            }

        )

    }

}

# ==================================================
# 9. FINAL EXECUTION SUMMARY
# ==================================================

$Success = @(
    $Results | Where-Object Status -eq "Success"
).Count

$Failed = @(
    $Results | Where-Object Status -eq "Failed"
).Count

$Skipped = @(
    $Results | Where-Object Status -eq "Skipped"
).Count

$DryRunCount = @(
    $Results | Where-Object Status -eq "DryRun"
).Count

$AlreadyCorrect = @(
    $Results | Where-Object Status -eq "AlreadyInDesiredState"
).Count

$Total = $Results.Count

$CompletedAt = Get-Date

Write-Output ""
Write-Output "=========================================="
Write-Output " AZURE VM AUTOMATION SUMMARY"
Write-Output "=========================================="

Write-Output "Action                 : $Action"
Write-Output "Subscription           : $($Context.Subscription.Name)"
Write-Output "Resource Groups        : $($RGList.Count)"
Write-Output "Total VM Records       : $Total"
Write-Output "Successful             : $Success"
Write-Output "Failed                 : $Failed"
Write-Output "Skipped                : $Skipped"
Write-Output "Dry Run                : $DryRunCount"
Write-Output "Already Desired State  : $AlreadyCorrect"

Write-Output "Started At             : $StartedAt"
Write-Output "Completed At           : $CompletedAt"

Write-Output "=========================================="

# ==================================================
# 10. RETURN EXECUTION RESULTS
# ==================================================

$Results
