
$ErrorActionPreference = "Stop"

$RG = "costcontrol-tf-rg"

$VMNames = @(
    "dev-VM",
    "test-VM"
)

Connect-AzAccount -Identity -ErrorAction Stop |
    Out-Null

Write-Output "===== RUNTIME CHECK ====="

$PSVersionTable

Write-Output "===== AZ MODULE IMPORT TEST ====="

$Modules = @(
    "Az.Accounts",
    "Az.Resources",
    "Az.Compute"
)

foreach ($Module in $Modules) {

    Write-Output "Importing $Module..."

    Import-Module $Module -ErrorAction Stop

    Get-Module $Module |
        Select-Object Name, Version |
        Format-Table -AutoSize |
        Out-String |
        Write-Output

    Write-Output "$Module IMPORT SUCCESSFUL"
}

Write-Output "===== AUTHENTICATION TEST ====="

Connect-AzAccount -Identity -ErrorAction Stop

Write-Output "Managed Identity authentication successful."

Write-Output "===== RESOURCE GROUP TEST ====="

Get-AzResourceGroup `
    -Name "costcontrol-tf-rg" `
    -ErrorAction Stop |
    Select-Object ResourceGroupName, Location |
    Format-Table -AutoSize |
    Out-String |
    Write-Output

Write-Output "===== VM DISCOVERY TEST ====="




Set-AzContext `
    -SubscriptionId "52ebb814-d1d8-427b-badb-92e9e2108392" `
    -Scope Process |
    Out-Null

foreach ($VMName in $VMNames) {

    Write-Output ""
    Write-Output "=================================="
    Write-Output "VM: $VMName"
    Write-Output "=================================="

    $VMStatus = Get-AzVM `
        -ResourceGroupName $RG `
        -Name $VMName `
        -Status `
        -ErrorAction Stop

    Write-Output "VM object type:"
    Write-Output $VMStatus.GetType().FullName

    Write-Output "Available properties:"
    $VMStatus.PSObject.Properties.Name

    Write-Output "Raw VM statuses:"

    $VMStatus.Statuses |
        Format-List Code, DisplayStatus, Level

    Write-Output "Extracted power state:"

    $PowerState = $VMStatus.Statuses |
        Where-Object {
            $_.Code -like "PowerState/*"
        } |
        Select-Object -First 1

    if ($PowerState) {
        Write-Output "Code: $($PowerState.Code)"
        Write-Output "Display: $($PowerState.DisplayStatus)"
    }
    else {
        Write-Warning "No PowerState entry found."
    }
}
