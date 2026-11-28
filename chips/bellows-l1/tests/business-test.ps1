param(
    [switch]$CompileOnly,
    [string]$ExpectedMagic,
    [string]$ExpectedWorkloadSha256,
    [string]$ExpectedScriptSha256,
    [string]$RunIdentity,
    [string]$DevicePath,
    [string]$InputPath,
    [string]$ExpectedInputSha256,
    [string]$TracePath
)

$ErrorActionPreference = 'Stop'
$workload = Join-Path $PSScriptRoot 'Workload.cs'

function Confirm-Hash([string]$Path, [string]$Expected) {
    if ($Expected -cnotmatch '^[0-9a-f]{64}$' -or
        (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $Expected) {
        throw "SHA-256 mismatch: $Path"
    }
}

Confirm-Hash $PSCommandPath $ExpectedScriptSha256
Confirm-Hash $workload $ExpectedWorkloadSha256
Add-Type -TypeDefinition ([IO.File]::ReadAllText($workload)) `
    -ReferencedAssemblies 'System.dll','System.Core.dll','System.Web.Extensions.dll'
if ($CompileOnly) {
    [Console]::Write('{"passed":true,"compile_only":true,"hardware_access":false}')
    exit 0
}

Confirm-Hash $InputPath $ExpectedInputSha256
[BellowsWorkload]::Run($ExpectedMagic, $RunIdentity, $DevicePath, $InputPath, $ExpectedInputSha256, $TracePath)
exit 0
