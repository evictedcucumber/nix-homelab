#Requires -Version 7.3
<#
.SYNOPSIS
    Run a script elevated, for callers that aren't, such as WSL.

.DESCRIPTION
    Shows a UAC prompt and runs the script in its own window. Its output appears here
    only when the elevated run ends, and this script exits with its exit code.

    The script runs from a temporary copy on the Windows disk, because an elevated
    process may not be able to read a WSL path. The copy is run only if it matches the
    original's hash, in a folder locked to administrators so you cannot redirect the log.

.PARAMETER ScriptPath
    The script to run elevated. All other arguments pass through to it.

.EXAMPLE
    .\run-elevated.ps1 .\interface-forwarding.ps1 Enable -SkipWsl
#>

param(
    [string]$ScriptPath
)

$ErrorActionPreference = 'Stop'

# A single-quoted PowerShell literal. The curly quotes also end one.
function ConvertTo-Literal([string]$Value)
{
    $quotes = "['$([char]0x2018)$([char]0x2019)$([char]0x201A)$([char]0x201B)]"
    "'" + ($Value -replace $quotes, '$0$0') + "'"
}

$workDir = Join-Path $env:TEMP "nix-homelab-$([guid]::NewGuid())"
New-Item -ItemType Directory -Path $workDir | Out-Null

try
{
    $script = Join-Path $workDir (Split-Path -Leaf $ScriptPath)
    $log = Join-Path $workDir 'output.log'

    Copy-Item -LiteralPath $ScriptPath -Destination $script
    $hash = (Get-FileHash -LiteralPath $ScriptPath -Algorithm SHA256).Hash

    $userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value

    # Parameter names pass raw, `-Name:value` keeps its name and quotes the value, all else is quoted.
    $arguments = $args | ForEach-Object {
        if ("$_" -match '\A-[A-Za-z]\w*:?\z') { "$_" }
        elseif ("$_" -match '(?s)\A(-[A-Za-z]\w*:)(.+)\z') { $Matches[1] + (ConvertTo-Literal $Matches[2]) }
        else { ConvertTo-Literal "$_" }
    }

    # Passed on the command line, so only the copied script is read from disk. The open handle
    # stops it being changed between the hash check and the run.
    $runner = @"
`$ErrorActionPreference = 'Stop'
`$script = $(ConvertTo-Literal $script)
`$log = $(ConvertTo-Literal $log)
`$locked = `$false
try
{
    # The open handle pins the folder in place while it is locked. Only then is the log written.
    `$handle = [IO.File]::Open(`$script, 'Open', 'Read', 'Read')
    `$acl = [Security.AccessControl.DirectorySecurity]::new()
    `$acl.SetOwner([Security.Principal.SecurityIdentifier]'S-1-5-32-544')
    `$acl.SetAccessRuleProtection(`$true, `$false)
    foreach (`$rule in @(
        @('S-1-5-18', 'FullControl'),
        @('S-1-5-32-544', 'FullControl'),
        @('$userSid', 'ReadAndExecute, Delete, DeleteSubdirectoriesAndFiles')))
    {
        `$acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            [Security.Principal.SecurityIdentifier]`$rule[0], `$rule[1], 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
    }
    Set-Acl -LiteralPath (Split-Path `$script) -AclObject `$acl
    `$locked = `$true
    Remove-Item -LiteralPath `$log -Force -ErrorAction SilentlyContinue
    `$actual = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(`$handle))
    if (`$actual -ne '$hash') { throw "`$script changed after it was copied." }
    `$global:LASTEXITCODE = 0
    & `$script $arguments *>&1 | Tee-Object -LiteralPath `$log
    # 70 is reserved for the "not locked" case below
    exit (`$global:LASTEXITCODE -eq 70 ? 1 : `$global:LASTEXITCODE)
}
catch
{
    # Exit 70 means nothing could be logged safely, as the folder was not locked.
    if (`$locked) { `$_ | Out-String | Add-Content -LiteralPath `$log; exit 1 }
    exit 70
}
"@

    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($runner))
    $process = Start-Process "$PSHOME\pwsh.exe" -Verb RunAs -PassThru -ArgumentList (
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded
    )

    # ExitCode stays empty unless the handle is read while the process is running
    $null = $process.Handle
    $process.WaitForExit()

    if (Test-Path -LiteralPath $log)
    {
        Get-Content -LiteralPath $log
    }

    if ($process.ExitCode -eq 70)
    {
        Write-Warning 'The elevated runner failed before it could log: it could not open or lock the script copy.'
    }

    exit $process.ExitCode
}
finally
{
    # No -Force: it clears file attributes first, which the locked folder doesn't allow.
    Remove-Item -LiteralPath $workDir -Recurse -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $workDir)
    {
        Write-Warning "Could not remove $workDir."
    }
}
