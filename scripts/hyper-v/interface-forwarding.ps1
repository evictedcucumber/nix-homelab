#Requires -RunAsAdministrator
#Requires -Version 7.0
<#
.SYNOPSIS
    Enable or disable IPv4 forwarding on the WSL and Hyper-V lab switch interfaces.

.DESCRIPTION
    Enabling lets a WSL2 instance route to Hyper-V VMs on the lab switch.
    Disabling turns forwarding off again on the same interfaces.

    The WSL vEthernet interface is recreated every time WSL restarts, which
    resets its forwarding flag, so re-run this after `wsl --shutdown`. The
    forwarding flag on the Hyper-V switch interface persists across reboots.

    Enabling also adds a Hyper-V firewall rule that blocks inbound connections
    from the lab subnet to WSL, so VMs cannot open connections to services in
    WSL. Disabling removes it. Neither touches the rule with -SkipWsl.

.PARAMETER Action
    Enable or Disable.

.PARAMETER SkipWsl
    Do not touch the WSL vEthernet interface or its Hyper-V firewall rule.

.EXAMPLE
    .\interface-forwarding.ps1 Enable -SkipWsl

    Enable forwarding on the lab switch interface only.
#>

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory, Position = 0)]
    [ValidateSet('Enable', 'Disable')]
    [string]$Action,

    [switch]$SkipWsl
)

$ErrorActionPreference = 'Stop'

$State = $Action -eq 'Enable' ? 'Enabled' : 'Disabled'

$WslAdapterNames = @('vEthernet (WSL)', 'vEthernet (WSL (Hyper-V firewall))')
$WslVmCreatorId = '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}'
$FirewallRuleName = 'NixHomelab-Block-Lab-To-WSL'
$SwitchName = 'NixHomelabDev'
# Repeats the subnet in create-nix-vm.ps1, which cannot be dot-sourced: it acts on load.
$LabSubnet = '172.16.1.0/24'

function Set-Forwarding
{
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory)] $Adapter)

    $ifaces = Get-NetIPInterface -InterfaceIndex $Adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue

    if (-not $ifaces)
    {
        Write-Warning "No IPv4 interface for adapter '$($Adapter.Name)'; skipping."
        return
    }

    foreach ($iface in $ifaces)
    {
        if ($iface.Forwarding -eq $State)
        {
            Write-Host "Forwarding already $($State.ToLower()) on '$($Adapter.Name)'." -ForegroundColor Yellow
            continue
        }

        if ($PSCmdlet.ShouldProcess($Adapter.Name, "$Action IPv4 forwarding"))
        {
            Set-NetIPInterface -InterfaceIndex $iface.InterfaceIndex -AddressFamily IPv4 -Forwarding $State
            Write-Host "$($State) forwarding on '$($Adapter.Name)'." -ForegroundColor Cyan
        }
    }
}

function Set-WslFirewallRule
{
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    # Recreated on every Enable.
    $exists = [bool](Get-NetFirewallHyperVRule -Name $FirewallRuleName -ErrorAction SilentlyContinue)
    if ($exists -and $PSCmdlet.ShouldProcess($FirewallRuleName, 'Remove Hyper-V firewall rule'))
    {
        Remove-NetFirewallHyperVRule -Name $FirewallRuleName
        Write-Host "Removed Hyper-V firewall rule '$FirewallRuleName'." -ForegroundColor Cyan
    }

    if ($Action -eq 'Enable' -and $PSCmdlet.ShouldProcess($FirewallRuleName, "Block inbound to WSL from $LabSubnet"))
    {
        New-NetFirewallHyperVRule -Name $FirewallRuleName -DisplayName 'Block lab VMs to WSL' `
            -Direction Inbound -Action Block -VMCreatorId $WslVmCreatorId -RemoteAddresses $LabSubnet | Out-Null
        Write-Host "Added Hyper-V firewall rule '$FirewallRuleName' for $LabSubnet." -ForegroundColor Cyan
        Write-Host "Check it: a VM -> WSL connection should fail and WSL -> VM SSH should still work." -ForegroundColor Yellow
    }
}

# Enable adds the rule before forwarding is on, and Disable removes it even when no adapter is found.
if (-not $SkipWsl)
{
    Set-WslFirewallRule
}

$adapters = [System.Collections.Generic.List[object]]::new()

$alias = "vEthernet ($SwitchName)"
$found = Get-NetAdapter | Where-Object { $_.Name -eq $alias }
if ($found)
{
    $adapters.Add($found)
}
else
{
    Write-Warning "Adapter '$alias' not found (is the '$SwitchName' switch created?)."
}

if (-not $SkipWsl)
{
    $wsl = Get-NetAdapter |
        Where-Object { $WslAdapterNames -contains $_.Name }

    if ($wsl)
    {
        foreach ($w in $wsl) { $adapters.Add($w) }
    }
    else
    {
        Write-Warning "No WSL vEthernet adapter found (is WSL running?)."
    }
}

if ($adapters.Count -eq 0)
{
    throw "No target adapters found; nothing to do."
}

$adapters |
    Sort-Object -Property ifIndex -Unique |
    ForEach-Object { Set-Forwarding -Adapter $_ }
