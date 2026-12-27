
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
    - Retrieves individual VM instance-view power state.
    - Verifies actual VM power state after operation.
    - Records individual VM execution results.

.PARAMETERS
    Action             : Start or Stop
    SubscriptionId     : Target Azure subscription ID
    ResourceGroupNames : Comma-separated Resource Groups
    Authentication     : ManagedIdentity
    DryRun             : True = simulation, False = actual operation

.EXAMPLE
    Action = Stop
    SubscriptionId = <subscription-id>
    ResourceGroupNames = costcontrol-tf-rg,rg-testing
    Authentication = ManagedIdentity
    DryRun = False
#>

[CmdletBinding()]

param (
    [Parameter(Mandatory = $true)]
    [ValidateSet("Start", "Stop")]
    [string]$Action,

    [Parameter(Mandatory = $true)]
    [string]$SubscriptionId,

    [Parameter(Mandatory = $true)]
    [string]$ResourceGroupNames,

    [Parameter(Mandatory = $false)]
    [ValidateSet("ManagedIdentity")]
    [string]$Authentication = "ManagedIdentity",

    [Parameter(Mandatory = $false)]
    [bool]$DryRun = $true
)

# ============================================================
# CONFIGURATION
# ============================================================

$ErrorActionPreference = "Stop"

$PollAttempts = 30
$PollIntervalSeconds = 10

$ExpectedState = if ($Action -eq "Start") {
    "PowerState/running"
}
else {
    "PowerState/deallocated"
}

$Results = [System.Collections.Generic.List[object]]::new()

Write-Output "================================================"
Write-Output "AZURE VM START / STOP AUTOMATION"
Write-Output "================================================"
Write-Output "Action             : $Action"
Write-Output "Subscription ID    : $SubscriptionId"
Write-Output "Resource Groups    : $ResourceGroupNames"
Write-Output "Authentication     : $Authentication"
Write-Output "Dry Run            : $DryRun"
Write-Output "Expected VM State  : $ExpectedState"
Write-Output "================================================"

# ============================================================
# STEP 1: AUTHENTICATION
# ============================================================

try {
    Write-Output "Connecting using Azure Managed Identity..."

    Connect-AzAccount -Identity -ErrorAction Stop | Out-Null

    Set-AzContext `
        -SubscriptionId $SubscriptionId `
        -ErrorAction Stop | Out-Null

    $Context = Get-AzContext

    Write-Output "Authentication successful."
    Write-Output "Active Subscription: $($Context.Subscription.Name)"
}
catch {
    Write-Error "Azure authentication or subscription selection failed: $($_.Exception.Message)"
    throw
}

# ============================================================
# STEP 2: PROCESS RESOURCE GROUPS
# ============================================================

$ResourceGroups = $ResourceGroupNames -split "," |
    ForEach-Object { $_.Trim() } |
    Where-Object { $_ -ne "" }

if (-not $ResourceGroups -or $ResourceGroups.Count -eq 0) {
    throw "No valid Resource Group names were supplied."
}

foreach ($RG in $ResourceGroups) {

    Write-Output ""
    Write-Output "------------------------------------------------"
    Write-Output "Processing Resource Group: $RG"
    Write-Output "------------------------------------------------"

    try {
        Get-AzResourceGroup -Name $RG -ErrorAction Stop | Out-Null

        # Discover all VMs in this Resource Group
        $VMList = @(Get-AzVM -ResourceGroupName $RG -ErrorAction Stop)

        if ($VMList.Count -eq 0) {
            Write-Output "No VMs found in Resource Group: $RG"
            continue
        }

        Write-Output "Total VMs discovered: $($VMList.Count)"

    }
    catch {
        Write-Warning "Unable to process Resource Group $RG : $($_.Exception.Message)"
        continue
    }

    # ========================================================
    # STEP 3: PROCESS EACH VM
    # ========================================================

    foreach ($VM in $VMList) {

        $VMName = $VM.Name
        $CurrentState = "Unknown"
        $FinalState = "Unknown"
        $Status = "Failed"
        $Message = ""

        Write-Output ""
        Write-Output "................................................"
        Write-Output "VM Name: $VMName"
        Write-Output "................................................"

        try {

            # ------------------------------------------------
            # Retrieve current VM power state
            # ------------------------------------------------

            Write-Output "Retrieving VM instance view..."

            $VMStatus = Get-AzVM `
                -ResourceGroupName $RG `
                -Name $VMName `
                -Status `
                -ErrorAction Stop

            if ($null -eq $VMStatus) {
                throw "Unable to retrieve VM status."
            }

            $PowerStatus = $VMStatus.Statuses |
                Where-Object {
                    $_.Code -like "PowerState/*"
                } |
                Select-Object -First 1

            if ($null -eq $PowerStatus) {
                throw "Power state unavailable for VM: $VMName"
            }

            # Store ONLY the actual power-state string
            $CurrentState = [string]$PowerStatus.Code
            $FinalState = $CurrentState

            Write-Output "Previous State : $CurrentState"
            Write-Output "Expected State : $ExpectedState"

            # ------------------------------------------------
            # Check if VM is already in desired state
            # ------------------------------------------------

            if ($CurrentState -eq $ExpectedState) {

                $Status = "AlreadyInDesiredState"
                $Message = "VM is already in the requested state."

                Write-Output $Message
            }

            # ------------------------------------------------
            # Dry Run
            # ------------------------------------------------

            elseif ($DryRun -eq $true) {

                $Status = "DryRun"
                $Message = "$Action operation would be performed. No changes made."

                Write-Output "DRY RUN: $Message"
            }

            # ------------------------------------------------
            # Validate current VM state
            # ------------------------------------------------

            elseif (
                $CurrentState -notin @(
                    "PowerState/running",
                    "PowerState/stopped",
                    "PowerState/deallocated"
                )
            ) {

                $Status = "Skipped"
                $Message = "VM is in a transitional or unsupported state: $CurrentState"

                Write-Warning $Message
            }

            # ------------------------------------------------
            # Execute Start / Stop
            # ------------------------------------------------

            else {

                Write-Output "Executing $Action operation..."

                if ($Action -eq "Start") {

                    Start-AzVM `
                        -ResourceGroupName $RG `
                        -Name $VMName `
                        -ErrorAction Stop |
                        Out-Null
                }
                elseif ($Action -eq "Stop") {

                    Stop-AzVM `
                        -ResourceGroupName $RG `
                        -Name $VMName `
                        -Force `
                        -ErrorAction Stop |
                        Out-Null
                }

                Write-Output "$Action command submitted successfully."

                # ------------------------------------------------
                # STEP 4: VERIFY FINAL VM STATE
                # ------------------------------------------------

                Write-Output "Waiting for final VM power state..."

                $Verified = $false

                for ($Attempt = 1; $Attempt -le $PollAttempts; $Attempt++) {

                    Start-Sleep -Seconds $PollIntervalSeconds

                    $VerifyVM = Get-AzVM `
                        -ResourceGroupName $RG `
                        -Name $VMName `
                        -Status `
                        -ErrorAction Stop

                    $VerifyPowerStatus = $VerifyVM.Statuses |
                        Where-Object {
                            $_.Code -like "PowerState/*"
                        } |
                        Select-Object -First 1

                    if ($null -ne $VerifyPowerStatus) {

                        $FinalState = [string]$VerifyPowerStatus.Code

                        Write-Output "Verification attempt $Attempt : $FinalState"

                        if ($FinalState -eq $ExpectedState) {
                            $Verified = $true
                            break
                        }
                    }
                    else {
                        Write-Output "Verification attempt $Attempt : Power state unavailable"
                    }
                }

                if ($Verified) {

                    $Status = "Success"
                    $Message = "VM successfully reached $ExpectedState."

                    Write-Output $Message
                }
                else {

                    $Status = "Failed"
                    $Message = "VM did not reach $ExpectedState within the verification period."

                    Write-Warning $Message
                }
            }

        }
        catch {

            $Status = "Failed"
            $Message = $_.Exception.Message

            Write-Warning "VM processing failed: $Message"

            # Attempt to retrieve the latest state after an error
            try {

                $ErrorVMStatus = Get-AzVM `
                    -ResourceGroupName $RG `
                    -Name $VMName `
                    -Status `
                    -ErrorAction Stop

                $ErrorPowerStatus = $ErrorVMStatus.Statuses |
                    Where-Object {
                        $_.Code -like "PowerState/*"
                    } |
                    Select-Object -First 1

                if ($null -ne $ErrorPowerStatus) {
                    $FinalState = [string]$ErrorPowerStatus.Code
                }
            }
            catch {
                Write-Warning "Could not retrieve final VM state."
            }
        }

        # ----------------------------------------------------
        # STEP 5: RECORD VM RESULT
        # ----------------------------------------------------

        $Results.Add(
            [PSCustomObject]@{
                ResourceGroup = $RG
                VMName        = $VMName
                Action        = $Action
                PreviousState = $CurrentState
                ExpectedState = $ExpectedState
                FinalState    = $FinalState
                Status        = $Status
                Message       = $Message
            }
        )

        Write-Output "VM Result: $Status"
    }
}

# ============================================================
# STEP 6: FINAL EXECUTION SUMMARY
# ============================================================

Write-Output ""
Write-Output "================================================"
Write-Output "AZURE VM AUTOMATION - EXECUTION SUMMARY"
Write-Output "================================================"

$TotalVMs = $Results.Count
$SuccessCount = @($Results | Where-Object Status -eq "Success").Count
$FailedCount = @($Results | Where-Object Status -eq "Failed").Count
$SkippedCount = @($Results | Where-Object Status -eq "Skipped").Count
$DryRunCount = @($Results | Where-Object Status -eq "DryRun").Count
$AlreadyCount = @($Results | Where-Object Status -eq "AlreadyInDesiredState").Count

Write-Output "Action                  : $Action"
Write-Output "Total VMs Processed     : $TotalVMs"
Write-Output "Successful              : $SuccessCount"
Write-Output "Failed                  : $FailedCount"
Write-Output "Skipped                 : $SkippedCount"
Write-Output "Dry Run                 : $DryRunCount"
Write-Output "Already in Desired State: $AlreadyCount"

Write-Output ""
Write-Output "Individual VM Results:"
$Results | Format-Table `
    ResourceGroup,
    VMName,
    PreviousState,
    FinalState,
    Status `
    -AutoSize |
    Out-String |
    Write-Output

Write-Output "================================================"
Write-Output "RUNBOOK EXECUTION COMPLETED"
Write-Output "================================================"

# Return structured results to the Automation job output
$Results
