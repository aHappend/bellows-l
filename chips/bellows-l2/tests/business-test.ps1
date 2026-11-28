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
$encoding = [Text.UTF8Encoding]::new($false, $true)
[Console]::OutputEncoding = $encoding

function Read-BoundSource([string]$Path, [string]$Expected) {
    if ($Expected -cnotmatch '^[0-9a-f]{64}$') { throw "Invalid source SHA-256 for $Path" }
    $bytes = [IO.File]::ReadAllBytes($Path)
    $algorithm = [Security.Cryptography.SHA256]::Create()
    try { $hash = [BitConverter]::ToString($algorithm.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant() }
    finally { $algorithm.Dispose() }
    if ($hash -cne $Expected) { throw "Source SHA-256 mismatch for $Path" }
    return $encoding.GetString($bytes)
}

$null = Read-BoundSource $PSCommandPath $ExpectedScriptSha256
$source = Read-BoundSource (Join-Path $PSScriptRoot 'Workload.cs') $ExpectedWorkloadSha256
Add-Type -Language CSharp -TypeDefinition $source -ReferencedAssemblies @('System.dll', 'System.Core.dll', 'System.Web.Extensions.dll')
if ($CompileOnly) {
    [Console]::Write('{"passed":true,"compile_only":true,"hardware_access":false}')
    exit 0
}

$result = [BellowsWorkload]::Run($ExpectedMagic, $RunIdentity, $DevicePath, $InputPath, $ExpectedInputSha256)
$stream = [IO.File]::Open($TracePath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
try {
    $bytes = $encoding.GetBytes($result)
    $stream.Write($bytes, 0, $bytes.Length)
    $stream.Flush($true)
} finally {
    $stream.Dispose()
}
[Console]::Write($result)
exit 0
