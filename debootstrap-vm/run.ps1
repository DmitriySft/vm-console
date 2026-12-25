param(
    [Parameter(Mandatory)]
    [string]$VmDir,
    [int]$SshPort = 2222,
    [switch]$Locked
)

$ErrorActionPreference = 'Stop'
if ($SshPort -lt 1024 -or $SshPort -gt 65535) { throw 'SSH port must be between 1024 and 65535.' }
if (-not (Test-Path -LiteralPath "$VmDir/disk.qcow2" -PathType Leaf)) { throw "Missing VM disk in $VmDir" }
$VmDir = (Resolve-Path -LiteralPath $VmDir).Path
if (-not $Locked) {
    & flock -n "$VmDir/.lock" (Get-Command pwsh).Source -NoProfile -File $PSCommandPath `
        -VmDir $VmDir -SshPort $SshPort -Locked
    if ($LASTEXITCODE -ne 0) { throw "VM launch failed or the VM is already in use (exit $LASTEXITCODE)." }
    return
}
$code = if ($env:OVMF_CODE) { $env:OVMF_CODE } else { '/usr/share/OVMF/OVMF_CODE_4M.fd' }
$template = if ($env:OVMF_VARS) { $env:OVMF_VARS } else { '/usr/share/OVMF/OVMF_VARS_4M.fd' }
foreach ($file in @($code, $template)) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing OVMF firmware: $file" }
}
if ($code.Contains(',') -or $VmDir.Contains(',')) { throw 'VM and firmware paths cannot contain commas.' }
$vars = Join-Path $VmDir ".vars-$([guid]::NewGuid()).fd"
try {
    $options = [IO.FileStreamOptions]::new()
    $options.Mode = [IO.FileMode]::CreateNew
    $options.Access = [IO.FileAccess]::Write
    $options.UnixCreateMode = [IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite
    $file = [IO.File]::Open($vars, $options)
    $file.Dispose()
    Copy-Item -LiteralPath $template -Destination $vars -Force
    $useKvm = $false
    try {
        $device = [IO.File]::Open('/dev/kvm', [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite)
        $device.Dispose()
        $useKvm = $true
    } catch [IO.IOException], [UnauthorizedAccessException] {
        Write-Warning 'KVM unavailable; using slower software emulation.'
    }
    $accelerator = if ($useKvm) { 'kvm' } else { 'tcg' }
    $cpu = if ($useKvm) { 'host' } else { 'max' }
    Write-Host "SSH: ssh -p $SshPort vm@127.0.0.1"
    Write-Host 'QEMU: Ctrl+A then X to stop; power off the guest first for a clean snapshot.'
    & qemu-system-x86_64 `
        -machine "q35,accel=$accelerator" -cpu $cpu -m 2048 -smp 2 `
        -drive "if=pflash,format=raw,readonly=on,file=$code" `
        -drive "if=pflash,format=raw,file=$vars" `
        -drive "if=virtio,format=qcow2,discard=unmap,file=$VmDir/disk.qcow2" `
        -nic "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:$SshPort-:22" `
        -nographic -no-reboot
    if ($LASTEXITCODE -ne 0) { throw "QEMU failed with exit code $LASTEXITCODE." }
} finally {
    if (Test-Path -LiteralPath $vars) { Remove-Item -LiteralPath $vars -Force }
}
