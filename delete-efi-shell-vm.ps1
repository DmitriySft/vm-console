# PowerShell script to delete an EFI Shell VM created with create-efi-shell-vm.ps1
# Target OS: Linux/Ubuntu

param(
    [Parameter(Mandatory=$true)]
    [string]$VmName,
    [string]$StorageDir = "/tmp/libvirt-efi-shell-vms",
    [switch]$KeepStorage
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

# Check if VM exists
$vmExists = virsh list --all --name | Where-Object { $_ -eq $VmName }
if (-not $vmExists) {
    Write-Warning "VM '$VmName' not found in libvirt."
} else {
    # Stop VM if running
    $vmState = virsh dominfo $VmName 2>&1 | Select-String "State:" | ForEach-Object { $_.Line }
    if ($vmState -match "running") {
        Write-Host "Stopping VM: $VmName" -ForegroundColor Yellow
        virsh destroy $VmName 2>&1 | Out-Null
        Start-Sleep -Seconds 1
    }
    
    # Undefine VM (with NVRAM)
    Write-Host "Removing VM definition: $VmName" -ForegroundColor Yellow
    $undefineOutput = virsh undefine $VmName --nvram 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Host "VM definition removed successfully." -ForegroundColor Green
    } else {
        Write-Error "Failed to undefine VM: $undefineOutput"
        exit 1
    }
}

# Remove storage
$vmStorageDir = "$StorageDir/$VmName"
if (Test-Path $vmStorageDir) {
    if ($KeepStorage) {
        Write-Host "Keeping storage directory: $vmStorageDir" -ForegroundColor Gray
    } else {
        Write-Host "Removing storage directory: $vmStorageDir" -ForegroundColor Yellow
        Remove-Item -Recurse -Force $vmStorageDir
        if ($LASTEXITCODE -eq 0 -or -not (Test-Path $vmStorageDir)) {
            Write-Host "Storage removed successfully." -ForegroundColor Green
        } else {
            Write-Warning "Failed to remove storage directory. You may need to remove it manually."
        }
    }
} else {
    Write-Host "Storage directory not found: $vmStorageDir" -ForegroundColor Gray
}

Write-Host "`nVM '$VmName' deletion complete!" -ForegroundColor Green

