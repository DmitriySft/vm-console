$ErrorActionPreference = 'Stop'
$directory = Join-Path ([IO.Path]::GetTempPath()) "debootstrap-vm-test-$([guid]::NewGuid())"
try {
    $null = New-Item -ItemType Directory -Path $directory
    & qemu-img create -f qcow2 "$directory/disk.qcow2" 8M
    if ($LASTEXITCODE -ne 0) { throw 'Failed to create test disk.' }
    & qemu-io -f qcow2 -c 'write -P 0x11 0 512' "$directory/disk.qcow2"
    if ($LASTEXITCODE -ne 0) { throw 'Failed to write test disk.' }
    & "$PSScriptRoot/snapshot.ps1" -VmDir $directory -Action create -Name checkpoint
    & qemu-io -f qcow2 -c 'write -P 0x22 0 512' "$directory/disk.qcow2"
    if ($LASTEXITCODE -ne 0) { throw 'Failed to modify test disk.' }
    & "$PSScriptRoot/snapshot.ps1" -VmDir $directory -Action restore -Name checkpoint
    & qemu-io -f qcow2 -c 'read -P 0x11 0 512' "$directory/disk.qcow2"
    if ($LASTEXITCODE -ne 0) { throw 'Snapshot did not restore the original data.' }
    & "$PSScriptRoot/snapshot.ps1" -VmDir $directory -Action delete -Name checkpoint

    $failed = $false
    try { & "$PSScriptRoot/snapshot.ps1" -VmDir $directory -Action create -Name '../bad' } catch { $failed = $true }
    if (-not $failed) { throw 'Invalid snapshot name was accepted.' }
    $lock = [Diagnostics.Process]::Start('flock', @('-n', "$directory/.lock", 'sleep', '30'))
    try {
        Start-Sleep -Seconds 1
        $blocked = $false
        try { & "$PSScriptRoot/snapshot.ps1" -VmDir $directory -Action create -Name blocked } catch { $blocked = $true }
        if (-not $blocked) { throw 'A snapshot was created while the VM lock was held.' }
    } finally {
        if (-not $lock.HasExited) { $lock.Kill($true); $lock.WaitForExit() }
        $lock.Dispose()
    }
    Write-Host 'Snapshot checks passed.'
} finally {
    if (Test-Path -LiteralPath $directory) { Remove-Item -LiteralPath $directory -Recurse -Force }
}
