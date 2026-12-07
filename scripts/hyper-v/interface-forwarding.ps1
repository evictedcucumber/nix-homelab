#Requires -RunAsAdministrator
#Requires -Version 7.0
<#
.SYNOPSIS
    Enable or disable IPv4 forwarding on the WSL and Hyper-V lab switch interfaces.

.DESCRIPTION
    Enabling lets a WSL2 instance route to Hyper-V VMs on the lab switch(es).
    Disabling turns forwarding off again on the same interfaces.

    The WSL vEthernet interface is recreated every time WSL restarts, which
    resets its forwarding flag, so re-run this after `wsl --shutdown`. The
    forwarding flag on the Hyper-V switch interface persists across reboots.

    The WSL adapter is matched by exact name, so this works whether it is named
    "vEthernet (WSL)" or "vEthernet (WSL (Hyper-V firewall))".

    Enabling also adds a Hyper-V firewall rule that blocks inbound connections
    from the lab subnets to WSL, so VMs cannot open connections to services in
    WSL. Disabling removes it. Neither touches the rule with -SkipWsl.

.PARAMETER Action
    Enable or Disable.

.PARAMETER SwitchName
    Hyper-V virtual switch names whose host vEthernet interface should have
    forwarding changed. Defaults to 'NixHomelabDev' (dcyclops and dev).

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

    [string[]]$SwitchName = @('NixHomelabDev'),
    [switch]$SkipWsl
)

$ErrorActionPreference = 'Stop'

$State = $Action -eq 'Enable' ? 'Enabled' : 'Disabled'

$WslAdapterNames = @('vEthernet (WSL)', 'vEthernet (WSL (Hyper-V firewall))')
$WslVmCreatorId = '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}'
$FirewallRuleName = 'NixHomelab-Block-Lab-To-WSL'
$LabSubnets = @{
    'NixHomelabDev' = '172.16.1.0/24'
}

function Set-Forwarding
{
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory)] $Adapter)

    <#
    .SYNOPSIS
    Sets IPv4 forwarding to the requested state on an adapter.

    .PARAMETER Adapter
    The network adapter to change.
    #>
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

# Needs a live check: Microsoft doesn't say whether this firewall is stateful or filters routed traffic.
function Set-WslFirewallRule
{
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    $subnets = $SwitchName | Where-Object { $LabSubnets.ContainsKey($_) } | ForEach-Object { $LabSubnets[$_] }
    if ($Action -eq 'Enable' -and $subnets.Count -eq 0)
    {
        Write-Warning "No known subnet for the given switches; not changing the Hyper-V firewall rule."
        return
    }

    # Recreated on every Enable, so it always covers the switches given this time.
    $exists = [bool](Get-NetFirewallHyperVRule -Name $FirewallRuleName -ErrorAction SilentlyContinue)
    if ($exists -and $PSCmdlet.ShouldProcess($FirewallRuleName, 'Remove Hyper-V firewall rule'))
    {
        Remove-NetFirewallHyperVRule -Name $FirewallRuleName
        Write-Host "Removed Hyper-V firewall rule '$FirewallRuleName'." -ForegroundColor Cyan
    }

    if ($Action -eq 'Enable' -and $PSCmdlet.ShouldProcess($FirewallRuleName, "Block inbound to WSL from $($subnets -join ', ')"))
    {
        New-NetFirewallHyperVRule -Name $FirewallRuleName -DisplayName 'Block lab VMs to WSL' `
            -Direction Inbound -Action Block -VMCreatorId $WslVmCreatorId -RemoteAddresses $subnets | Out-Null
        Write-Host "Added Hyper-V firewall rule '$FirewallRuleName' for $($subnets -join ', ')." -ForegroundColor Cyan
        Write-Host "Check it: a VM -> WSL connection should fail and WSL -> VM SSH should still work." -ForegroundColor Yellow
    }
}

# Disable must remove the rule even when no adapter is found.
if ($Action -eq 'Disable' -and -not $SkipWsl)
{
    Set-WslFirewallRule
}

$adapters = [System.Collections.Generic.List[object]]::new()

foreach ($name in $SwitchName)
{
    $alias = "vEthernet ($name)"
    $found = Get-NetAdapter | Where-Object { $_.Name -eq $alias }
    if ($found)
    {
        $adapters.Add($found)
    }
    else
    {
        Write-Warning "Adapter '$alias' not found (is the '$name' switch created?)."
    }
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

if ($Action -eq 'Enable' -and -not $SkipWsl)
{
    Set-WslFirewallRule
}
