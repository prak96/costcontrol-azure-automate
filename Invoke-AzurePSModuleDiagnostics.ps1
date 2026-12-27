
$ErrorActionPreference = "Stop"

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

Get-AzVM `
    -ResourceGroupName "costcontrol-tf-rg" `
    -Status `
    -ErrorAction Stop |
    Select-Object Name, ResourceGroupName |
    Format-Table -AutoSize |
    Out-String |
    Write-Output

Write-Output "===== ALL TESTS PASSED ====="
