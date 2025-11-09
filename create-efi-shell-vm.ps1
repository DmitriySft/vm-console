# PowerShell script to create a libvirt VM that boots into EFI Shell
# Target OS: Linux/Ubuntu

param(
    [string]$VmName = "efi-shell-vm",
    [string]$Memory = "512M",
    [int]$CpuCount = 1,
    [string]$OvmfPath = "",
    [string]$EfiShellPath = "",
    [string]$StorageDir = "/tmp/libvirt-efi-shell-vms",
    [switch]$Force
)

# Check OS
if (-not $IsLinux -and $PSVersionTable.Platform -ne "Unix") {
    Write-Error "This script is designed for Linux/Ubuntu only."
    exit 1
}

# Check virsh
if (-not (Get-Command virsh -ErrorAction SilentlyContinue)) {
    Write-Error "virsh not found. Install with: sudo apt install libvirt-clients"
    exit 1
}

# Check if VM already exists
$existingVm = virsh list --all --name | Where-Object { $_ -eq $VmName }
if ($existingVm -and -not $Force) {
    Write-Error "VM '$VmName' already exists. Use -Force to overwrite, or choose a different name."
    exit 1
}

# Find OVMF firmware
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

if (-not $ovmf) {
    Write-Error "OVMF firmware not found. Please specify -OvmfPath or install OVMF package."
    exit 1
}
Write-Host "Using OVMF: $ovmf" -ForegroundColor Green

# Find EFI Shell (optional)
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

if ($efiShell) {
    Write-Host "Using EFI Shell: $efiShell" -ForegroundColor Green
} else {
    Write-Warning "EFI Shell not found. VM will boot to EFI menu only (no EFI Shell)."
    Write-Warning "To add EFI Shell later, specify -EfiShellPath or place Shell.efi in script directory."
}

# Find NVRAM template
$nvramTemplate = $null
$nvramTemplates = @(
    "$PSScriptRoot/OVMF_VARS.fd",
    "$PSScriptRoot/edk2-x86_64-vars.fd",
    "/usr/share/OVMF/OVMF_VARS_4M.fd",
    "/usr/share/qemu/edk2-x86_64-vars.fd"
)
$nvramTemplate = $nvramTemplates | Where-Object { Test-Path $_ } | Select-Object -First 1

if (-not $nvramTemplate) {
    Write-Warning "NVRAM template not found. VM may not work correctly."
}

# Create storage directory
if (-not (Test-Path $StorageDir)) {
    New-Item -ItemType Directory -Path $StorageDir -Force | Out-Null
    # Make directory accessible to libvirt-qemu
    & chmod 755 $StorageDir 2>&1 | Out-Null
    Write-Host "Created storage directory: $StorageDir" -ForegroundColor Gray
}

# VM-specific directories
$vmStorageDir = "$StorageDir/$VmName"
$nvramFile = "$vmStorageDir/OVMF_VARS.fd"
$fatDir = "$vmStorageDir/fat"
$bootDir = "$fatDir/EFI/BOOT"

# Remove existing VM if Force is specified
if ($existingVm -and $Force) {
    Write-Host "Removing existing VM: $VmName" -ForegroundColor Yellow
    virsh destroy $VmName 2>$null
    virsh undefine $VmName 2>$null
    if (Test-Path $vmStorageDir) {
        Remove-Item -Recurse -Force $vmStorageDir
    }
}

# Create VM storage directory
if (-not (Test-Path $vmStorageDir)) {
    New-Item -ItemType Directory -Path $vmStorageDir -Force | Out-Null
    # Make directory accessible to libvirt-qemu
    & chmod 755 $vmStorageDir 2>&1 | Out-Null
}

# Setup NVRAM
if ($nvramTemplate) {
    Copy-Item $nvramTemplate $nvramFile -Force
    Write-Host "Created NVRAM file: $nvramFile" -ForegroundColor Gray
} else {
    # Create empty file (may not work, but we'll try)
    New-Item -ItemType File -Path $nvramFile -Force | Out-Null
    Write-Warning "Created empty NVRAM file (may not work correctly)"
}

# Setup EFI Shell on virtual FAT disk (if available)
if ($efiShell) {
    if (-not (Test-Path $bootDir)) {
        New-Item -ItemType Directory -Path $bootDir -Force | Out-Null
    }
    Copy-Item $efiShell "$bootDir/BOOTX64.EFI" -Force
    Write-Host "Created FAT disk with EFI Shell: $fatDir" -ForegroundColor Gray
} else {
    Write-Host "Skipping FAT disk setup (no EFI Shell available)" -ForegroundColor Gray
}

# Create FAT disk image using mkfs.vfat or genisoimage (only if EFI Shell is available)
$fatImage = $null
if ($efiShell -and (Get-Command mkfs.vfat -ErrorAction SilentlyContinue)) {
    $fatImage = "$vmStorageDir/fat.img"
    # Create a 10MB FAT32 image
    & dd if=/dev/zero of=$fatImage bs=1M count=10 2>&1 | Out-Null
    & mkfs.vfat -F 32 $fatImage | Out-Null
    
    # Mount and copy files (requires root or proper permissions)
    $mntPoint = "$vmStorageDir/mnt"
    if (-not (Test-Path $mntPoint)) {
        New-Item -ItemType Directory -Path $mntPoint -Force | Out-Null
    }
    
    # Try to mount (may require sudo)
    $mounted = $false
    try {
        & sudo mount -o loop $fatImage $mntPoint 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $mounted = $true
            Copy-Item -Recurse $fatDir/* $mntPoint/ -Force
            & sudo umount $mntPoint 2>&1 | Out-Null
            Write-Host "Created FAT disk image: $fatImage" -ForegroundColor Green
        }
    } catch {
        Write-Warning "Could not mount FAT image. Will use virtio-fs or direct directory access."
    }
    
    if (-not $mounted) {
        # Alternative: use virtio-fs or create a simpler approach
        # For now, we'll use the directory directly with virtio-fs
        Remove-Item $fatImage -ErrorAction SilentlyContinue
        $fatImage = $null
    }
} else {
    Write-Warning "mkfs.vfat not found. Will use virtio-fs for FAT disk."
    $fatImage = $null
}

# Generate libvirt XML
$memoryKiB = switch -Regex ($Memory) {
    "^(\d+)M$" { [int]$matches[1] * 1024 }
    "^(\d+)G$" { [int]$matches[1] * 1024 * 1024 }
    default { 512 * 1024 }
}

# Build disk/filesystem section (only if EFI Shell is available)
$diskSection = ""
if ($efiShell) {
    if ($fatImage) {
        $diskSection = "    <disk type='file' device='disk'>
      <driver name='qemu' type='raw'/>
      <source file='$fatImage'/>
      <target dev='vda' bus='virtio'/>
      <address type='pci' domain='0x0000' bus='0x04' slot='0x00' function='0x0'/>
    </disk>"
    } else {
        $diskSection = "    <filesystem type='mount' accessmode='passthrough'>
      <source dir='$fatDir'/>
      <target dir='efi'/>
      <address type='pci' domain='0x0000' bus='0x05' slot='0x00' function='0x0'/>
    </filesystem>"
    }
}

$uuid = New-Guid
$xml = @"
<domain type='kvm'>
  <name>$VmName</name>
  <uuid>$uuid</uuid>
  <memory unit='KiB'>$memoryKiB</memory>
  <currentMemory unit='KiB'>$memoryKiB</currentMemory>
  <vcpu placement='static'>$CpuCount</vcpu>
  <os>
    <type arch='x86_64' machine='q35'>hvm</type>
    <loader readonly='yes' type='pflash'>$ovmf</loader>
    <nvram>$nvramFile</nvram>
    <boot dev='hd'/>
    <bootmenu enable='yes'/>
  </os>
  <features>
    <acpi/>
    <apic/>
  </features>
  <cpu mode='host-passthrough' check='none'/>
  <clock offset='utc'/>
  <on_poweroff>destroy</on_poweroff>
  <on_reboot>destroy</on_reboot>
  <on_crash>destroy</on_crash>
  <devices>
    <emulator>/usr/bin/qemu-system-x86_64</emulator>
    <console type='pty'>
      <target type='serial' port='0'/>
    </console>
    <serial type='pty'>
      <target type='isa-serial' port='0'>
        <model name='isa-serial'/>
      </target>
    </serial>
    <input type='keyboard' bus='usb'/>
    <input type='mouse' bus='usb'/>
$diskSection
  </devices>
</domain>
"@

# Save XML to file
$xmlFile = "$vmStorageDir/domain.xml"
$xml | Out-File -FilePath $xmlFile -Encoding utf8 -NoNewline
Write-Host "Generated domain XML: $xmlFile" -ForegroundColor Gray

# Define VM
Write-Host "`nDefining VM: $VmName" -ForegroundColor Cyan
$defineOutput = virsh define $xmlFile 2>&1
if ($LASTEXITCODE -eq 0) {
    Write-Host "VM '$VmName' created successfully!" -ForegroundColor Green
    Write-Host "`nVM Configuration:" -ForegroundColor Cyan
    Write-Host "  Name: $VmName" -ForegroundColor Gray
    Write-Host "  Memory: $Memory" -ForegroundColor Gray
    Write-Host "  CPUs: $CpuCount" -ForegroundColor Gray
    Write-Host "  OVMF: $ovmf" -ForegroundColor Gray
    Write-Host "  EFI Shell: $efiShell" -ForegroundColor Gray
    Write-Host "  Storage: $vmStorageDir" -ForegroundColor Gray
    Write-Host "`nTo manage this VM, see VIRSH_COMMANDS.md" -ForegroundColor Yellow
} else {
    Write-Error "Failed to define VM: $defineOutput"
    exit 1
}

