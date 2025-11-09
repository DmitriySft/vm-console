# PowerShell script to create a libvirt VM with Ubuntu Server minimal using cloud-init
# Target OS: Linux/Ubuntu

param(
    [string]$VmName = "ubuntu-server-vm",
    [string]$Memory = "2G",
    [int]$CpuCount = 2,
    [string]$DiskSize = "20G",
    [string]$UbuntuIsoPath = "",
    [string]$UbuntuVersion = "24.04",
    [string]$StorageDir = "/tmp/libvirt-ubuntu-vms",
    [string]$CloudInitUser = "ubuntu",
    [string]$CloudInitPassword = "ubuntu",
    [switch]$Force,
    [switch]$DownloadIso,
    [switch]$UseCloudImage,
    [switch]$AutoStart,
    [switch]$MonitorBoot,
    [int]$BootTimeout = 300,
    [int]$CloudInitTimeout = 600
)

# Global variables for logging and error tracking
$script:LogFile = $null
$script:ErrorLog = $null
$script:LastError = $null

# Logging functions
function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $logMessage = "[$timestamp] [$Level] $Message"
    Write-Host $logMessage
    if ($script:LogFile) {
        Add-Content -Path $script:LogFile -Value $logMessage
    }
}

function Write-ErrorLog {
    param([string]$Message, [Exception]$Exception = $null)
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $errorMessage = "[$timestamp] [ERROR] $Message"
    if ($Exception) {
        $errorMessage += "`nException: $($Exception.Message)`n$($Exception.StackTrace)"
    }
    Write-Host $errorMessage -ForegroundColor Red
    if ($script:ErrorLog) {
        Add-Content -Path $script:ErrorLog -Value $errorMessage
    }
    $script:LastError = $Message
}

# VM monitoring functions
function Test-VmRunning {
    param([string]$Name)
    $vmState = virsh dominfo $Name 2>&1 | Select-String "State:" | ForEach-Object { ($_ -split '\s+')[1] }
    return $vmState -eq "running"
}

function Get-VmState {
    param([string]$Name)
    try {
        $vmState = virsh dominfo $Name 2>&1 | Select-String "State:" | ForEach-Object { ($_ -split '\s+')[1] }
        return $vmState
    } catch {
        return "unknown"
    }
}

function Wait-ForVmBoot {
    param([string]$Name, [int]$Timeout = 300)
    Write-Log "Waiting for VM '$Name' to boot (timeout: $Timeout seconds)..."
    $startTime = Get-Date
    $checkInterval = 5
    
    while (((Get-Date) - $startTime).TotalSeconds -lt $Timeout) {
        if (Test-VmRunning -Name $Name) {
            Write-Log "VM '$Name' is running" -Level "SUCCESS"
            return $true
        }
        Start-Sleep -Seconds $checkInterval
        $elapsed = [int]((Get-Date) - $startTime).TotalSeconds
        if ($elapsed % 30 -eq 0) {
            Write-Log "Still waiting for VM to boot... ($elapsed/$Timeout seconds)"
        }
    }
    
    Write-ErrorLog "VM '$Name' did not start within $Timeout seconds"
    return $false
}

function Monitor-VmConsole {
    param([string]$Name, [string]$StorageDir, [int]$Timeout = 600, [string[]]$SuccessPatterns = @(), [string[]]$FailurePatterns = @())
    Write-Log "Monitoring VM console for '$Name' (timeout: $Timeout seconds)..."
    
    $logFile = "$StorageDir/console.log"
    $startTime = Get-Date
    $checkInterval = 10
    $lastSize = 0
    
    # Create log file if it doesn't exist
    if (-not (Test-Path $logFile)) {
        New-Item -ItemType File -Path $logFile -Force | Out-Null
    }
    
    # Try to read console output by checking VM logs and using virsh dump
    # Note: Direct console capture is difficult, so we'll check for patterns in available logs
    while (((Get-Date) - $startTime).TotalSeconds -lt $Timeout) {
        Start-Sleep -Seconds $checkInterval
        
        # Check if VM is still running
        if (-not (Test-VmRunning -Name $Name)) {
            Write-ErrorLog "VM '$Name' stopped unexpectedly"
            return $false
        }
        
        # Try to get console output via virsh dump
        try {
            $null = virsh dumpxml $Name 2>&1 | Select-String -Pattern "console|serial" -Context 0,5
            # Also try to read from system logs if available
            $null = sudo journalctl -u libvirtd -n 50 --no-pager 2>&1 | Select-String -Pattern $Name
        } catch {
            # Ignore errors in log reading
        }
        
        # Check console log file if it exists and has grown
        if (Test-Path $logFile) {
            $currentSize = (Get-Item $logFile).Length
            if ($currentSize -gt $lastSize) {
                $content = Get-Content $logFile -Tail 100 -ErrorAction SilentlyContinue
                $lastSize = $currentSize
                
                # Check for failure patterns
                foreach ($pattern in $FailurePatterns) {
                    if ($content -match $pattern) {
                        Write-ErrorLog "Detected failure pattern in console: $pattern"
                        return $false
                    }
                }
                
                # Check for success patterns
                foreach ($pattern in $SuccessPatterns) {
                    if ($content -match $pattern) {
                        Write-Log "Detected success pattern in console: $pattern" -Level "SUCCESS"
                        return $true
                    }
                }
            }
        }
        
        $elapsed = [int]((Get-Date) - $startTime).TotalSeconds
        if ($elapsed % 60 -eq 0) {
            Write-Log "Still monitoring console... ($elapsed/$Timeout seconds)"
            Write-Log "  VM state: $(Get-VmState -Name $Name)"
        }
    }
    
    Write-ErrorLog "Console monitoring timeout after $Timeout seconds"
    return $false
}

function Test-CloudInitComplete {
    param([string]$Name, [string]$StorageDir)
    Write-Log "Checking cloud-init completion status..."
    
    # Try to check cloud-init status via guest agent or console
    # For now, we'll check if VM is responsive and look for cloud-init completion markers
    $vmState = Get-VmState -Name $Name
    if ($vmState -ne "running") {
        Write-ErrorLog "VM is not running (state: $vmState)"
        return $false
    }
    
    # Monitor console for cloud-init completion
    $successPatterns = @(
        "Cloud-init setup completed successfully",
        "cloud-init.*finished",
        "System is ready for use"
    )
    
    $failurePatterns = @(
        "cloud-init.*error",
        "cloud-init.*failed",
        "ERROR.*cloud-init"
    )
    
    return Monitor-VmConsole -Name $Name -StorageDir $StorageDir -Timeout $CloudInitTimeout -SuccessPatterns $successPatterns -FailurePatterns $failurePatterns
}


# Check OS
if (-not $IsLinux -and $PSVersionTable.Platform -ne "Unix") {
    Write-Error "This script is designed for Linux/Ubuntu only."
    exit 1
}

# Check required commands
$requiredCommands = @("virsh", "qemu-img")
$missingCommands = @()
foreach ($cmd in $requiredCommands) {
    if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
        $missingCommands += $cmd
    }
}

if ($missingCommands.Count -gt 0) {
    Write-Error "Missing required commands: $($missingCommands -join ', ')"
    Write-Host "Install with: sudo apt install libvirt-clients qemu-utils" -ForegroundColor Yellow
    exit 1
}

# Check for ISO creation tools (optional - we'll create our own if needed)
$hasCloudLocalds = Get-Command cloud-localds -ErrorAction SilentlyContinue
$hasGenisoimage = Get-Command genisoimage -ErrorAction SilentlyContinue
$hasXorriso = Get-Command xorriso -ErrorAction SilentlyContinue
$hasMkisofs = Get-Command mkisofs -ErrorAction SilentlyContinue

if (-not $hasCloudLocalds) {
    Write-Log "cloud-localds not found, will create seed ISO manually" -Level "WARNING"
    if (-not ($hasGenisoimage -or $hasXorriso -or $hasMkisofs)) {
        Write-Log "No ISO creation tools found. Will use Python to create seed ISO." -Level "WARNING"
    }
}

# Function to create WSL2-friendly NAT network
function New-Wsl2NatNetwork {
    param(
        [string]$NetworkName = "wsl2-vmnet",
        [string]$BridgeName = "virbr1",
        [string]$Subnet = "192.168.100.0",
        [string]$Netmask = "255.255.255.0",
        [string]$Gateway = "192.168.100.1"
    )
    
    Write-Log "Creating WSL2-friendly NAT network: $NetworkName" -Level "INFO"
    
    # Check if network already exists
    $null = virsh net-info $NetworkName 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Log "Network '$NetworkName' already exists" -Level "INFO"
        $netState = virsh net-info $NetworkName 2>&1 | Select-String "State:" | ForEach-Object { ($_ -split '\s+')[1] }
        if ($netState -eq "active") {
            Write-Log "Network '$NetworkName' is already active" -Level "SUCCESS"
            return $NetworkName
        }
    } else {
        # Create new network with WSL2-friendly configuration
        # Use NAT mode with proper forwarding for WSL2
        $netXml = @"
<network>
  <name>$NetworkName</name>
  <uuid>$(New-Guid)</uuid>
  <forward mode='nat'>
    <nat>
      <port start='1024' end='65535'/>
    </nat>
  </forward>
  <bridge name='$BridgeName' stp='on' delay='0'/>
  <mac address='52:54:00:$(Get-Random -Minimum 10 -Maximum 99):$(Get-Random -Minimum 10 -Maximum 99):$(Get-Random -Minimum 10 -Maximum 99)'/>
  <ip address='$Gateway' netmask='$Netmask'>
    <dhcp>
      <range start='$(($Subnet -replace '\.0$', '.2'))' end='$(($Subnet -replace '\.0$', '.254'))'/>
    </dhcp>
  </ip>
</network>
"@
        $netXmlFile = "/tmp/$NetworkName-network.xml"
        $netXml | Out-File -FilePath $netXmlFile -Encoding utf8 -NoNewline
        Write-Log "Defining network '$NetworkName'..." -Level "INFO"
        virsh net-define $netXmlFile 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-ErrorLog "Failed to define network '$NetworkName'"
            Remove-Item $netXmlFile -ErrorAction SilentlyContinue
            return $null
        }
        Remove-Item $netXmlFile -ErrorAction SilentlyContinue
        Write-Log "Network '$NetworkName' defined successfully" -Level "SUCCESS"
    }
    
    # Start the network
    Write-Log "Starting network '$NetworkName'..." -Level "INFO"
    virsh net-start $NetworkName 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-Log "Network '$NetworkName' started successfully" -Level "SUCCESS"
    } else {
        $netOutput = virsh net-start $NetworkName 2>&1 | Out-String
        Write-ErrorLog "Failed to start network '$NetworkName': $netOutput"
        # Try to bring up the bridge interface manually
        $bridgeExists = ip addr show $BridgeName 2>&1 | Out-String
        if ($bridgeExists -match $BridgeName) {
            Write-Log "Bridge interface exists. Attempting to bring it up..." -Level "WARNING"
            & ip link set $BridgeName up 2>&1 | Out-Null
            # Try starting again
            virsh net-start $NetworkName 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) {
                Write-Log "Network '$NetworkName' started after manual bridge activation" -Level "SUCCESS"
            }
        }
    }
    
    # Enable autostart
    virsh net-autostart $NetworkName 2>&1 | Out-Null
    Write-Log "Network '$NetworkName' configured for autostart" -Level "INFO"
    
    # Verify NAT forwarding is set up
    # libvirt should handle iptables rules automatically, but in WSL2 we may need to ensure forwarding is enabled
    Write-Log "Verifying NAT forwarding configuration..." -Level "INFO"
    
    # Check if IP forwarding is enabled (needed for NAT in WSL2)
    $ipForward = Get-Content /proc/sys/net/ipv4/ip_forward -ErrorAction SilentlyContinue
    if ($ipForward -ne "1") {
        Write-Log "IP forwarding is not enabled. Enabling it for WSL2 NAT..." -Level "WARNING"
        # Try to enable IP forwarding (may require root)
        $null = bash -c "echo 1 > /proc/sys/net/ipv4/ip_forward" 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Log "IP forwarding enabled successfully" -Level "SUCCESS"
        } else {
            Write-Log "Could not enable IP forwarding automatically. You may need to run: sudo sysctl -w net.ipv4.ip_forward=1" -Level "WARNING"
        }
    } else {
        Write-Log "IP forwarding is already enabled" -Level "SUCCESS"
    }
    
    Write-Log "Network '$NetworkName' is ready for WSL2 with NAT forwarding" -Level "SUCCESS"
    Write-Log "  Network: $NetworkName" -Level "INFO"
    Write-Log "  Bridge: $BridgeName" -Level "INFO"
    Write-Log "  Subnet: $Subnet/24" -Level "INFO"
    Write-Log "  Gateway: $Gateway" -Level "INFO"
    Write-Log "  DHCP Range: $(($Subnet -replace '\.0$', '.2')) - $(($Subnet -replace '\.0$', '.254'))" -Level "INFO"
    return $NetworkName
}

# Function to ensure network is available (backward compatibility)
function Test-NetworkAvailable {
    param([string]$NetworkName = "wsl2-vmnet")
    
    # Use WSL2-friendly network
    $actualNetwork = New-Wsl2NatNetwork -NetworkName $NetworkName
    if ($actualNetwork) {
        return $actualNetwork
    }
    return $null
}

# Check if VM already exists
$existingVm = virsh list --all --name | Where-Object { $_ -eq $VmName }
if ($existingVm -and -not $Force) {
    Write-Error "VM '$VmName' already exists. Use -Force to overwrite, or choose a different name."
    exit 1
}

# Ensure WSL2-friendly NAT network is available
$vmNetworkName = Test-NetworkAvailable -NetworkName "wsl2-vmnet"
if (-not $vmNetworkName) {
    Write-ErrorLog "Failed to create network"
    exit 1
}

# Find OVMF firmware
$ovmf = $null
$ovmfPaths = @(
    "/usr/share/ovmf/OVMF.fd",
    "/usr/share/qemu/OVMF.fd",
    "/usr/share/OVMF/OVMF_CODE_4M.fd",
    "/usr/share/qemu/edk2-x86_64-code.fd"
)
$ovmf = $ovmfPaths | Where-Object { Test-Path $_ } | Select-Object -First 1

if (-not $ovmf) {
    Write-Error "OVMF firmware not found. Install with: sudo apt install ovmf"
    exit 1
}
Write-Host "Using OVMF: $ovmf" -ForegroundColor Green

# Find NVRAM template
$nvramTemplate = $null
$nvramTemplates = @(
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
    & chmod 755 $StorageDir 2>&1 | Out-Null
    Write-Host "Created storage directory: $StorageDir" -ForegroundColor Gray
}

# VM-specific directories
$vmStorageDir = "$StorageDir/$VmName"
$nvramFile = "$vmStorageDir/OVMF_VARS.fd"
$diskImage = "$vmStorageDir/disk.qcow2"
$cloudInitDir = "$vmStorageDir/cloud-init"
$seedImage = "$vmStorageDir/seed.iso"

# Initialize logging
if (-not (Test-Path $vmStorageDir)) {
    New-Item -ItemType Directory -Path $vmStorageDir -Force | Out-Null
    & chmod 755 $vmStorageDir 2>&1 | Out-Null
}
$script:LogFile = "$vmStorageDir/script.log"
$script:ErrorLog = "$vmStorageDir/errors.log"
Write-Log "Starting VM creation script for '$VmName'"

# Remove existing VM if Force is specified
if ($existingVm -and $Force) {
    Write-Host "Removing existing VM: $VmName" -ForegroundColor Yellow
    virsh destroy $VmName 2>$null
    virsh undefine $VmName 2>$null
    if (Test-Path $vmStorageDir) {
        Remove-Item -Recurse -Force $vmStorageDir
    }
}

# Create VM storage directory (already created for logging, but ensure it exists)
if (-not (Test-Path $vmStorageDir)) {
    New-Item -ItemType Directory -Path $vmStorageDir -Force | Out-Null
    & chmod 755 $vmStorageDir 2>&1 | Out-Null
    Write-Log "Created VM storage directory: $vmStorageDir"
}

# Setup NVRAM
if ($nvramTemplate) {
    Copy-Item $nvramTemplate $nvramFile -Force
    Write-Host "Created NVRAM file: $nvramFile" -ForegroundColor Gray
} else {
    New-Item -ItemType File -Path $nvramFile -Force | Out-Null
    Write-Warning "Created empty NVRAM file (may not work correctly)"
}

# Find or download Ubuntu ISO or Cloud Image
$ubuntuIso = $null
$cloudImage = $null
$useIso = $true

if ($UseCloudImage) {
    $useIso = $false
    $cloudImageName = "ubuntu-$UbuntuVersion-server-cloudimg-amd64.img"
    
    # Check for existing cloud image in multiple locations
    $cloudImageSearchPaths = @(
        "$vmStorageDir/$cloudImageName",  # VM-specific location
        "$StorageDir/$cloudImageName",     # Shared storage location
        "$HOME/Downloads/$cloudImageName", # Downloads folder
        "$PSScriptRoot/$cloudImageName",   # Script directory
        "/tmp/$cloudImageName"             # Temp directory
    )
    
    $cloudImage = $null
    foreach ($path in $cloudImageSearchPaths) {
        if (Test-Path $path) {
            $cloudImage = $path
            Write-Log "Found existing Ubuntu Cloud Image: $cloudImage" -Level "SUCCESS"
            break
        }
    }
    
    # If not found, download only if DownloadIso is specified
    if (-not $cloudImage) {
        if ($DownloadIso) {
            Write-Log "Ubuntu Cloud Image not found. Downloading..." -Level "INFO"
            $cloudImageUrl = "https://cloud-images.ubuntu.com/releases/$UbuntuVersion/release/$cloudImageName"
            # Download to shared storage location for reuse
            $cloudImage = "$StorageDir/$cloudImageName"
            
            # Ensure storage directory exists
            if (-not (Test-Path $StorageDir)) {
                New-Item -ItemType Directory -Path $StorageDir -Force | Out-Null
                & chmod 755 $StorageDir 2>&1 | Out-Null
            }
            
            try {
                Write-Host "Downloading Ubuntu Cloud Image $UbuntuVersion..." -ForegroundColor Cyan
                & wget -O $cloudImage $cloudImageUrl 2>&1 | Out-Null
                if ($LASTEXITCODE -eq 0) {
                    Write-Host "Downloaded Ubuntu Cloud Image: $cloudImage" -ForegroundColor Green
                    Write-Log "Downloaded Ubuntu Cloud Image: $cloudImage" -Level "SUCCESS"
                } else {
                    Write-ErrorLog "Failed to download Ubuntu Cloud Image"
                    exit 1
                }
            } catch {
                Write-ErrorLog "Failed to download Ubuntu Cloud Image: $_"
                exit 1
            }
        } else {
            Write-ErrorLog "Ubuntu Cloud Image not found in any location. Use -DownloadIso to download it."
            Write-Host "Searched locations:" -ForegroundColor Yellow
            foreach ($path in $cloudImageSearchPaths) {
                Write-Host "  - $path" -ForegroundColor Gray
            }
            Write-Host "`nYou can also manually download from: https://cloud-images.ubuntu.com/releases/$UbuntuVersion/release/" -ForegroundColor Yellow
            exit 1
        }
    } else {
        Write-Host "Using existing Ubuntu Cloud Image: $cloudImage" -ForegroundColor Green
    }
    
    # Copy cloud image to disk image
    Write-Host "Copying cloud image to disk: $diskImage" -ForegroundColor Cyan
    & qemu-img convert -O qcow2 $cloudImage $diskImage 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "Copied cloud image to disk" -ForegroundColor Green
    } else {
        Write-Error "Failed to copy cloud image"
        exit 1
    }
    
    # Resize disk if needed
    & qemu-img resize $diskImage $DiskSize 2>&1 | Out-Null
    Write-Host "Resized disk to $DiskSize" -ForegroundColor Gray
}

if ($useIso) {
    if ($UbuntuIsoPath -and (Test-Path $UbuntuIsoPath)) {
        $ubuntuIso = $UbuntuIsoPath
        Write-Host "Using provided Ubuntu ISO: $ubuntuIso" -ForegroundColor Green
        Write-Log "Using provided Ubuntu ISO: $ubuntuIso" -Level "INFO"
    } else {
        # Check common locations for existing ISO
        $isoName = "ubuntu-$UbuntuVersion-live-server-amd64.iso"
        $isoSearchPaths = @(
            "$PSScriptRoot/$isoName",
            "$StorageDir/$isoName",
            "$HOME/Downloads/$isoName",
            "/tmp/$isoName",
            "$vmStorageDir/$isoName"
        )
        
        $ubuntuIso = $null
        foreach ($path in $isoSearchPaths) {
            if (Test-Path $path) {
                $ubuntuIso = $path
                Write-Host "Found existing Ubuntu ISO: $ubuntuIso" -ForegroundColor Green
                Write-Log "Found existing Ubuntu ISO: $ubuntuIso" -Level "SUCCESS"
                break
            }
        }
        
        # If not found, download only if DownloadIso is specified
        if (-not $ubuntuIso) {
            if ($DownloadIso) {
                Write-Log "Ubuntu ISO not found. Downloading..." -Level "INFO"
                $isoUrl = "https://releases.ubuntu.com/$UbuntuVersion/$isoName"
                # Download to shared storage location for reuse
                $ubuntuIso = "$StorageDir/$isoName"
                
                # Ensure storage directory exists
                if (-not (Test-Path $StorageDir)) {
                    New-Item -ItemType Directory -Path $StorageDir -Force | Out-Null
                    & chmod 755 $StorageDir 2>&1 | Out-Null
                }
                
                try {
                    Write-Host "Downloading Ubuntu Server $UbuntuVersion ISO..." -ForegroundColor Cyan
                    & wget -O $ubuntuIso $isoUrl 2>&1 | Out-Null
                    if ($LASTEXITCODE -eq 0) {
                        Write-Host "Downloaded Ubuntu ISO: $ubuntuIso" -ForegroundColor Green
                        Write-Log "Downloaded Ubuntu ISO: $ubuntuIso" -Level "SUCCESS"
                    } else {
                        Write-ErrorLog "Failed to download Ubuntu ISO"
                        exit 1
                    }
                } catch {
                    Write-ErrorLog "Failed to download Ubuntu ISO: $_"
                    exit 1
                }
            } else {
                Write-ErrorLog "Ubuntu ISO not found in any location. Use -DownloadIso to download it."
                Write-Host "Searched locations:" -ForegroundColor Yellow
                foreach ($path in $isoSearchPaths) {
                    Write-Host "  - $path" -ForegroundColor Gray
                }
                Write-Host "`nYou can also manually download from: https://releases.ubuntu.com/$UbuntuVersion/" -ForegroundColor Yellow
                Write-Host "Or use -UseCloudImage for a fully unattended setup with Ubuntu Cloud Image" -ForegroundColor Yellow
                exit 1
            }
        }
    }
}

# Create disk image (only if not using cloud image, which already created it)
if ($useIso -and -not (Test-Path $diskImage)) {
    Write-Log "Creating disk image: $diskImage ($DiskSize)"
    & qemu-img create -f qcow2 $diskImage $DiskSize 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-Log "Created disk image: $diskImage" -Level "SUCCESS"
    } else {
        Write-ErrorLog "Failed to create disk image"
        exit 1
    }
} elseif ($useIso) {
    Write-Log "Using existing disk image: $diskImage"
}

# Create cloud-init configuration
if (-not (Test-Path $cloudInitDir)) {
    New-Item -ItemType Directory -Path $cloudInitDir -Force | Out-Null
}

# Generate password hash
$passwordHash = $null
if (Get-Command mkpasswd -ErrorAction SilentlyContinue) {
    $passwordHash = bash -c "echo -n '$CloudInitPassword' | mkpasswd -m sha-512 -s" 2>&1 | Out-String
    $passwordHash = $passwordHash.Trim()
} elseif (Get-Command openssl -ErrorAction SilentlyContinue) {
    $passwordHash = bash -c "echo -n '$CloudInitPassword' | openssl passwd -1 -stdin" 2>&1 | Out-String
    $passwordHash = $passwordHash.Trim()
} elseif (Get-Command python3 -ErrorAction SilentlyContinue) {
    $escapedPassword = $CloudInitPassword -replace "'", "''"
    $passwordHash = python3 -c "import crypt; print(crypt.crypt('$escapedPassword', crypt.mksalt(crypt.METHOD_SHA512)))" 2>&1 | Out-String
    $passwordHash = $passwordHash.Trim()
} else {
    # Fallback: use plain text (cloud-init will hash it)
    Write-Warning "No password hashing tool found. Using plain text password (cloud-init will hash it)."
    $passwordHash = $CloudInitPassword
}

# Create user-data
$userData = @"
#cloud-config
# Enable console output for cloud-init - this makes all output visible on serial console
output:
  all: '| tee -a /dev/ttyS0 /dev/console'

# Configure console for cloud-init
console:
  - type: serial
    port: 0
    speed: 115200

# Enable verbose logging
debug:
  verbose: true
  output: /dev/ttyS0

users:
  - name: $CloudInitUser
    groups: sudo
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    lock_passwd: false
    passwd: $passwordHash

# Enable password authentication
ssh_pwauth: true

# Update system on first boot
package_update: true
package_upgrade: true

# Install common packages
packages:
  - curl
  - wget
  - vim
  - htop
  - openssh-server

# Configure kernel to boot in text mode with serial console
# EFI/OVMF outputs to serial console, and kernel needs explicit console parameter
bootcmd:
  - |
    # Configure GRUB for text mode with serial console
    mkdir -p /etc/default/grub.d
    cat > /etc/default/grub.d/50-text-mode.cfg << 'EOF'
    GRUB_CMDLINE_LINUX_DEFAULT="console=ttyS0,115200n8 text nomodeset"
    GRUB_TERMINAL=serial
    GRUB_SERIAL_COMMAND="serial --speed=115200 --unit=0 --word=8 --parity=no --stop=1"
    EOF
  - update-grub

# Write files
write_files:
  - path: /etc/motd
    content: |
      Welcome to Ubuntu Server VM
      Created via cloud-init
    owner: root:root
    permissions: '0644'
  - path: /etc/environment
    content: |
      TERM=xterm-256color
    owner: root:root
    permissions: '0644'
  - path: /etc/systemd/system/serial-getty@ttyS0.service.d/override.conf
    content: |
      [Service]
      ExecStart=
      ExecStart=-/sbin/agetty --keep-baud 115200,38400,9600 ttyS0 $TERM
    owner: root:root
    permissions: '0644'

# Run commands on first boot
runcmd:
  - echo "=== Cloud-init setup started ===" | tee -a /dev/ttyS0
  - export TERM=xterm-256color
  - echo "TERM=xterm-256color" >> /etc/profile
  - systemctl enable serial-getty@ttyS0.service
  - systemctl start serial-getty@ttyS0.service
  - echo "=== Cloud-init setup completed successfully! ===" | tee -a /dev/ttyS0
  - echo "Cloud-init setup completed successfully!" | tee /var/log/cloud-init-complete.log

# Final message
final_message: |
  ============================================
  Cloud-init setup completed successfully!
  System is ready for use.
  ============================================
  
  Login: $CloudInitUser
  Console: virsh console <vm-name>
"@

$userData | Out-File -FilePath "$cloudInitDir/user-data" -Encoding utf8 -NoNewline

# Create meta-data
$metaData = @"
instance-id: $VmName
local-hostname: $VmName
"@

$metaData | Out-File -FilePath "$cloudInitDir/meta-data" -Encoding utf8 -NoNewline

Write-Host "Created cloud-init configuration" -ForegroundColor Gray

# Function to create cloud-init seed ISO manually
function New-CloudInitSeedIso {
    param([string]$OutputPath, [string]$UserDataPath, [string]$MetaDataPath)
    
    $tempDir = "$vmStorageDir/seed-temp"
    if (Test-Path $tempDir) {
        Remove-Item -Recurse -Force $tempDir
    }
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
    New-Item -ItemType Directory -Path "$tempDir/seed" -Force | Out-Null
    
    # Copy user-data and meta-data to seed directory
    Copy-Item $UserDataPath "$tempDir/seed/user-data" -Force
    Copy-Item $MetaDataPath "$tempDir/seed/meta-data" -Force
    
    # Try cloud-localds first
    if ($hasCloudLocalds) {
        Write-Log "Using cloud-localds to create seed ISO"
        & cloud-localds $OutputPath $UserDataPath $MetaDataPath 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            Remove-Item -Recurse -Force $tempDir -ErrorAction SilentlyContinue
            return $true
        }
    }
    
    # Fallback: Use available ISO creation tool
    $isoTool = $null
    $isoArgs = @()
    
    if ($hasGenisoimage) {
        $isoTool = "genisoimage"
        $isoArgs = @("-output", $OutputPath, "-volid", "cidata", "-joliet", "-rock", "$tempDir/seed")
    } elseif ($hasXorriso) {
        $isoTool = "xorriso"
        $isoArgs = @("-as", "mkisofs", "-output", $OutputPath, "-volid", "cidata", "-joliet", "-rock", "$tempDir/seed")
    } elseif ($hasMkisofs) {
        $isoTool = "mkisofs"
        $isoArgs = @("-output", $OutputPath, "-volid", "cidata", "-joliet", "-rock", "$tempDir/seed")
    } else {
        # Last resort: Use Python to create ISO
        Write-Log "Using Python to create seed ISO"
        $pythonScript = @"
import os
import sys
from pathlib import Path

try:
    from pycdlib import PyCdlib
    iso = PyCdlib()
    iso.new(vol_ident='cidata')
    iso.add_directory('/SEED')
    iso.add_file('$tempDir/seed/user-data', '/SEED/USERDATA.;1')
    iso.add_file('$tempDir/seed/meta-data', '/SEED/METADATA.;1')
    iso.write('$OutputPath')
    iso.close()
    sys.exit(0)
except ImportError:
    # Try using genisoimage via subprocess
    import subprocess
    result = subprocess.run(['genisoimage', '-output', '$OutputPath', '-volid', 'cidata', '-joliet', '-rock', '$tempDir/seed'])
    sys.exit(result.returncode)
except Exception as e:
    print(f"Error: {e}")
    sys.exit(1)
"@
        $pythonScript | python3 - 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            Remove-Item -Recurse -Force $tempDir -ErrorAction SilentlyContinue
            return $true
        }
        Write-ErrorLog "Python ISO creation failed"
        Remove-Item -Recurse -Force $tempDir -ErrorAction SilentlyContinue
        return $false
    }
    
    # Use the ISO tool
    Write-Log "Using $isoTool to create seed ISO"
    & $isoTool $isoArgs 2>&1 | Out-Null
    $success = $LASTEXITCODE -eq 0
    Remove-Item -Recurse -Force $tempDir -ErrorAction SilentlyContinue
    return $success
}

# Create cloud-init seed ISO
Write-Log "Creating cloud-init seed ISO: $seedImage"
$seedCreated = New-CloudInitSeedIso -OutputPath $seedImage -UserDataPath "$cloudInitDir/user-data" -MetaDataPath "$cloudInitDir/meta-data"
if ($seedCreated) {
    Write-Log "Created seed ISO: $seedImage" -Level "SUCCESS"
} else {
    Write-ErrorLog "Failed to create seed ISO"
    exit 1
}

# Generate libvirt XML
$memoryKiB = switch -Regex ($Memory) {
    "^(\d+)M$" { [int]$matches[1] * 1024 }
    "^(\d+)G$" { [int]$matches[1] * 1024 * 1024 }
    default { 2 * 1024 * 1024 }
}

# Build boot order and disk sections based on whether we're using ISO or Cloud Image
$bootOrder = if ($useIso) {
    "<boot dev='cdrom'/>`n    <boot dev='hd'/>"
} else {
    "<boot dev='hd'/>"
}

$isoDiskSection = if ($useIso) {
    "    <disk type='file' device='cdrom'>
      <driver name='qemu' type='raw'/>
      <source file='$ubuntuIso'/>
      <target dev='sda' bus='sata'/>
      <readonly/>
      <address type='drive' controller='0' bus='0' target='0' unit='0'/>
    </disk>"
} else {
    ""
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
    $bootOrder
    <bootmenu enable='yes'/>
  </os>
  <features>
    <acpi/>
    <apic/>
  </features>
  <cpu mode='host-passthrough' check='none'/>
  <clock offset='utc'/>
  <on_poweroff>destroy</on_poweroff>
  <on_reboot>restart</on_reboot>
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
    <disk type='file' device='disk'>
      <driver name='qemu' type='qcow2'/>
      <source file='$diskImage'/>
      <target dev='vda' bus='virtio'/>
      <address type='pci' domain='0x0000' bus='0x04' slot='0x00' function='0x0'/>
    </disk>
$isoDiskSection
    <disk type='file' device='cdrom'>
      <driver name='qemu' type='raw'/>
      <source file='$seedImage'/>
      <target dev='sdb' bus='sata'/>
      <readonly/>
      <address type='drive' controller='0' bus='0' target='0' unit='1'/>
    </disk>
    <controller type='sata' index='0'/>
    <controller type='usb' index='0' model='ich9-ehci1'/>
    <controller type='usb' index='0' model='ich9-uhci1'/>
    <interface type='network'>
      <source network='$vmNetworkName'/>
      <model type='virtio'/>
    </interface>
  </devices>
</domain>
"@

# Save XML to file
$xmlFile = "$vmStorageDir/domain.xml"
$xml | Out-File -FilePath $xmlFile -Encoding utf8 -NoNewline
Write-Host "Generated domain XML: $xmlFile" -ForegroundColor Gray

# Define VM
Write-Log "Defining VM: $VmName"
$defineOutput = virsh define $xmlFile 2>&1
if ($LASTEXITCODE -eq 0) {
    Write-Log "VM defined successfully" -Level "SUCCESS"
} else {
    Write-ErrorLog "Failed to define VM: $defineOutput"
    exit 1
}

Write-Log "VM '$VmName' created successfully!" -Level "SUCCESS"
Write-Host "`nVM Configuration:" -ForegroundColor Cyan
Write-Host "  Name: $VmName" -ForegroundColor Gray
Write-Host "  Memory: $Memory" -ForegroundColor Gray
Write-Host "  CPUs: $CpuCount" -ForegroundColor Gray
Write-Host "  Disk: $diskImage ($DiskSize)" -ForegroundColor Gray
if ($useIso) {
    Write-Host "  Ubuntu ISO: $ubuntuIso" -ForegroundColor Gray
} else {
    Write-Host "  Ubuntu Cloud Image: $cloudImage" -ForegroundColor Gray
}
Write-Host "  Cloud-init User: $CloudInitUser" -ForegroundColor Gray
Write-Host "  Cloud-init Password: $CloudInitPassword" -ForegroundColor Gray
Write-Host "  Storage: $vmStorageDir" -ForegroundColor Gray
Write-Host "  Logs: $vmStorageDir/script.log" -ForegroundColor Gray
Write-Host "  Errors: $vmStorageDir/errors.log" -ForegroundColor Gray

# Auto-start and monitor if requested
if ($AutoStart) {
    Write-Log "Auto-starting VM: $VmName"
    
    # Network should already be set up by Test-NetworkAvailable
    # Just verify it's active before starting VM
    $netState = virsh net-info $vmNetworkName 2>&1 | Select-String "State:" | ForEach-Object { ($_ -split '\s+')[1] }
    if ($netState -ne "active") {
        Write-Log "Network '$vmNetworkName' is not active. Attempting to start..." -Level "WARNING"
        virsh net-start $vmNetworkName 2>&1 | Out-Null
    }
    
    $startResult = virsh start $VmName 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Log "VM started successfully" -Level "SUCCESS"
        
        # Wait for VM to boot
        $booted = Wait-ForVmBoot -Name $VmName -Timeout $BootTimeout
        if (-not $booted) {
            Write-ErrorLog "VM failed to boot within $BootTimeout seconds"
            Write-Host "`nTroubleshooting steps:" -ForegroundColor Yellow
            Write-Host "  1. Check VM state: virsh dominfo $VmName" -ForegroundColor White
            Write-Host "  2. Check logs: cat $vmStorageDir/errors.log" -ForegroundColor White
            Write-Host "  3. Try manual start: virsh start $VmName" -ForegroundColor White
            Write-Host "  4. View console: virsh console $VmName" -ForegroundColor White
            exit 1
        }
        
        # Attach to console to view boot output
        Write-Host "`nAttaching to VM console (press Ctrl+] to disconnect)..." -ForegroundColor Cyan
        Write-Host "You should see boot output and cloud-init progress." -ForegroundColor Gray
        Write-Host ""
        
        # Attach to console - this will block until user disconnects
        # The console will show all boot output including GRUB and OS boot messages
        Write-Host "Connecting to console..." -ForegroundColor Green
        & virsh console $VmName
    } else {
        Write-ErrorLog "Failed to start VM: $startResult"
        Write-Host "`nTroubleshooting steps:" -ForegroundColor Yellow
        Write-Host "  1. Check VM definition: virsh dumpxml $VmName" -ForegroundColor White
        Write-Host "  2. Check logs: cat $vmStorageDir/errors.log" -ForegroundColor White
        Write-Host "  3. Try manual start: virsh start $VmName" -ForegroundColor White
        exit 1
    }
} else {
    Write-Host "`nTo start the VM and view console:" -ForegroundColor Yellow
    Write-Host "  virsh start $VmName" -ForegroundColor White
    Write-Host "  virsh console $VmName" -ForegroundColor White
}

# SSH Connection Instructions
Write-Host "`nSSH Connection Instructions:" -ForegroundColor Cyan
Write-Host "  After the VM boots, you can connect via SSH:" -ForegroundColor Gray
Write-Host ""
Write-Host "  1. Get the VM's IP address:" -ForegroundColor Yellow
Write-Host "     virsh domifaddr $VmName" -ForegroundColor White
Write-Host "     # Or check via console: ip addr show" -ForegroundColor Gray
Write-Host ""
Write-Host "  2. Connect via SSH:" -ForegroundColor Yellow
Write-Host "     ssh $CloudInitUser@<vm-ip-address>" -ForegroundColor White
Write-Host "     # Example: ssh $CloudInitUser@192.168.100.2" -ForegroundColor Gray
Write-Host ""
Write-Host "  3. SSH Credentials:" -ForegroundColor Yellow
Write-Host "     Username: $CloudInitUser" -ForegroundColor White
Write-Host "     Password: $CloudInitPassword" -ForegroundColor White
Write-Host ""
Write-Host "  Note: The VM will get an IP from the DHCP range (192.168.100.2-254)" -ForegroundColor Gray
Write-Host "        Wait for cloud-init to complete before connecting via SSH." -ForegroundColor Gray

Write-Host "`nTo manage this VM, see VIRSH_COMMANDS.md" -ForegroundColor Yellow
Write-Log "Script completed successfully"

