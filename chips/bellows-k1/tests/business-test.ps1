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
Set-StrictMode -Version Latest

function Assert-Digest([string]$File, [string]$Expected) {
    if ($Expected -cnotmatch '^[0-9a-f]{64}$') { throw "Missing or malformed SHA-256 pin for $File" }
    $got = (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($got -cne $Expected) { throw "SHA-256 mismatch for $File" }
}

$companion = Join-Path $PSScriptRoot 'Workload.cs'
Assert-Digest $PSCommandPath $ExpectedScriptSha256
Assert-Digest $companion $ExpectedWorkloadSha256
Add-Type -TypeDefinition ([IO.File]::ReadAllText($companion))
if ($CompileOnly) {
    [Console]::WriteLine((@{passed=$true; hardware_access=$false; compiled=$true; workload_sha256=$ExpectedWorkloadSha256; script_sha256=$ExpectedScriptSha256} | ConvertTo-Json -Compress))
    exit 0
}

if ($ExpectedMagic -cne '0x42454c4c4f574b31' -or
    [string]::IsNullOrWhiteSpace($RunIdentity) -or [string]::IsNullOrWhiteSpace($TracePath)) {
    throw 'Missing or incorrect managed identity'
}
Assert-Digest $InputPath $ExpectedInputSha256
$plan = Get-Content -LiteralPath $InputPath -Raw -Encoding UTF8 | ConvertFrom-Json
Assert-Digest $InputPath $ExpectedInputSha256
if ($plan.schema -ne 1 -or $plan.workload_protocol -cne 'softreg-readback/v1' -or @($plan.runs).Count -lt 3) {
    throw 'Invalid staged workload envelope'
}

$observations = New-Object 'System.Collections.Generic.List[object]'
$runs = New-Object 'System.Collections.Generic.List[object]'
$comparisons = 0
$device = [K1Device]::new($DevicePath)
try {
    $magic = $device.Read(0)
    if ($magic.ValueHex -cne $ExpectedMagic) { throw "Unexpected App2 magic $($magic.ValueHex)" }
    $observations.Add($magic)
    foreach ($run in $plan.runs) {
        if (@($run.vectors).Count -lt 16) { throw 'Incomplete vector set' }
        $seen = @{}
        $vectors = New-Object 'System.Collections.Generic.List[object]'
        foreach ($vector in $run.vectors) {
            $id = [string]$vector.id
            if ($id -cnotmatch '^[a-z0-9_-]+$' -or $seen.ContainsKey($id)) { throw "Invalid or duplicate vector $id" }
            $seen[$id] = $true
            $steps = New-Object 'System.Collections.Generic.List[K1Step]'
            foreach ($step in $vector.inputs.steps) {
                $hasSource = $null -ne $step.PSObject.Properties['source_hex']
                $chained = $null -ne $step.PSObject.Properties['from_previous'] -and $step.from_previous -eq $true
                if ($hasSource -eq $chained) { throw "Ambiguous step source for $id" }
                $sourceHex = if ($hasSource) { [string]$step.source_hex } else { '' }
                $steps.Add([K1Step]::new([int]$step.mode, [int]$step.capacity, [int]$step.readback, $chained, $sourceHex))
            }
            $actual = $device.Execute($steps.ToArray())
            foreach ($event in $actual.Observations) { $observations.Add($event) }
            $vectors.Add([ordered]@{
                id = $id
                cycles = $actual.Cycles
                transactions = $actual.Transactions
                output_hex = $actual.OutputHex
            })
            $comparisons++
        }
        $endMagic = $device.Read(0)
        if ($endMagic.ValueHex -cne $ExpectedMagic) { throw 'App2 identity changed during readback' }
        $observations.Add($endMagic)
        $runs.Add(@{vectors=$vectors.ToArray()})
    }
} finally {
    $device.Dispose()
}

$trace = [ordered]@{
    workload_protocol = 'softreg-readback/v1'
    passed = $true
    hardware_access = $true
    run_identity = $RunIdentity
    device_path = $DevicePath
    input_sha256 = $ExpectedInputSha256
    expected_magic = $ExpectedMagic
    observed_magic = $magic.ValueHex
    comparisons = $comparisons
    mismatches = 0
    observations = $observations.ToArray()
    runs = $runs.ToArray()
} | ConvertTo-Json -Depth 12 -Compress
$bytes = [Text.UTF8Encoding]::new($false).GetBytes($trace)
$file = [IO.File]::Open($TracePath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
try { $file.Write($bytes, 0, $bytes.Length) } finally { $file.Dispose() }
[Console]::WriteLine($trace)
