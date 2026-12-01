#Requires -RunAsAdministrator
#Requires -Version 7.0
<#
.SYNOPSIS
    Creates or updates the NixOS dcyclops (dev) or dev (desktop)
    Hyper-V VM idempotently, or destroys an ephemeral one.

.DESCRIPTION
    Manages Generation 2 Hyper-V VMs running NixOS, selected with -VM. They are
    separate from the Debian VMs in the homelab repo, which have different
    Hyper-V names, switches and subnets. Build the ISO with `just iso <vm> [dir]`.

    Each VM uses an internal virtual switch and subnet (VMs may share one); the
    host holds the .1 address of each subnet as the guest gateway:

      VM        Switch          Host/gateway IP   Subnet
      dcyclops  NixHomelabDev   172.16.1.1        172.16.1.0/24
      dev       NixHomelabDev   172.16.1.1        172.16.1.0/24

    Every subnet uses this lab's own NAT, "NixHomelabNAT", with prefix
    172.16.0.0/16, which this script creates if it is missing. It never changes
    or removes a NAT, and stops if an existing one conflicts with that prefix.
    Microsoft supports only one NAT per host, so it warns if another one exists,
    such as the Debian lab's "HomelabNAT".

    Creating or updating a VM with LimitInternet sets port ACLs on its network adapter that
    deny all traffic except to and from private ranges and outbound to $InternetAllowlist,
    resolving its names again. A VM without it has its ACLs removed and is unrestricted.
    -Destroy and -Rebuild remove them.

      dcyclops  Ephemeral dev VM. Brought up, used, brought down, and rebuilt
                from scratch with -Rebuild (e.g. -VM dcyclops -Rebuild -Start).
      dev       Ephemeral desktop VM for testing services on dcyclops's network.

    dcyclops gets a 512 GB system disk and two 8 TB data disks,
    which the guest mirrors, and dev a 16 GB disk. All are dynamic VHDX, so
    each file on E: only grows with the data the guest writes. Data disks
    missing from an existing VM are added, but an existing system disk is never
    resized, and any other disk attached to the VM stops the script.

    Creates the VM if it does not exist, or reconciles its configuration if it
    already exists. Most settings (vCPU count, nested virtualization, static
    memory, firmware, TPM) can only be changed while the VM is in the Off
    state. If the VM is running the script stops with a clear message; pass
    -Force to have it shut down automatically.

    The install ISO is only attached, and the boot order only changed, until
    the system disk has been installed to (it is still under 1 GB on disk), or
    when -Reinstall or -Rebuild is given. This prevents a re-run from silently
    re-triggering the unattended installer (which would wipe every disk) on an
    already-provisioned VM, yet lets a re-run finish a VM whose first setup
    failed before the install.

    If creating the VM fails, the script removes the VM and VHDX it created in
    that run (never anything that existed before), so the command can be
    retried.

    The ISO boots into the installer with no keypress and wipes every disk, so
    it must not stay attached. With -Start, the script waits for the installer
    to power the VM off (up to 30 minutes), detaches the ISO, puts the hard disk
    first in the boot order and starts the VM again. If the install does not
    finish, the ISO stays attached and the script warns. Without -Start the ISO
    stays attached until you detach it by hand after the install.

    -Rebuild (Ephemeral VMs only) turns the VM off, removes it together with
    its checkpoints and its VHD directory, then creates it again from scratch
    with the ISO attached and a fresh "pre-os-install" checkpoint. It is
    refused for VMs with Ephemeral = $false; use -Reinstall there.

    -Destroy (Ephemeral VMs only) does the same removal and stops there. It
    leaves the switch and NAT, which other VMs share.

    -Compact shuts the VM down, compacts each attached VHDX so it gives back
    the space the guest has trimmed, and starts the VM again if it was running.

.PARAMETER VM
    Which VM to manage: dcyclops (ephemeral dev VM) or dev
    (ephemeral desktop VM). Per-VM name and sizing live in the
    Desired Configuration section.

.PARAMETER IsoPath
    Path to the autoinstall ISO to mount in the VM's DVD drive. Required unless
    -Destroy or -Compact is given.

.PARAMETER Force
    Shut the VM down if it is running so offline-only settings can be applied.
    The guest is shut down cleanly; the VM is only powered off if that takes
    longer than 5 minutes.

.PARAMETER Reinstall
    Re-attach the ISO and set the DVD as first boot device even on an existing
    VM. WARNING: on next boot this re-runs the unattended installer.

.PARAMETER Rebuild
    Destroy and recreate the VM from scratch: stop it, remove the VM, delete
    its VHD directory (including checkpoint files), then run the normal create
    path. Only allowed for dcyclops and dev. WARNING: all VM data is
    lost.

.PARAMETER Destroy
    Turn the VM off, remove it, and delete its folder including every VHD and
    checkpoint file. Only allowed for dcyclops and dev. WARNING: all VM data is
    lost.

.PARAMETER Compact
    Shut the VM down (never powering it off), compact its attached disks, and
    start it again if this run stopped it. Cannot be combined with -Destroy,
    -Rebuild or -Reinstall. Run fstrim in the guest first, or there is little to reclaim.
    A checkpoint's parent disks are left alone, since changing one breaks the
    chain.

.PARAMETER Allowlist
    Resolve the internet allowlist again and reapply the port ACLs of an existing
    VM that has an internet limit. Nothing else is changed and the VM may keep
    running. Cannot be combined with -Destroy, -Compact, -Rebuild or -Reinstall.
    Needs no -IsoPath.

.PARAMETER Start
    Start the VM after it has been configured, if it is not already running.
    After an install, also waits for it, detaches the ISO and restarts the VM.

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

.NOTES
    Run in an elevated PowerShell 7 session (Administrator).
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

if ($Allowlist)
{
    $ignored = 'Start', 'Force', 'IsoPath' | Where-Object { $PSBoundParameters.ContainsKey($_) }
    if ($ignored)
    {
        throw "-Allowlist only refreshes the port ACLs and cannot be combined with -$($ignored -join ', -')."
    }
}

# ---------------------------------------------------------------------
# Desired Configuration
# ---------------------------------------------------------------------

# Per-VM settings. Ephemeral VMs may be destroyed and recreated with -Rebuild.
$VMConfigs = @{
    dcyclops = @{
        Name          = "[nix] dcyclops.homelab.zezura.cc"
        MemoryStartup = 8GB
        CPUCount      = 2
        VHDSize       = 512GB
        DataVHDSize   = 8TB
        DataVHDCount  = 2
        Ephemeral     = $true
        LimitInternet = $true
        SwitchName    = "NixHomelabDev"
        HostIPAddress = "172.16.1.1"
        Subnet        = "172.16.1.0/24"
    }
    dev = @{
        Name          = "[nix] dev"
        MemoryStartup = 4GB
        CPUCount      = 2
        VHDSize       = 16GB
        Ephemeral     = $true
        LimitInternet = $false
        SwitchName    = "NixHomelabDev"
        HostIPAddress = "172.16.1.1"
        Subnet        = "172.16.1.0/24"
    }
}

$VMConfig = $VMConfigs[$VM]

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

function Get-LabDiskDrive([string]$BaseVhdPath)
{
    Get-VMHardDiskDrive -VM (Get-LabVM) -ErrorAction SilentlyContinue |
        Where-Object { (Get-BaseVhdPath $_.Path) -eq $BaseVhdPath } |
        Select-Object -First 1
}

$Ephemeral = $VMConfig.Ephemeral

$MemoryStartup = $VMConfig.MemoryStartup
$CPUCount = $VMConfig.CPUCount

$SwitchName = $VMConfig.SwitchName
$HostIPAddress = $VMConfig.HostIPAddress
$Subnet = $VMConfig.Subnet
$PrefixLength = [int]($Subnet -split "/")[1]

# Every switch shares this lab's own NAT. Its 172.16.0.0/16 prefix contains
# each VM's /24 subnet.
$NatName = "NixHomelabNAT"
$NatPrefix = "172.16.0.0/16"
$LabAdapterAliases = @("vEthernet (NixHomelabDev)")

# The VM's port ACLs allow these and deny everything else, in both directions.
$PrivateRanges = @("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")

# Outbound only, with return traffic. Names resolve through Cloudflare, as the guest's do,
# each time the script runs. Let's Encrypt publishes no addresses, so a rerun picks up new ones.
$InternetAllowlist = @(
    # DNS over TLS, as in modules/nixos/dns-upstreams.nix
    @{ Remote = "1.1.1.1", "1.0.0.1", "9.9.9.9", "149.112.112.112"; Protocol = "TCP"; Port = 853 }
    # NTS key exchange, then NTP
    @{ Remote = "time.cloudflare.com"; Protocol = "TCP"; Port = 4460 }
    @{ Remote = "time.cloudflare.com"; Protocol = "UDP"; Port = 123 }
    # The DNS-01 challenge records, then the certificate
    @{ Remote = "api.cloudflare.com"; Protocol = "TCP"; Port = 443 }
    @{ Remote = "acme-v02.api.letsencrypt.org", "acme-staging-v02.api.letsencrypt.org"; Protocol = "TCP"; Port = 443 }
)
$AllowlistResolver = "1.1.1.1"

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

# ---------------------------------------------------------------------
# Internet Allowlist
# ---------------------------------------------------------------------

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
        throw "Setting the port ACLs of '$Name' failed ($failure). The port now denies all traffic; run this again before relying on the VM."
    }
}

# ---------------------------------------------------------------------
# Removal  (ephemeral VMs only)
# ---------------------------------------------------------------------

function Remove-LabVM
{
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    $existingVm = Get-LabVM

    if ($existingVm)
    {
        if ($PSCmdlet.ShouldProcess($Name, "Turn off and remove VM"))
        {
            if ($existingVm.State -ne 'Off')
            {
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

    # Delete leftover storage (VHD, .avhdx checkpoint files). Never touch
    # anything outside $VMPath.
    $vmPathFull = [System.IO.Path]::GetFullPath($VMPath).TrimEnd('\', '/')

    if ([string]::IsNullOrWhiteSpace($Name) -or -not $VMRoot.StartsWith($vmPathFull + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase))
    {
        throw "Refusing to delete '$VMRoot': it is not inside '$vmPathFull'."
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

function Stop-LabVMGracefully
{
    param([switch]$TurnOffOnTimeout)

    # A graceful shutdown lets the guest flush its filesystems. Stop-VM can block
    # indefinitely, so run it as a job and poll the state against a deadline.
    Write-Host "Shutting down VM '$Name' (up to 5 minutes)..." -ForegroundColor Cyan
    $stopJob = Stop-VM -VM (Get-LabVM) -Force -Confirm:$false -AsJob
    $deadline = (Get-Date).AddMinutes(5)
    while ((Get-LabVM).State -ne 'Off' -and (Get-Date) -lt $deadline)
    {
        Start-Sleep -Seconds 5
    }

    Stop-Job $stopJob -ErrorAction SilentlyContinue
    Remove-Job $stopJob -Force -ErrorAction SilentlyContinue

    if ((Get-LabVM).State -ne 'Off')
    {
        if (-not $TurnOffOnTimeout)
        {
            throw "VM '$Name' did not shut down within 5 minutes. It was left as is."
        }

        Write-Warning "VM '$Name' did not shut down within 5 minutes. Powering it off."
        Stop-VM -VM (Get-LabVM) -TurnOff -Force -Confirm:$false
    }
}

if (($Rebuild -or $Destroy) -and -not $Ephemeral)
{
    throw "-Rebuild and -Destroy are refused for permanent VM '$VM'. Use -Reinstall to re-arm the installer instead."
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

# ---------------------------------------------------------------------
# Prerequisites
# ---------------------------------------------------------------------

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

# Resolve the ISO to an absolute path up front: Hyper-V cmdlets and the VMMS
# service do not share this process's working directory, and $dvd.Path
# comparisons later assume an absolute path.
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

    # Windows picks the WSL and Default Switch subnets itself, from this same private range.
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

# ---------------------------------------------------------------------
# Network Switch Setup
# ---------------------------------------------------------------------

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
    else
    {
        Write-Host "Virtual switch '$SwitchName' already exists." -ForegroundColor Yellow
    }

    $adapterAlias = "vEthernet ($SwitchName)"

    # Wait for adapter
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

# ---------------------------------------------------------------------
# Rebuild: tear down so the create path starts fresh
# ---------------------------------------------------------------------

# Resolved before anything is removed, so a failed lookup cannot leave a rebuilt VM without ACLs.
if ($VMConfig.LimitInternet)
{
    $allowedEndpoints = Resolve-LabInternetAllowlist
}

if ($Rebuild)
{
    Remove-LabVM
}

# ---------------------------------------------------------------------
# Directory Setup
# ---------------------------------------------------------------------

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

# ---------------------------------------------------------------------
# VM Creation / Existence Check
# ---------------------------------------------------------------------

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

# Verify VM exists before proceeding with configuration (e.g. if skipped in WhatIf mode)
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

# ---------------------------------------------------------------------
# Power State Guard
# ---------------------------------------------------------------------
# Almost every Set-* below requires the VM to be Off. Fail fast (or stop the
# VM with -Force) rather than erroring halfway through reconciliation.

if ($targetVm.State -ne 'Off')
{
    # -Rebuild always yields a new VM, so no -Force is needed (this branch is
    # only reachable under -WhatIf, where the old VM was not really removed).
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

# ---------------------------------------------------------------------
# Disks  (dynamic VHDX: they only take the space the guest has written)
# ---------------------------------------------------------------------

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
            if (-not (Test-Path -LiteralPath $dataVhdPath))
            {
                Write-Host "Creating $DataVHDSizeGB GB Dynamic data VHD..." -ForegroundColor Cyan
                New-VHD -Path $dataVhdPath -SizeBytes $DataVHDSize -Dynamic | Out-Null
            }

            Add-VMHardDiskDrive -VM (Get-LabVM) -ControllerType SCSI -Path $dataVhdPath

            if (-not ($vmIsNew -or $Rebuild -or $Reinstall))
            {
                Write-Host "Data disk added to an installed VM. It stays blank until the VM is reinstalled." -ForegroundColor Yellow
            }
        }
    }
}

# ---------------------------------------------------------------------
# Memory
# ---------------------------------------------------------------------

if ($PSCmdlet.ShouldProcess($Name, "Configure Memory ($($MemoryStartup / 1GB) GB Static)"))
{
    Set-VMMemory `
        -VM (Get-LabVM) `
        -DynamicMemoryEnabled $false `
        -StartupBytes $MemoryStartup
}

# ---------------------------------------------------------------------
# CPU & Nested Virtualization
# ---------------------------------------------------------------------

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

# ---------------------------------------------------------------------
# VM Settings & Checkpoints
# ---------------------------------------------------------------------

if ($PSCmdlet.ShouldProcess($Name, "Configure VM options & disable automatic checkpoints"))
{
    Set-VM `
        -VM (Get-LabVM) `
        -AutomaticCheckpointsEnabled $false `
        -AutomaticStartAction StartIfRunning `
        -AutomaticStopAction ShutDown `
        -CheckpointType Standard
}

# ---------------------------------------------------------------------
# Guest Integration Services
# ---------------------------------------------------------------------

$disabledServices = Get-VMIntegrationService -VM (Get-LabVM) -ErrorAction SilentlyContinue | Where-Object { -not $_.Enabled }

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

# ---------------------------------------------------------------------
# DVD / ISO & Boot Order  (blank system disk, -Rebuild or -Reinstall)
# ---------------------------------------------------------------------

# Not decided by the checkpoint: it can be deleted, and attaching the ISO to an installed
# VM would wipe it. A fresh VHDX or .avhdx is a few MB; an installed system is GBs.
$checkpointName = "pre-os-install"
$systemDrive = Get-LabDiskDrive $VHDPath
$systemDiskBlank = $systemDrive -and (Get-VHD -Path $systemDrive.Path).FileSize -lt 1GB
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

    # The ISO boots straight into the unattended installer, which wipes every
    # disk. A blank disk (new VM or -Rebuild) is put first: it fails to boot
    # and falls through to the DVD. -Reinstall must boot the DVD over an
    # existing OS, so it goes first there. Either way the ISO is detached and
    # the disk put first once the install has powered the VM off (see Start VM).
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

# ---------------------------------------------------------------------
# Secure Boot (Always Disabled)
# ---------------------------------------------------------------------

if ($PSCmdlet.ShouldProcess($Name, "Disable Secure Boot"))
{
    Set-VMFirmware `
        -VM (Get-LabVM) `
        -EnableSecureBoot Off
}

# ---------------------------------------------------------------------
# Virtual TPM
# ---------------------------------------------------------------------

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

# ---------------------------------------------------------------------
# Ensure Correct Switch
# ---------------------------------------------------------------------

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

# ---------------------------------------------------------------------
# Internet Allowlist
# ---------------------------------------------------------------------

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
        # The VM may have been created while it was still limited.
        Get-VMNetworkAdapterExtendedAcl -VMNetworkAdapter $labAdapter | Remove-VMNetworkAdapterExtendedAcl
    }
}

# ---------------------------------------------------------------------
# Pre-OS Install Checkpoint  (same cases as the ISO)
# ---------------------------------------------------------------------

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

# ---------------------------------------------------------------------
# Verify Required Features
# ---------------------------------------------------------------------

if (-not $WhatIfPreference)
{
    $problems = @(
        if (-not (Get-VMProcessor -VM (Get-LabVM)).ExposeVirtualizationExtensions) { "nested virtualization is off" }
        Get-VMIntegrationService -VM (Get-LabVM) | Where-Object { -not $_.Enabled } | ForEach-Object { "integration service '$($_.Name)' is off" }
    )

    if ($problems)
    {
        throw "VM '$Name' is not configured as required: $($problems -join '; ')"
    }
}

# ---------------------------------------------------------------------
# Summary Output
# ---------------------------------------------------------------------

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

# ---------------------------------------------------------------------
# Start VM
# ---------------------------------------------------------------------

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
