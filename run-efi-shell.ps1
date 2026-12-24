# Run an isolated, temporary EFI Shell VM on the local QEMU console.
param(
    [string]$Memory = "512M",
    [int]$CpuCount = 1,
    [string]$OvmfPath = "",
    [string]$NvramTemplate = "",
    [string]$EfiShellPath = "",
    [string]$ConsoleLog = "",
    [ValidateSet('auto', 'kvm', 'tcg')]
    [string]$Acceleration = 'auto',
    [int]$Timeout = 0
)

$ErrorActionPreference = 'Stop'
if (-not $IsLinux) { throw "This script requires Linux." }
if (-not (Get-Command qemu-system-x86_64 -ErrorAction SilentlyContinue)) { throw "Install qemu-system-x86." }
if ($Memory -notmatch '^[1-9]\d*[MG]$' -or $CpuCount -lt 1 -or $Timeout -lt 0) { throw "Invalid memory, CPU count or timeout." }
$canUseKvm = $false
try {
    $device = [IO.File]::Open('/dev/kvm', [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite)
    $device.Dispose()
    $canUseKvm = $true
} catch [System.IO.IOException], [System.UnauthorizedAccessException] {
    Write-Verbose "KVM device unavailable: $_"
}
if ($Acceleration -eq 'kvm' -and -not $canUseKvm) { throw "KVM is unavailable or inaccessible." }
$useKvm = $Acceleration -ne 'tcg' -and $canUseKvm
if (-not $useKvm) { Write-Warning 'Using software emulation (TCG); the VM may be slower.' }
$machine = if ($useKvm) { 'q35,accel=kvm' } else { 'q35,accel=tcg' }
$cpu = if ($useKvm) { 'host' } else { 'max' }

if (-not $OvmfPath) {
    $OvmfPath = @('/usr/share/OVMF/OVMF_CODE_4M.fd', '/usr/share/edk2/x64/OVMF_CODE.fd') |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}
if (-not $NvramTemplate -and $OvmfPath -eq '/usr/share/OVMF/OVMF_CODE_4M.fd') {
    $NvramTemplate = '/usr/share/OVMF/OVMF_VARS_4M.fd'
}
if (-not $EfiShellPath) {
    $EfiShellPath = @('/usr/share/efi-shell-x64/shellx64.efi', "$PSScriptRoot/Shell.efi", '/usr/share/qemu/edk2-shell-x64.efi') |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}
foreach ($file in @($OvmfPath, $NvramTemplate, $EfiShellPath)) {
    if (-not $file -or -not (Test-Path -LiteralPath $file -PathType Leaf)) {
        throw "EFI firmware, a matching NVRAM template and an EFI Shell are required. Specify -OvmfPath, -NvramTemplate and -EfiShellPath as needed."
    }
    if ($file.Contains(',')) { throw "EFI file paths must not contain commas: $file" }
}
if ($ConsoleLog -and ($ConsoleLog.Contains(',') -or (Test-Path -LiteralPath $ConsoleLog))) {
    throw "ConsoleLog must be a new path without commas."
}

$workDir = Join-Path ([System.IO.Path]::GetTempPath()) "vm-console-$([guid]::NewGuid())"
$createdWorkDir = $false
try {
    & /usr/bin/mkdir -m 700 -- $workDir
    if ($LASTEXITCODE -ne 0) { throw "Could not create temporary VM directory." }
    $createdWorkDir = $true
    $null = New-Item -ItemType Directory -Path "$workDir/fat/EFI/BOOT" -Force
    Copy-Item -LiteralPath $NvramTemplate -Destination "$workDir/vars.fd"
    Copy-Item -LiteralPath $EfiShellPath -Destination "$workDir/fat/EFI/BOOT/BOOTX64.EFI"
    $serial = if ($ConsoleLog) {
        $options = [IO.FileStreamOptions]::new()
        $options.Mode = [IO.FileMode]::CreateNew
        $options.Access = [IO.FileAccess]::Write
        $options.UnixCreateMode = [IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite
        $log = [IO.File]::Open($ConsoleLog, $options)
        $log.Dispose()
        @('-chardev', "stdio,id=console,logfile=$ConsoleLog,logappend=off", '-serial', 'chardev:console')
    } else { @('-serial', 'stdio') }
    $qemuArgs = @(
        '-machine', $machine, '-cpu', $cpu, '-m', $Memory, '-smp', "$CpuCount",
        '-nographic', '-monitor', 'none', '-no-reboot',
        '-drive', "file=$OvmfPath,format=raw,if=pflash,readonly=on",
        '-drive', "file=$workDir/vars.fd,format=raw,if=pflash",
        '-drive', "file=fat:rw:$workDir/fat,format=raw,if=virtio"
    ) + $serial
    Write-Host "Starting EFI Shell. Press Ctrl+C to stop QEMU."
    if ($ConsoleLog) { Write-Warning "Console output may contain sensitive data: $ConsoleLog" }
    if ($Timeout -gt 0) {
        & timeout $Timeout qemu-system-x86_64 @qemuArgs
        $code = $LASTEXITCODE
        if ($code -eq 124) { Write-Host "Timeout reached."; exit 0 }
    } else {
        & qemu-system-x86_64 @qemuArgs
        $code = $LASTEXITCODE
    }
    if ($code -ne 0) { throw "QEMU failed with exit code $code." }
} finally {
    if ($createdWorkDir -and (Test-Path -LiteralPath $workDir)) { Remove-Item -LiteralPath $workDir -Recurse -Force }
}
