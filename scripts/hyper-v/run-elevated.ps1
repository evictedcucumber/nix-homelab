<#
.SYNOPSIS
    Run a script from this folder elevated, for callers that aren't, such as WSL.

.DESCRIPTION
    Shows a UAC prompt, runs the script in its own window, then prints its output
    here and exits non-zero if it failed.

    The script runs from a temporary copy on the Windows disk, which is deleted
    afterwards, because an elevated process may not be able to read a WSL path.
    The elevated process only runs the copy if it still has the original's hash.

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

    $arguments = $args | ForEach-Object {
        if ("$_" -match '^-[A-Za-z]\w*:?$') { "$_" } else { ConvertTo-Literal "$_" }
    }

    # Passed on the command line, so only the copied script is read from disk. The open handle
    # stops it being changed between the hash check and the run.
    $runner = @"
`$ErrorActionPreference = 'Stop'
`$script = $(ConvertTo-Literal $script)
`$log = $(ConvertTo-Literal $log)
try
{
    `$handle = [IO.File]::Open(`$script, 'Open', 'Read', 'Read')
    `$actual = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash(`$handle)) -replace '-'
    if (`$actual -ne '$hash') { throw "`$script changed after it was copied." }
    & `$script $arguments *>&1 | Tee-Object -LiteralPath `$log
}
catch
{
    `$_ | Out-String | Add-Content -LiteralPath `$log
    exit 1
}
"@

    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($runner))
    $process = Start-Process "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Verb RunAs -PassThru -ArgumentList (
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded
    )

    # ExitCode stays empty unless the handle is read while the process is running
    $null = $process.Handle
    $process.WaitForExit()

    if (Test-Path -LiteralPath $log)
    {
        Get-Content -LiteralPath $log
    }

    exit $process.ExitCode
}
finally
{
    Remove-Item -LiteralPath $workDir -Recurse -Force
}
