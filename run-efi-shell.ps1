# PowerShell script to run QEMU VM without OS and boot into EFI Shell
# Target OS: Linux/Ubuntu

param(
    [string]$Memory = "512M",
    [string]$CpuCount = "1",
    [string]$OvmfPath = "",
    [string]$EfiShellPath = "",
    [int]$Timeout = 0
)

# Check OS
if (-not $IsLinux -and $PSVersionTable.Platform -ne "Unix") {
    Write-Error "This script is designed for Linux/Ubuntu only."
    exit 1
}

# Find QEMU
$qemu = if (Get-Command qemu-system-x86_64 -ErrorAction SilentlyContinue) {
    "qemu-system-x86_64"
} else {
    Write-Error "QEMU not found. Install with: sudo apt install qemu-system-x86"
    exit 1
}

# Find OVMF firmware (prefer serial console builds)
$ovmf = if ($OvmfPath -and (Test-Path $OvmfPath)) {
    $OvmfPath
} else {
    $paths = @(
        "$PSScriptRoot/OVMF.fd",
        "$PSScriptRoot/OVMF_CODE.fd",
        "/usr/share/ovmf/OVMF.fd",
        "/usr/share/qemu/OVMF.fd",
        "/usr/share/OVMF/OVMF_CODE_4M.fd",
        "/usr/share/qemu/edk2-x86_64-code.fd"
    )
    ($paths | Where-Object { Test-Path $_ } | Select-Object -First 1)
}

if ($ovmf) {
    Write-Host "Using OVMF: $ovmf" -ForegroundColor Green
    Write-Host "Note: OVMF will use serial console (text-only mode)" -ForegroundColor Yellow
}

# Find EFI Shell
$efiShell = if ($EfiShellPath -and (Test-Path $EfiShellPath)) {
    $EfiShellPath
} else {
    $paths = @(
        "$PSScriptRoot/Shell.efi",
        "$PSScriptRoot/ShellX64.efi",
        "$PSScriptRoot/edk2-shell-x64.efi",
        "/usr/share/qemu/edk2-shell-x64.efi",
        "/usr/share/OVMF/Shell.efi"
    )
    ($paths | Where-Object { Test-Path $_ } | Select-Object -First 1)
}

# Setup NVRAM
$nvramDir = "/tmp/qemu-efi-nvram"
if (-not (Test-Path $nvramDir)) { New-Item -ItemType Directory -Path $nvramDir | Out-Null }
$nvramFile = "$nvramDir/OVMF_VARS.fd"

if (-not (Test-Path $nvramFile)) {
    $templates = @(
        "$PSScriptRoot/OVMF_VARS.fd",
        "$PSScriptRoot/edk2-x86_64-vars.fd",
        "/usr/share/OVMF/OVMF_VARS_4M.fd",
        "/usr/share/qemu/edk2-x86_64-vars.fd"
    )
    $template = $templates | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($template) {
        Copy-Item $template $nvramFile
    } else {
        Write-Warning "NVRAM template not found. Creating empty file (may not work)."
        # Create minimal empty file (this may not work, but we'll try)
        New-Item -ItemType File -Path $nvramFile -Force | Out-Null
    }
}

# Build QEMU args for text-only EFI
$qemuArgs = @(
    "-machine", "q35,accel=kvm",
    "-cpu", "host",
    "-m", $Memory,
    "-smp", $CpuCount,
    "-nographic",
    "-serial", "stdio",
    "-monitor", "none",
    "-boot", "menu=on",
    "-no-reboot",
    "-no-shutdown"
)

if ($ovmf) {
    $qemuArgs += @("-drive", "file=$ovmf,format=raw,if=pflash,readonly=on")
}

$qemuArgs += @("-drive", "file=$nvramFile,format=raw,if=pflash")

# Setup EFI Shell on virtual FAT disk
if ($efiShell) {
    $fatDir = "/tmp/qemu-efi-fat"
    $bootDir = "$fatDir/EFI/BOOT"
    if (-not (Test-Path $bootDir)) { New-Item -ItemType Directory -Path $bootDir -Force | Out-Null }
    Copy-Item $efiShell "$bootDir/BOOTX64.EFI" -Force
    $qemuArgs += @("-drive", "file=fat:rw:$fatDir,format=raw,if=virtio")
    Write-Host "Using EFI Shell: $efiShell" -ForegroundColor Green
}

Write-Host "`nStarting QEMU VM with EFI..." -ForegroundColor Cyan
Write-Host "Memory: $Memory | CPUs: $CpuCount" -ForegroundColor Gray

if ($Timeout -gt 0) {
    Write-Host "Timeout: ${Timeout}s (interactive mode may be limited)" -ForegroundColor Gray
    Write-Host "Press Ctrl+C to exit early, or wait for timeout after $Timeout seconds.`n" -ForegroundColor Yellow
    
    # Run QEMU with timeout using Linux timeout command
    try {
        & timeout $Timeout $qemu $qemuArgs
        if ($LASTEXITCODE -eq 124) {
            Write-Host "`nTimeout reached (${Timeout}s). QEMU stopped." -ForegroundColor Yellow
        }
    } catch {
        Write-Host "`nError or interrupted: $_" -ForegroundColor Red
    }
} else {
    Write-Host "Interactive mode: No timeout (use Ctrl+C to exit)`n" -ForegroundColor Green
    Write-Host "You can now interact with the EFI menu using keyboard:" -ForegroundColor Yellow
    Write-Host "  - Arrow keys to navigate" -ForegroundColor Gray
    Write-Host "  - Enter to select" -ForegroundColor Gray
    Write-Host "  - ESC to go back" -ForegroundColor Gray
    Write-Host ""
    
    # Run QEMU directly for full interactive mode
    try {
        & $qemu $qemuArgs
    } catch {
        Write-Host "`nError or interrupted: $_" -ForegroundColor Red
    }
}
