#Requires -RunAsAdministrator
#Requires -Version 7.0
<#
.SYNOPSIS
    Creates, updates, rebuilds, compacts or destroys the NixOS dcyclops or dev Hyper-V VM,
    or refreshes dcyclops's internet allowlist.

.DESCRIPTION
    Manages Generation 2 VMs selected with -VM, with settings from $VMConfigs. Build the
    ISO with `just iso <vm> [dir]`. Creating a VM that exists reconciles its settings,
    which only works while it is Off (see -Force). Creation is rolled back on failure.

    Booting the ISO runs the unattended installer, which wipes every disk. So the ISO is
    attached only to a VM whose system disk is still blank (under 1 GiB on disk, checkpoints
    included), or with
    -Reinstall or -Rebuild. With -Start the script waits up to 30 minutes for the
    installer to power the VM off, detaches the ISO and boots from disk. If the install
    does not finish, it detaches the ISO and throws. Without -Start, detach the ISO by
    hand after the install.

    The switch and the NAT "NixHomelabNAT" are created if missing and never removed.
    The switch's host adapter is given its gateway address.
    Existing system disks are never resized, and a disk the script does not
    manage stops it. Data disks missing from an existing VM are added.

    A VM with an internet limit gets port ACLs that deny everything except private ranges
    and the allowlist. A VM without one has its ACLs removed. -Destroy and -Rebuild remove them.

.PARAMETER VM
    Which VM to manage: dcyclops (ephemeral dev VM) or dev (ephemeral desktop VM).

.PARAMETER IsoPath
    Autoinstall ISO to mount in the VM's DVD drive, named like the VM: <VM>-*.iso. Must
    be on a local disk. Required unless -Destroy, -Compact or -Allowlist is given, and
    rejected with them.

.PARAMETER Force
    Shut the VM down if it is running so offline-only settings can be applied. It is
    powered off only if a clean shutdown takes longer than 5 minutes.

.PARAMETER Reinstall
    Re-attach the ISO and boot it first, even on an installed VM. WARNING: re-runs the
    unattended installer, which wipes every disk. Cannot be combined with another action.

.PARAMETER Rebuild
    Remove the VM with its checkpoints and VHD directory, then create it again with the
    ISO attached. WARNING: all VM data is lost. Cannot be combined
    with another action.

.PARAMETER Destroy
    Remove the VM with its checkpoints and VHD directory, keeping the switch and NAT.
    WARNING: all VM data is lost. Cannot be combined with another action.

.PARAMETER Compact
    Shut the VM down (never powering it off), compact its attached disks and start it
    again if this run stopped it. Run fstrim in the guest first. Checkpoint parent disks
    are left alone. Cannot be combined with another action.

.PARAMETER Allowlist
    Resolve the internet allowlist again and reapply the port ACLs of an existing VM
    that has an internet limit. The VM may keep running. Rejects -IsoPath, -Start and
    -Force. Cannot be combined with another action.

.PARAMETER Start
    Start the VM after configuring it. After an install, also wait for it to finish,
    detach the ISO and restart the VM. Rejected with -Destroy, -Compact and -Allowlist.

.EXAMPLE
    .\create-nix-vm.ps1 -VM dcyclops -IsoPath E:\isos\dcyclops-nix-auto.iso -Rebuild -Start

    Throw away dcyclops (if present), recreate it from scratch, and boot it
    into the unattended installer.

.EXAMPLE
    .\create-nix-vm.ps1 -VM dev -Destroy

    Remove the desktop VM and everything stored for it.

.EXAMPLE
    .\create-nix-vm.ps1 -VM dcyclops -Compact

    Shrink dcyclops's disk files after trimming in the guest.

.EXAMPLE
    .\create-nix-vm.ps1 -VM dcyclops -Allowlist

    Refresh the addresses dcyclops may reach on the internet.
#>

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory)]
    [ValidateSet('dcyclops', 'dev')]
    [string]$VM,

    [string]$IsoPath,

    [switch]$Force,

    [switch]$Reinstall,

    [switch]$Rebuild,

    [switch]$Destroy,

    [switch]$Compact,

    [switch]$Allowlist,

    [switch]$Start
)

$ErrorActionPreference = "Stop"

$actions = @('Destroy', 'Compact', 'Allowlist', 'Rebuild', 'Reinstall') | Where-Object { $PSBoundParameters[$_] }
if ($actions.Count -gt 1)
{
    throw "-$($actions -join ', -') cannot be combined. Use only one of -Destroy, -Compact, -Allowlist, -Rebuild and -Reinstall."
}

# Parameters each action would silently ignore.
$ignoredBy = @{
    Allowlist = 'Start', 'Force', 'IsoPath'
    Destroy   = 'Start', 'IsoPath'
    Compact   = 'Start', 'IsoPath'
}
foreach ($action in $ignoredBy.Keys | Where-Object { $PSBoundParameters[$_] })
{
    $ignored = $ignoredBy[$action] | Where-Object { $PSBoundParameters.ContainsKey($_) }
    if ($ignored)
    {
        throw "-$action cannot be combined with -$($ignored -join ', -')."
    }
}

# Per-VM settings.
$VMConfigs = @{
    dcyclops = @{
        Name          = "[nix] dcyclops.homelab.zezura.cc"
        MemoryStartup = 8GB
        CPUCount      = 2
        VHDSize       = 512GB
        DataVHDSize   = 8TB
        DataVHDCount  = 2
        LimitInternet = $true
    }
    dev = @{
        Name          = "[nix] dev"
        MemoryStartup = 4GB
        CPUCount      = 2
        VHDSize       = 16GB
        LimitInternet = $false
    }
}

$VMConfig = $VMConfigs[$VM]

# Every VM shares this switch and subnet. interface-forwarding.ps1 repeats the subnet.
$SwitchName = "NixHomelabDev"
$HostIPAddress = "172.16.1.1"
$Subnet = "172.16.1.0/24"
$PrefixLength = [int]($Subnet -split "/")[1]

$Name = $VMConfig.Name

# PowerShell reads [ and ] as wildcards, so the VM is always found by exact name with
# Get-LabVM and passed as an object, and its folder and disk are named without them.
$StorageName = $Name -replace '[\[\]]', ''

function Get-LabVM
{
    $vms = Get-VM | Where-Object { $_.Name -eq $Name }
    if ($vms.Count -gt 1)
    {
        throw "$($vms.Count) VMs are named '$Name'. Rename or remove the extra ones in Hyper-V Manager first."
    }
    $vms
}

# A checkpoint points the drive at an .avhdx, so drives are matched by the VHD at the
# bottom of its chain.
function Get-BaseVhdPath([string]$Path)
{
    $vhd = Get-VHD -Path $Path
    while ($vhd.ParentPath) { $vhd = Get-VHD -Path $vhd.ParentPath }
    $vhd.Path
}

# A checkpoint's .avhdx holds only the changes, so the disk's size is the whole chain's.
function Get-VhdChainFileSize([string]$Path)
{
    $total = 0
    $vhd = Get-VHD -Path $Path
    while ($vhd)
    {
        $total += $vhd.FileSize
        $vhd = $vhd.ParentPath ? (Get-VHD -Path $vhd.ParentPath) : $null
    }
    $total
}

function Get-LabDiskDrive([string]$BaseVhdPath)
{
    Get-VMHardDiskDrive -VM (Get-LabVM) -ErrorAction SilentlyContinue |
        Where-Object { (Get-BaseVhdPath $_.Path) -eq $BaseVhdPath } |
        Select-Object -First 1
}

$MemoryStartup = $VMConfig.MemoryStartup
$CPUCount = $VMConfig.CPUCount

# Every switch shares this lab's own NAT. Its 172.16.0.0/16 prefix contains
# each VM's /24 subnet.
$NatName = "NixHomelabNAT"
$NatPrefix = "172.16.0.0/16"
$LabAdapterAliases = @("vEthernet (NixHomelabDev)")

# The VM's port ACLs allow these and deny everything else, in both directions. They must
# match modules/nixos/lan-sources.nix.
$PrivateRanges = @("192.168.1.0/24", "172.16.0.0/12")

# Names resolve on each run with plain DNS from $AllowlistResolver (the guest uses DNS over TLS).
# Let's Encrypt publishes no addresses, so rerun to pick up new ones.
$InternetAllowlist = @(
    # DNS over TLS. These addresses must match modules/nixos/dns-upstreams.nix.
    @{ Remote = "1.1.1.1", "1.0.0.1"; Protocol = "TCP"; Port = 853 }
    # NTS key exchange, then NTP
    @{ Remote = "time.cloudflare.com"; Protocol = "TCP"; Port = 4460 }
    @{ Remote = "time.cloudflare.com"; Protocol = "UDP"; Port = 123 }
    # The DNS-01 challenge records, then the certificate
    @{ Remote = "api.cloudflare.com"; Protocol = "TCP"; Port = 443 }
    @{ Remote = "acme-v02.api.letsencrypt.org", "acme-staging-v02.api.letsencrypt.org"; Protocol = "TCP"; Port = 443 }
)
$AllowlistResolver = "1.1.1.1"

# The only integration services the guest uses. The English names Get-VMIntegrationService returns.
$IntegrationServices = "Shutdown", "Heartbeat", "Time Synchronization", "VSS", "Key-Value Pair Exchange"

$VMPath = "E:\Hyper-V VMs"
$VMRoot = [System.IO.Path]::GetFullPath((Join-Path $VMPath $StorageName))
$VHDDirectory = Join-Path $VMRoot "Virtual Hard Disks"
$VHDPath = Join-Path $VHDDirectory "$StorageName.vhdx"
$VHDSize = $VMConfig.VHDSize
$VHDSizeGB = [int]($VHDSize / 1GB)

# Optional data disks, attached in order so the guest sees them as /dev/sdb, /dev/sdc, ...
$DataVHDSize = $VMConfig.DataVHDSize
$DataVHDPaths = @(
    if ($VMConfig.DataVHDCount)
    {
        1..$VMConfig.DataVHDCount | ForEach-Object { Join-Path $VHDDirectory "$StorageName-data$_.vhdx" }
    }
)

function Add-LabDataDisk([string]$Path)
{
    if (-not (Test-Path -LiteralPath $Path))
    {
        Write-Host "Creating $([int]($DataVHDSize / 1GB)) GB Dynamic data VHD..." -ForegroundColor Cyan
        New-VHD -Path $Path -SizeBytes $DataVHDSize -Dynamic | Out-Null
    }

    Add-VMHardDiskDrive -VM (Get-LabVM) -ControllerType SCSI -Path $Path
}

# Resolves every name up front, so a failed lookup throws before anything is changed.
function Resolve-LabInternetAllowlist
{
    $allowed = foreach ($entry in $InternetAllowlist)
    {
        foreach ($remote in $entry.Remote)
        {
            $addresses = @(
                if ($remote -as [ipaddress]) { $remote }
                else
                {
                    Resolve-DnsName -Name $remote -Type A -Server $AllowlistResolver -DnsOnly |
                        Where-Object { $_.Type -eq 'A' } |
                        ForEach-Object { $_.IPAddress }
                }
            )
            if ($addresses.Count -eq 0)
            {
                throw "'$remote' has no IPv4 address, so the allowlist for '$Name' was left unchanged."
            }

            foreach ($address in $addresses)
            {
                [pscustomobject]@{ Address = $address; Protocol = $entry.Protocol; Port = $entry.Port }
            }
        }
    }
    @($allowed | Sort-Object -Property Address, Protocol, Port -Unique)
}

# Host firewall rules don't see traffic WinNAT forwards, so the VM's switch port filters it.
# If anything fails after the old rules are removed, the port is left denying everything.
function Set-LabInternetAllowlist
{
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] $Adapter,
        [Parameter(Mandatory)] $Allowed
    )

    if (-not $PSCmdlet.ShouldProcess($Name, "Allow only private ranges and $($Allowed.Count) internet endpoints"))
    {
        return
    }

    # The highest weight is checked first and the first match wins. Port ACLs have no implicit
    # deny, so the deny-alls at weights 1 (inbound) and 2 (outbound) stay in place and only
    # the rules above them are replaced.
    $denyAll = @{ Inbound = 1; Outbound = 2 }
    function Set-DenyAllAcl
    {
        $existing = @(Get-VMNetworkAdapterExtendedAcl -VMNetworkAdapter $Adapter)
        foreach ($direction in $denyAll.Keys)
        {
            $weight = $denyAll[$direction]
            if (-not ($existing | Where-Object { $_.Action -eq 'Deny' -and $_.Direction -eq $direction -and $_.Weight -eq $weight }))
            {
                Add-VMNetworkAdapterExtendedAcl -VMNetworkAdapter $Adapter -Action Deny -Direction $direction -Weight $weight
            }
        }
    }

    function Remove-AllowAcl
    {
        Get-VMNetworkAdapterExtendedAcl -VMNetworkAdapter $Adapter |
            Where-Object { $_.Weight -gt 2 } |
            Remove-VMNetworkAdapterExtendedAcl
    }

    Write-Host "Setting the port ACLs of VM '$Name'..." -ForegroundColor Cyan
    try
    {
        Set-DenyAllAcl
        Remove-AllowAcl

        $weight = 3
        foreach ($range in $PrivateRanges)
        {
            foreach ($direction in 'Inbound', 'Outbound')
            {
                Add-VMNetworkAdapterExtendedAcl -VMNetworkAdapter $Adapter -Action Allow -Direction $direction `
                    -RemoteIPAddress $range -Weight ($weight++)
            }
        }

        foreach ($rule in $Allowed)
        {
            Add-VMNetworkAdapterExtendedAcl -VMNetworkAdapter $Adapter -Action Allow -Direction Outbound `
                -RemoteIPAddress $rule.Address -Protocol $rule.Protocol -RemotePort $rule.Port `
                -Stateful $true -IdleSessionTimeout 3600 -Weight ($weight++)
            Write-Host "  Allowed $($rule.Protocol) $($rule.Address):$($rule.Port)"
        }
    }
    catch
    {
        $failure = $_.Exception.Message
        try
        {
            Remove-AllowAcl
            Set-DenyAllAcl
        }
        catch
        {
            throw "Setting the port ACLs of '$Name' failed ($failure), and so did denying all traffic ($($_.Exception.Message)). The VM has NO reliable ACLs: do not start it. Remove it and run this again."
        }
        throw "Setting the port ACLs of '$Name' failed ($failure). The port now denies all traffic. If this run was creating the VM, it has been removed; otherwise run this again before relying on the VM."
    }
}

function Remove-LabVM
{
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    $existingVm = Get-LabVM

    if ($existingVm)
    {
        if ($PSCmdlet.ShouldProcess($Name, "Turn off and remove VM"))
        {
            if ($existingVm.State -eq 'Saved')
            {
                Write-Host "Discarding the saved state of VM '$Name'..." -ForegroundColor Cyan
                Remove-VMSavedState -VM (Get-LabVM)
            }
            elseif ($existingVm.State -ne 'Off')
            {
                # Also turns off a paused VM.
                Write-Host "Turning off VM '$Name'..." -ForegroundColor Cyan
                Stop-VM -VM (Get-LabVM) -TurnOff -Force -Confirm:$false
            }

            Write-Host "Removing the port ACLs of VM '$Name'..." -ForegroundColor Cyan
            foreach ($adapter in Get-VMNetworkAdapter -VM (Get-LabVM))
            {
                Get-VMNetworkAdapterExtendedAcl -VMNetworkAdapter $adapter | Remove-VMNetworkAdapterExtendedAcl
            }

            # With its disks attached, Remove-VM merges each checkpoint into its base
            # disk in the background, which locks the disks deleted below.
            Get-VMHardDiskDrive -VM (Get-LabVM) | Remove-VMHardDiskDrive

            Write-Host "Removing VM '$Name'..." -ForegroundColor Cyan
            Remove-VM -VM (Get-LabVM) -Force -Confirm:$false
        }
    }
    else
    {
        Write-Host "VM '$Name' does not exist; nothing to remove." -ForegroundColor Yellow
    }

    if (Test-Path -LiteralPath $VMRoot)
    {
        if ($PSCmdlet.ShouldProcess($VMRoot, "Delete VM storage (VHDs and checkpoint files)"))
        {
            Write-Host "Deleting '$VMRoot'..." -ForegroundColor Cyan
            Remove-Item -LiteralPath $VMRoot -Recurse -Force
        }
    }
}

# With -TurnOffOnTimeout, powers the VM off after the 5-minute wait instead of throwing.
function Stop-LabVMGracefully
{
    param([switch]$TurnOffOnTimeout)

    # A graceful shutdown lets the guest flush its filesystems. Stop-VM can block
    # indefinitely, so run it as a job and poll the state against a deadline.
    Write-Host "Shutting down VM '$Name' (up to 5 minutes)..." -ForegroundColor Cyan
    $stopJob = Stop-VM -VM (Get-LabVM) -Force -Confirm:$false -AsJob
    $deadline = (Get-Date).AddMinutes(5)
    while ((Get-LabVM).State -ne 'Off' -and $stopJob.State -ne 'Failed' -and (Get-Date) -lt $deadline)
    {
        Start-Sleep -Seconds 5
    }

    $stopFailure = if ($stopJob.State -eq 'Failed')
    {
        ($stopJob.ChildJobs.JobStateInfo.Reason.Message | Select-Object -First 1) ?? $stopJob.JobStateInfo.Reason.Message
    }
    Stop-Job $stopJob -ErrorAction SilentlyContinue
    Remove-Job $stopJob -Force -ErrorAction SilentlyContinue

    if ((Get-LabVM).State -ne 'Off')
    {
        if ($stopFailure)
        {
            throw "Shutting down VM '$Name' failed: $stopFailure"
        }

        if (-not $TurnOffOnTimeout)
        {
            throw "VM '$Name' did not shut down within 5 minutes. It was left as is."
        }

        Write-Warning "VM '$Name' did not shut down within 5 minutes. Powering it off."
        Stop-VM -VM (Get-LabVM) -TurnOff -Force -Confirm:$false
    }
}

if ($Destroy)
{
    Remove-LabVM
    return
}

if ($Allowlist)
{
    if (-not $VMConfig.LimitInternet)
    {
        throw "-Allowlist needs a VM with an internet limit, and '$VM' has none."
    }

    if (-not (Get-LabVM))
    {
        throw "VM '$Name' does not exist."
    }

    $allowedEndpoints = Resolve-LabInternetAllowlist
    foreach ($labAdapter in Get-VMNetworkAdapter -VM (Get-LabVM))
    {
        Set-LabInternetAllowlist -Adapter $labAdapter -Allowed $allowedEndpoints
    }
    return
}

if ($Compact)
{
    $existingVm = Get-LabVM
    if (-not $existingVm)
    {
        throw "VM '$Name' does not exist."
    }

    if ($existingVm.State -notin 'Running', 'Off')
    {
        throw "VM '$Name' is $($existingVm.State); start or turn it off first."
    }

    $stoppedByThisRun = $false
    if ($existingVm.State -eq 'Running')
    {
        Stop-LabVMGracefully
        $stoppedByThisRun = $true
    }

    try
    {
        if ((Get-LabVM).State -ne 'Off')
        {
            throw "VM '$Name' is not Off; refusing to compact."
        }

        foreach ($path in Get-VMHardDiskDrive -VM (Get-LabVM) | ForEach-Object { $_.Path })
        {
            $vhd = Get-VHD -Path $path
            if ($vhd.Attached)
            {
                Write-Warning "Skipping '$path': it is still attached."
                continue
            }

            if ($vhd.VhdType -eq 'Differencing')
            {
                Write-Warning "'$path' is a differencing disk; compacting only shrinks the checkpoint diff, not the base disk."
            }

            $before = (Get-Item -LiteralPath $path).Length
            Write-Host "Compacting '$path'..." -ForegroundColor Cyan
            Optimize-VHD -Path $path -Mode Full
            $after = (Get-Item -LiteralPath $path).Length
            Write-Host ("  {0:N1} GB -> {1:N1} GB" -f ($before / 1GB), ($after / 1GB))
        }
    }
    finally
    {
        if ($stoppedByThisRun)
        {
            Write-Host "Starting VM '$Name'..." -ForegroundColor Cyan
            Start-VM -VM (Get-LabVM)
        }
    }
    return
}

if (-not $IsoPath)
{
    throw "-IsoPath is required unless -Destroy, -Compact or -Allowlist is given."
}

# VMMS attaches ISOs as the computer account, which cannot read network shares.
function Test-NetworkPath([string]$Path)
{
    # \\server\share, //server/share and \\?\UNC\...; \\?\C:\ is a local path.
    if ($Path -match '^[\\/]{2}' -and $Path -notmatch '^[\\/]{2}[?.][\\/][A-Za-z]:')
    {
        return $true
    }

    $root = [System.IO.Path]::GetPathRoot($Path)
    return $root -match '^[A-Za-z]:' -and [System.IO.DriveInfo]::new($root).DriveType -eq 'Network'
}

if (Test-NetworkPath $IsoPath)
{
    throw "-IsoPath must be on a local disk, not a network share ($IsoPath)."
}

# Absolute, because VMMS doesn't share this process's working directory and $dvd.Path is
# compared later.
try
{
    $IsoPath = (Resolve-Path -LiteralPath $IsoPath).Path
}
catch
{
    throw "ISO not found: $IsoPath"
}

if (Test-NetworkPath $IsoPath)
{
    throw "-IsoPath must be on a local disk, not a network share ($IsoPath)."
}

if (-not (Split-Path -Leaf $IsoPath).StartsWith("$VM-", [System.StringComparison]::OrdinalIgnoreCase))
{
    throw "-IsoPath must be named '$VM-*.iso' to match -VM $VM ($IsoPath)."
}

function Test-CidrOverlap
{
    param(
        [Parameter(Mandatory)][string]$CidrA,
        [Parameter(Mandatory)][string]$CidrB
    )

    $ranges = foreach ($cidr in $CidrA, $CidrB)
    {
        $addr, $len = $cidr -split '/'
        [uint64]$start = 0
        foreach ($byte in ([System.Net.IPAddress]::Parse($addr)).GetAddressBytes())
        {
            $start = $start * 256 + $byte
        }
        [uint64]$size = [math]::Pow(2, 32 - [int]$len)
        $start -= $start % $size
        , @($start, ($start + $size - 1))
    }

    return $ranges[0][0] -le $ranges[1][1] -and $ranges[1][0] -le $ranges[0][1]
}

function Assert-NatAvailable
{
    foreach ($nat in Get-NetNat -ErrorAction SilentlyContinue)
    {
        $prefix = $nat.InternalIPInterfaceAddressPrefix

        if ($nat.Name -eq $NatName)
        {
            if ($prefix -ne $NatPrefix)
            {
                throw "NAT '$NatName' is on $prefix, not $NatPrefix. Remove it and run this again; this script will not change a NAT."
            }
        }
        elseif ($prefix -and $prefix -notmatch ':' -and (Test-CidrOverlap $prefix $NatPrefix))
        {
            throw "NAT '$($nat.Name)' ($prefix) overlaps this lab's range $NatPrefix. Remove or renumber it first; this script will not change it."
        }
        else
        {
            Write-Warning "Another NAT '$($nat.Name)' ($prefix) exists. Microsoft supports only one NAT per host, so running both is unsupported."
        }
    }

    # Once the NAT and switch exist, an address inside the range is theirs or WSL's, which
    # Windows places there itself.
    if ((Get-NetNat -Name $NatName -ErrorAction SilentlyContinue) -and (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue))
    {
        return
    }

    $clash = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.InterfaceAlias -notin $LabAdapterAliases -and (Test-CidrOverlap "$($_.IPAddress)/32" $NatPrefix) } |
        Select-Object -First 1

    if ($clash)
    {
        throw "Adapter '$($clash.InterfaceAlias)' has address $($clash.IPAddress), inside this lab's range $NatPrefix."
    }
}

function Assert-Prerequisite
{
    if (-not (Get-Module -ListAvailable Hyper-V))
    {
        throw "Hyper-V PowerShell module is not installed."
    }

    if (-not (Test-Path -LiteralPath $IsoPath -PathType Leaf))
    {
        throw "ISO is not a file: $IsoPath"
    }

    $vmDriveRoot = [System.IO.Path]::GetPathRoot($VMPath)
    if ($vmDriveRoot -and -not (Test-Path -LiteralPath $vmDriveRoot))
    {
        throw "VM storage location is not available: $vmDriveRoot (from `$VMPath = $VMPath)"
    }

    Assert-NatAvailable
}

Assert-Prerequisite

function Initialize-NetworkSwitch
{
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    $switch = Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue

    if (-not $switch)
    {
        if ($PSCmdlet.ShouldProcess($SwitchName, "Create Internal Virtual Switch"))
        {
            Write-Host "Creating Virtual Switch '$SwitchName'..." -ForegroundColor Cyan
            New-VMSwitch -Name $SwitchName -SwitchType Internal | Out-Null
        }
    }
    elseif ($switch.SwitchType -ne 'Internal')
    {
        throw "Virtual switch '$SwitchName' is $($switch.SwitchType), not Internal. Remove it and run this again; this script will not change a switch."
    }
    else
    {
        Write-Host "Virtual switch '$SwitchName' already exists." -ForegroundColor Yellow
    }

    $adapterAlias = "vEthernet ($SwitchName)"

    $adapter = $null
    for ($i = 0; $i -lt 20; $i++)
    {
        $adapter = Get-NetAdapter -Name $adapterAlias -ErrorAction SilentlyContinue
        if ($adapter) { break }
        Start-Sleep -Seconds 1
    }

    if (-not $adapter)
    {
        if (-not $WhatIfPreference)
        {
            throw "Adapter '$adapterAlias' did not appear after 20s, so the gateway IP $HostIPAddress/$PrefixLength cannot be assigned and VM guests would have no gateway."
        }
    }
    else
    {
        $ip = Get-NetIPAddress -InterfaceAlias $adapterAlias -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -eq $HostIPAddress }

        if ($ip -and $ip.PrefixLength -ne $PrefixLength)
        {
            throw "'$adapterAlias' already has $HostIPAddress/$($ip.PrefixLength), not /$PrefixLength. Remove that address and run this again; VM guests would have no working gateway."
        }

        if (-not $ip)
        {
            if ($PSCmdlet.ShouldProcess($adapterAlias, "Assign Gateway IP $HostIPAddress/$PrefixLength"))
            {
                Write-Host "Assigning IP $HostIPAddress to $adapterAlias (subnet $Subnet)..." -ForegroundColor Cyan

                Get-NetIPAddress -InterfaceAlias $adapterAlias -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                    Where-Object { $_.IPAddress -notlike "169.254.*" } |
                    Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue

                try
                {
                    New-NetIPAddress `
                        -InterfaceAlias $adapterAlias `
                        -IPAddress $HostIPAddress `
                        -PrefixLength $PrefixLength `
                        -ErrorAction Stop | Out-Null
                }
                catch
                {
                    throw "Failed to assign $HostIPAddress/$PrefixLength to '$adapterAlias': $($_.Exception.Message) VM guests would have no gateway."
                }
            }
        }
    }
}

function Initialize-LabNat
{
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    if (Get-NetNat -Name $NatName -ErrorAction SilentlyContinue)
    {
        Write-Host "NAT '$NatName' ($NatPrefix) already exists." -ForegroundColor Yellow
        return
    }

    if ($PSCmdlet.ShouldProcess($NatName, "Create NAT ($NatPrefix)"))
    {
        Write-Host "Creating NAT '$NatName' ($NatPrefix)..." -ForegroundColor Cyan
        try
        {
            New-NetNat -Name $NatName -InternalIPInterfaceAddressPrefix $NatPrefix -ErrorAction Stop | Out-Null
        }
        catch
        {
            throw "Windows refused to create NAT '$NatName' ($NatPrefix): $($_.Exception.Message) Microsoft supports only one NAT per host, so another NAT may be blocking it."
        }
    }
}

Initialize-NetworkSwitch
Initialize-LabNat

# Resolved before anything is removed, so a failed lookup cannot leave a rebuilt VM without ACLs.
if ($VMConfig.LimitInternet)
{
    $allowedEndpoints = Resolve-LabInternetAllowlist
}

if ($Rebuild)
{
    Remove-LabVM
}

if (-not (Test-Path -LiteralPath $VMPath))
{
    if ($PSCmdlet.ShouldProcess($VMPath, "Create VM directory"))
    {
        New-Item -ItemType Directory -Path $VMPath -Force | Out-Null
    }
}

if (-not (Test-Path -LiteralPath $VHDDirectory))
{
    if ($PSCmdlet.ShouldProcess($VHDDirectory, "Create VHD directory"))
    {
        New-Item -ItemType Directory -Path $VHDDirectory -Force | Out-Null
    }
}

$currentVm = Get-LabVM
$vmIsNew = $false

if (-not $currentVm)
{
    foreach ($path in @($VHDPath) + $DataVHDPaths)
    {
        if (Test-Path -LiteralPath $path)
        {
            throw "VHD already exists but VM does not: $path"
        }
    }

    if ($PSCmdlet.ShouldProcess($Name, "Create ${VHDSizeGB}GB Dynamic VHD and Generation 2 VM"))
    {
        # Roll back only what this run created, so a retry starts clean.
        $createdVhdPaths = @()
        $createdVm = $false

        try
        {
            Write-Host "Creating $VHDSizeGB GB Dynamic VHD..." -ForegroundColor Cyan
            New-VHD -Path $VHDPath -SizeBytes $VHDSize -Dynamic | Out-Null
            $createdVhdPaths += $VHDPath

            Write-Host "Creating Generation 2 VM '$Name'..." -ForegroundColor Cyan

            # New-VM adds a folder named after the VM under -Path for its configuration.
            New-VM `
                -Name $Name `
                -Generation 2 `
                -Path $VMRoot `
                -MemoryStartupBytes $MemoryStartup `
                -VHDPath $VHDPath `
                -SwitchName $SwitchName | Out-Null
            $createdVm = $true

            Set-VM `
                -VM (Get-LabVM) `
                -SnapshotFileLocation $VMRoot `
                -SmartPagingFilePath $VMRoot

            foreach ($dataVhdPath in $DataVHDPaths)
            {
                $createdVhdPaths += $dataVhdPath
                Add-LabDataDisk $dataVhdPath
            }

            # Limited before anything else can fail, so a failure removes the VM instead of leaving it open.
            # Part of the creation already approved, so it can't be declined on its own.
            if ($VMConfig.LimitInternet)
            {
                foreach ($labAdapter in Get-VMNetworkAdapter -VM (Get-LabVM))
                {
                    Set-LabInternetAllowlist -Adapter $labAdapter -Allowed $allowedEndpoints -Confirm:$false
                }
            }

            $vmIsNew = $true
        }
        catch
        {
            Write-Warning "Creating '$Name' failed. Removing what this run created."

            if ($createdVm)
            {
                Remove-VM -VM (Get-LabVM) -Force -Confirm:$false -ErrorAction SilentlyContinue
            }

            foreach ($createdPath in $createdVhdPaths)
            {
                Remove-Item -LiteralPath $createdPath -Force -ErrorAction SilentlyContinue
            }

            # Leaves the folder alone if anything else is in it.
            foreach ($directory in $VHDDirectory, $VMRoot)
            {
                if ((Test-Path -LiteralPath $directory) -and -not (Get-ChildItem -LiteralPath $directory -Recurse -File -Force))
                {
                    Remove-Item -LiteralPath $directory -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            throw
        }
    }
}
else
{
    if ($currentVm.Generation -ne 2)
    {
        throw "VM '$Name' already exists but is Generation $($currentVm.Generation). This script requires a Generation 2 VM."
    }

    Write-Host "VM '$Name' already exists (Generation 2). Ensuring configuration..." -ForegroundColor Yellow
}

$targetVm = Get-LabVM

if (-not $targetVm)
{
    Write-Host "VM '$Name' does not exist (WhatIf mode or creation skipped). Skipping configuration steps." -ForegroundColor Yellow
    return
}

# Every file the VM uses must be under its own folder, including on a VM that
# already existed. Move-VMStorage can move one that isn't.
$misplaced = @(
    $targetVm.ConfigurationLocation
    $targetVm.SnapshotFileLocation
    $targetVm.SmartPagingFilePath
    Get-VMHardDiskDrive -VM (Get-LabVM) | ForEach-Object { $_.Path }
) | Where-Object {
    $_ -and -not ([System.IO.Path]::GetFullPath($_).TrimEnd('\') + '\').StartsWith($VMRoot + '\', [System.StringComparison]::OrdinalIgnoreCase)
}

if ($misplaced)
{
    throw "VM '$Name' has files outside '$VMRoot': $($misplaced -join ', ')"
}

# Almost every Set-* below needs the VM Off, so stop here rather than halfway through.
if ($targetVm.State -ne 'Off')
{
    # -Rebuild needs no -Force: it only gets here under -WhatIf, where the old VM remains.
    if ($Force -or $Rebuild)
    {
        if ($PSCmdlet.ShouldProcess($Name, "Stop VM (currently $($targetVm.State)) to apply offline-only configuration"))
        {
            Stop-LabVMGracefully -TurnOffOnTimeout
            $targetVm = Get-LabVM
        }
    }
    else
    {
        throw "VM '$Name' is $($targetVm.State). Stop it first, or re-run with -Force to shut it down automatically."
    }
}

$systemVhd = Get-VHD -Path $VHDPath -ErrorAction SilentlyContinue

if ($systemVhd -and $systemVhd.Size -lt $VHDSize)
{
    Write-Host "System disk is $([int]($systemVhd.Size / 1GB)) GB, not $VHDSizeGB GB. It is never resized here; recreate the VM to get the new size." -ForegroundColor Yellow
}

# The guest finds its disks by order, so an extra one, such as an older data disk, would
# shift them.
$expectedVhds = @($VHDPath) + $DataVHDPaths
$unexpected = @(Get-VMHardDiskDrive -VM (Get-LabVM) |
        Where-Object { $expectedVhds -notcontains (Get-BaseVhdPath $_.Path) } |
        ForEach-Object { $_.Path })

if ($unexpected)
{
    throw "VM '$Name' has disks this script doesn't manage: $($unexpected -join ', '). Remove them first, or use -Rebuild."
}

foreach ($dataVhdPath in $DataVHDPaths)
{
    if (-not (Get-LabDiskDrive $dataVhdPath))
    {
        $DataVHDSizeGB = [int]($DataVHDSize / 1GB)

        if ($PSCmdlet.ShouldProcess($Name, "Create and attach ${DataVHDSizeGB}GB Dynamic data VHD '$dataVhdPath'"))
        {
            Add-LabDataDisk $dataVhdPath

            if (-not ($vmIsNew -or $Rebuild -or $Reinstall))
            {
                Write-Host "Data disk added to an installed VM. It stays blank until the VM is reinstalled." -ForegroundColor Yellow
            }
        }
    }
}

if ($PSCmdlet.ShouldProcess($Name, "Configure Memory ($($MemoryStartup / 1GB) GB Static)"))
{
    Set-VMMemory `
        -VM (Get-LabVM) `
        -DynamicMemoryEnabled $false `
        -StartupBytes $MemoryStartup
}

$proc = Get-VMProcessor -VM (Get-LabVM) -ErrorAction SilentlyContinue

if (-not $proc -or $proc.Count -ne $CPUCount -or -not $proc.ExposeVirtualizationExtensions)
{
    if ($PSCmdlet.ShouldProcess($Name, "Configure CPU ($CPUCount vCPUs, Enable Nested Virtualization)"))
    {
        Set-VMProcessor `
            -VM (Get-LabVM) `
            -Count $CPUCount `
            -ExposeVirtualizationExtensions $true
    }
}

if ($PSCmdlet.ShouldProcess($Name, "Configure VM options & disable automatic checkpoints"))
{
    Set-VM `
        -VM (Get-LabVM) `
        -AutomaticCheckpointsEnabled $false `
        -AutomaticStartAction StartIfRunning `
        -AutomaticStopAction ShutDown `
        -CheckpointType Standard
}

$disabledServices = Get-VMIntegrationService -VM (Get-LabVM) -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -in $IntegrationServices -and -not $_.Enabled }

if ($disabledServices)
{
    foreach ($service in $disabledServices)
    {
        if ($PSCmdlet.ShouldProcess($Name, "Enable Integration Service '$($service.Name)'"))
        {
            Enable-VMIntegrationService -VM (Get-LabVM) -Name $service.Name
        }
    }
}

# Not decided by the checkpoint: it can be deleted, and attaching the ISO to an installed
# VM would wipe it. A fresh VHDX is a few MB; an installed system, with its checkpoints, is GBs.
$checkpointName = "pre-os-install"
$systemDrive = Get-LabDiskDrive $VHDPath
$systemDiskBlank = $systemDrive -and (Get-VhdChainFileSize $systemDrive.Path) -lt 1GB
$applyIso = $Reinstall -or $Rebuild -or $systemDiskBlank

if ($applyIso)
{
    $dvd = Get-VMDvdDrive -VM (Get-LabVM) -ErrorAction SilentlyContinue | Select-Object -First 1

    if (-not $dvd)
    {
        if ($PSCmdlet.ShouldProcess($Name, "Add DVD drive with ISO '$IsoPath'"))
        {
            $dvd = Add-VMDvdDrive -VM (Get-LabVM) -Path $IsoPath -Passthru
        }
    }
    elseif ($dvd.Path -ne $IsoPath)
    {
        if ($PSCmdlet.ShouldProcess($Name, "Set DVD drive ISO to '$IsoPath'"))
        {
            Set-VMDvdDrive `
                -VMDvdDrive $dvd `
                -Path $IsoPath
        }
    }

    $dvdDrive = Get-VMDvdDrive -VM (Get-LabVM) -ErrorAction SilentlyContinue | Select-Object -First 1
    $diskDrive = Get-LabDiskDrive $VHDPath

    # A blank disk fails to boot and falls through to the DVD; -Reinstall must put the DVD
    # first to boot over an existing OS.
    if ($Reinstall -and -not ($vmIsNew -or $Rebuild))
    {
        if ($dvdDrive -and $PSCmdlet.ShouldProcess($Name, "Set first boot device to DVD drive"))
        {
            Set-VMFirmware -VM (Get-LabVM) -FirstBootDevice $dvdDrive
        }
    }
    elseif ($dvdDrive -and $diskDrive)
    {
        if ($PSCmdlet.ShouldProcess($Name, "Set boot order: hard disk, DVD drive, then the rest"))
        {
            $rest = @((Get-VMFirmware -VM (Get-LabVM)).BootOrder | Where-Object {
                    $_.Device -and $_.Device.Id -ne $diskDrive.Id -and $_.Device.Id -ne $dvdDrive.Id
                } | ForEach-Object { $_.Device })

            Set-VMFirmware -VM (Get-LabVM) -BootOrder (@($diskDrive, $dvdDrive) + $rest)
        }
    }
}
else
{
    Write-Host "Leaving ISO / boot order untouched (existing VM). Pass -Reinstall to re-arm the installer." -ForegroundColor Yellow
}

if ($PSCmdlet.ShouldProcess($Name, "Disable Secure Boot"))
{
    Set-VMFirmware `
        -VM (Get-LabVM) `
        -EnableSecureBoot Off
}

$vmSecurity = Get-VMSecurity -VM (Get-LabVM) -ErrorAction SilentlyContinue

if (-not $vmSecurity -or -not $vmSecurity.TpmEnabled)
{
    if ($PSCmdlet.ShouldProcess($Name, "Enable Virtual TPM"))
    {
        Write-Host "Enabling Virtual TPM for '$Name'..." -ForegroundColor Cyan
        Set-VMKeyProtector -VM (Get-LabVM) -NewLocalKeyProtector
        Enable-VMTPM -VM (Get-LabVM)
    }
}

$adapter = Get-VMNetworkAdapter -VM (Get-LabVM) -ErrorAction SilentlyContinue | Select-Object -First 1

if ($adapter -and $adapter.SwitchName -ne $SwitchName)
{
    if ($PSCmdlet.ShouldProcess($Name, "Connect network adapter to switch '$SwitchName'"))
    {
        Connect-VMNetworkAdapter `
            -VMNetworkAdapter $adapter `
            -SwitchName $SwitchName
    }
}

foreach ($labAdapter in Get-VMNetworkAdapter -VM (Get-LabVM) -ErrorAction SilentlyContinue)
{
    if ($VMConfig.LimitInternet)
    {
        if (-not $vmIsNew)
        {
            Set-LabInternetAllowlist -Adapter $labAdapter -Allowed $allowedEndpoints
        }
    }
    elseif ($PSCmdlet.ShouldProcess($Name, "Remove port ACLs"))
    {
        Get-VMNetworkAdapterExtendedAcl -VMNetworkAdapter $labAdapter | Remove-VMNetworkAdapterExtendedAcl
    }
}

if ($applyIso)
{
    $snapshot = Get-VMSnapshot -VM (Get-LabVM) -Name $checkpointName -ErrorAction SilentlyContinue

    if (-not $snapshot)
    {
        if ($PSCmdlet.ShouldProcess($Name, "Create checkpoint '$checkpointName'"))
        {
            Write-Host "Creating checkpoint '$checkpointName'..." -ForegroundColor Cyan
            Checkpoint-VM -VM (Get-LabVM) -SnapshotName $checkpointName
        }
    }
    else
    {
        Write-Host "Checkpoint '$checkpointName' already exists." -ForegroundColor Yellow
    }
}

if (-not $WhatIfPreference)
{
    $problems = @(
        if (-not (Get-VMProcessor -VM (Get-LabVM)).ExposeVirtualizationExtensions) { "nested virtualization is off" }
        Get-VMIntegrationService -VM (Get-LabVM) | Where-Object { $_.Name -in $IntegrationServices -and -not $_.Enabled } | ForEach-Object { "integration service '$($_.Name)' is off" }
    )

    if ($problems)
    {
        throw "VM '$Name' is not configured as required: $($problems -join '; ')"
    }
}

Write-Host ""
Write-Host "=====================================" -ForegroundColor Green
Write-Host "VM Configuration Summary" -ForegroundColor Green
Write-Host "=====================================" -ForegroundColor Green

Get-LabVM |
    Select-Object `
        Name,
        State,
        Generation,
        ProcessorCount,
        @{Name = "MemoryStartupGB"; Expression = { $_.MemoryStartup / 1GB } },
        AutomaticStartAction,
        AutomaticStopAction,
        AutomaticCheckpointsEnabled,
        CheckpointType,
        ConfigurationLocation,
        SnapshotFileLocation,
        SmartPagingFilePath |
    Format-List

Get-VMProcessor -VM (Get-LabVM) |
    Select-Object Count, ExposeVirtualizationExtensions |
    Format-List

Get-VMSecurity -VM (Get-LabVM) |
    Select-Object TpmEnabled |
    Format-List

Get-VMHardDiskDrive -VM (Get-LabVM) |
    Get-VHD |
    Select-Object Path,
        VhdType,
        @{Name = "SizeGB"; Expression = { [int]($_.Size / 1GB) } },
        @{Name = "UsedGB"; Expression = { [math]::Round($_.FileSize / 1GB, 1) } } |
    Format-Table -AutoSize

Get-VMIntegrationService -VM (Get-LabVM) |
    Select-Object Name, Enabled |
    Format-Table -AutoSize

Get-VMSnapshot -VM (Get-LabVM) |
    Select-Object Name, CreationTime |
    Format-Table -AutoSize

if ($Start)
{
    $startVm = Get-LabVM

    if ($startVm -and $startVm.State -eq 'Running')
    {
        Write-Host "VM '$Name' is already running." -ForegroundColor Yellow
    }
    elseif ($PSCmdlet.ShouldProcess($Name, "Start VM"))
    {
        Write-Host "Starting VM '$Name'..." -ForegroundColor Cyan
        Start-VM -VM (Get-LabVM)

        if ($applyIso)
        {
            # The installer powers the VM off when done. Detach the ISO so a
            # later disk boot failure can't fall through to it and wipe the disks.
            $deadline = (Get-Date).AddMinutes(30)
            Write-Host "Waiting for the install to finish and power off the VM (up to 30 minutes)..." -ForegroundColor Cyan
            while ((Get-LabVM).State -ne 'Off' -and (Get-Date) -lt $deadline)
            {
                Start-Sleep -Seconds 10
                Write-Host "  $(Get-Date -Format T) VM state: $((Get-LabVM).State)"
            }

            if ((Get-LabVM).State -ne 'Off')
            {
                Get-VMDvdDrive -VM (Get-LabVM) | Set-VMDvdDrive -Path $null
                throw "The install did not finish within 30 minutes. The ISO was detached from '$Name', which may be half installed. Check it, then run this again with -Reinstall."
            }
            else
            {
                Get-VMDvdDrive -VM (Get-LabVM) | ForEach-Object {
                    if ($PSCmdlet.ShouldProcess($Name, "Detach the ISO"))
                    {
                        Set-VMDvdDrive -VMDvdDrive $_ -Path $null
                    }
                }
                $bootDisk = Get-LabDiskDrive $VHDPath
                if ($bootDisk -and $PSCmdlet.ShouldProcess($Name, "Set first boot device to the hard disk"))
                {
                    Set-VMFirmware -VM (Get-LabVM) -FirstBootDevice $bootDisk
                }
                Write-Host "Install finished. ISO detached. Starting VM '$Name' from disk..." -ForegroundColor Green
                Start-VM -VM (Get-LabVM)
            }
        }
    }
}

if ($applyIso -and -not $Start)
{
    Write-Warning "The ISO stays attached to '$Name' (it wipes every disk on boot). After the install, detach it with: Get-VM | Where-Object Name -eq '$($Name -replace "'", "''")' | Get-VMDvdDrive | Set-VMDvdDrive -Path `$null"
}
