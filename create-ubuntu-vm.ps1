[CmdletBinding(SupportsShouldProcess, ConfirmImpact='High')]
# PowerShell script to create a libvirt VM with Ubuntu Server minimal using cloud-init
# Target OS: Linux/Ubuntu

param(
    [string]$VmName = "ubuntu-server-vm",
    [string]$Memory = "2G",
    [int]$CpuCount = 2,
    [string]$DiskSize = "20G",
    [string]$UbuntuIsoPath = "",
    [string]$CloudImagePath = "",
    [string]$UbuntuVersion = "26.04",
    [string]$StorageDir = "$HOME/.local/share/vm-console/ubuntu",
    [string]$CloudInitUser = "vmuser",
    [string]$SshPublicKeyPath = "$HOME/.ssh/id_ed25519.pub",
    [switch]$PasswordlessSudo,
    [string]$Uri = "qemu:///session",
    [string]$NetworkName = "",
    [int]$SshPort = 2222,
    [switch]$Force,
    [switch]$DownloadIso,
    [switch]$UseCloudImage = $true,
    [switch]$AutoStart,
    [switch]$MonitorBoot,
    [int]$BootTimeout = 300,
    [int]$CloudInitTimeout = 600
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/vm-common.ps1"
if ($WhatIfPreference) { Write-Host "Would create Ubuntu VM $VmName."; return }
Assert-VmName $VmName
$vmStorageDir = Get-VmStoragePath $StorageDir $VmName
if ($Memory -notmatch '^[1-9]\d*[MG]$' -or $DiskSize -notmatch '^[1-9]\d*[MG]$' -or
    $CpuCount -lt 1 -or $SshPort -lt 1024 -or $SshPort -gt 65535 -or $UbuntuVersion -notmatch '^\d{2}\.\d{2}$' -or
    $CloudInitUser -notmatch '^[a-z_][a-z0-9_-]{0,30}$') {
    throw 'Invalid VM resource, Ubuntu version or username.'
}
if ($MonitorBoot -and -not $AutoStart) { throw '-MonitorBoot requires -AutoStart.' }
if ($MonitorBoot -and ($UbuntuIsoPath -or -not $UseCloudImage)) {
    throw '-MonitorBoot is only supported for cloud images.'
}
if ($UbuntuIsoPath -and -not (Test-Path -LiteralPath $UbuntuIsoPath -PathType Leaf)) {
    throw "Ubuntu ISO not found: $UbuntuIsoPath"
}
if ($CloudImagePath -and -not (Test-Path -LiteralPath $CloudImagePath -PathType Leaf)) {
    throw "Ubuntu cloud image not found: $CloudImagePath"
}
if ($UbuntuIsoPath -and $CloudImagePath) { throw 'Specify either an ISO or a cloud image, not both.' }
if ($BootTimeout -lt 1 -or $CloudInitTimeout -lt 1) { throw 'Timeouts must be positive.' }
if (-not (Test-Path -LiteralPath $SshPublicKeyPath -PathType Leaf)) {
    throw "SSH public key not found: $SshPublicKeyPath"
}
$sshPublicKey = (Get-Content -LiteralPath $SshPublicKeyPath -Raw).Trim()
if ($sshPublicKey -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)) [A-Za-z0-9+/=]+(?: [^\r\n]*)?$') {
    throw 'SSH public key must be a single OpenSSH public key.'
}
$sshPublicKey = $sshPublicKey.Replace("'", "''")
$sudoConfig = if ($PasswordlessSudo) { "    sudo: 'ALL=(ALL) NOPASSWD:ALL'" } else { '' }
function virsh { & (Get-Command virsh -CommandType Application | Select-Object -First 1).Source -c $Uri @args }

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
    
    while (((Get-Date) - $startTime).TotalSeconds -lt $Timeout) {
        Start-Sleep -Seconds $checkInterval
        
        # Check if VM is still running
        if (-not (Test-VmRunning -Name $Name)) {
            Write-ErrorLog "VM '$Name' stopped unexpectedly"
            return $false
        }
        
        # Check console log file if it exists and has grown
        if (Test-Path $logFile) {
            $currentSize = (Get-Item $logFile).Length
            if ($currentSize -gt $lastSize) {
                $content = Get-Content -LiteralPath $logFile -Raw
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
        "(?i)cloud-init.*finished"
    )
    
    $failurePatterns = @(
        '(?i)cloud-init(?:\[\d+\])?:[^\r\n]*\[(?:ERROR|CRITICAL)\]',
        '(?i)cloud-init(?:\[\d+\])?:[^\r\n]*cloud-config failed schema validation',
        '(?i)cloud-init(?:\[\d+\])?:[^\r\n]*\[(?:WARNING|ERROR|CRITICAL)\]:[^\r\n]*failed'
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

if (-not ($hasCloudLocalds -or $hasGenisoimage -or $hasXorriso -or $hasMkisofs)) {
    throw 'Install cloud-image-utils or xorriso to create the cloud-init seed.'
}

# Check the connection before touching VM storage.
$names = @(Invoke-Virsh $Uri @('list', '--all', '--name'))
if ($NetworkName) {
    Assert-VmName $NetworkName
    $networkInfo = Invoke-Virsh $Uri @('net-info', $NetworkName)
    if (($networkInfo -join "`n") -notmatch '(?m)^Active:\s+yes\s*$') { throw "Network '$NetworkName' is not active." }
    $interfaceSection = "<interface type='network'><source network='$NetworkName'/><model type='virtio'/></interface>"
} else {
    if (-not (Get-Command passt -ErrorAction SilentlyContinue)) { throw 'Install passt for rootless SSH forwarding.' }
    $interfaceSection = "<interface type='user'><backend type='passt'/><model type='virtio'/><portForward proto='tcp' address='127.0.0.1'><range start='$SshPort' to='22'/></portForward></interface>"
}
if (($names -contains $VmName) -or (Test-Path -LiteralPath $vmStorageDir)) {
    if (-not $Force) { throw "VM or storage already exists: $VmName. Use -Force to replace a VM created by this tool." }
    foreach ($source in @($CloudImagePath, $UbuntuIsoPath)) {
        if ($source -and [IO.Path]::GetFullPath($source).StartsWith("$vmStorageDir/", [StringComparison]::Ordinal)) {
            throw 'The installation image must be outside the VM storage being replaced.'
        }
    }
    if (-not $PSCmdlet.ShouldProcess("$VmName at $vmStorageDir", 'Delete existing VM and storage')) { return }
    Remove-OwnedVm $Uri $VmName $vmStorageDir
}

$uuid = [guid]::NewGuid().ToString()
New-VmStorage $vmStorageDir $VmName $uuid
$diskImage = "$vmStorageDir/disk.qcow2"
$cloudInitDir = "$vmStorageDir/cloud-init"
$seedImage = "$vmStorageDir/seed.iso"

$script:LogFile = "$vmStorageDir/script.log"
$script:ErrorLog = "$vmStorageDir/errors.log"
Write-Log "Starting VM creation script for '$VmName'"

# Find or download Ubuntu ISO or Cloud Image
$ubuntuIso = $null
$cloudImage = $null
$useIso = $true

if ($UseCloudImage -and -not $UbuntuIsoPath) {
    $useIso = $false
    $cloudImageName = "ubuntu-$UbuntuVersion-server-cloudimg-amd64.img"
    
    # Check for existing cloud image in multiple locations
    $cloudImageSearchPaths = if ($CloudImagePath) {
        @($CloudImagePath)
    } else {
        @("$StorageDir/$cloudImageName")
    }
    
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
            # Download to shared storage location for reuse
            $cloudImage = "$StorageDir/$cloudImageName"
            
            # Ensure storage directory exists
            if (-not (Test-Path $StorageDir)) {
                New-Item -ItemType Directory -Path $StorageDir -Force | Out-Null
                & chmod 755 $StorageDir 2>&1 | Out-Null
            }
            
            Write-Host "Downloading and verifying Ubuntu Cloud Image $UbuntuVersion..." -ForegroundColor Cyan
            Get-VerifiedUbuntuImage -BaseUrl "https://cloud-images.ubuntu.com/releases/$UbuntuVersion/release" `
                -FileName $cloudImageName -Destination $cloudImage -Keyring '/usr/share/keyrings/ubuntu-cloudimage-keyring.gpg'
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
    if ($LASTEXITCODE -ne 0) { throw "Failed to resize disk to $DiskSize." }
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
            "$StorageDir/$isoName"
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
                $sums = (Invoke-WebRequest "https://releases.ubuntu.com/$UbuntuVersion/SHA256SUMS").Content
                $escapedVersion = [regex]::Escape($UbuntuVersion)
                $candidates = @([regex]::Matches($sums, "(?m)^[a-fA-F0-9]{64} \*?(ubuntu-$escapedVersion(?:\.\d+)?-live-server-amd64\.iso)\s*$") |
                    ForEach-Object { $_.Groups[1].Value })
                if (-not $candidates.Count) { throw "No Ubuntu $UbuntuVersion server ISO found." }
                $isoName = $candidates | Sort-Object { [version](($_ -replace '^ubuntu-', '') -replace '-live-server-amd64\.iso$', '') } -Descending | Select-Object -First 1
                # Download to shared storage location for reuse
                $ubuntuIso = "$StorageDir/$isoName"
                
                # Ensure storage directory exists
                if (-not (Test-Path $StorageDir)) {
                    New-Item -ItemType Directory -Path $StorageDir -Force | Out-Null
                    & chmod 755 $StorageDir 2>&1 | Out-Null
                }
                
                Get-VerifiedUbuntuImage -BaseUrl "https://releases.ubuntu.com/$UbuntuVersion" `
                    -FileName $isoName -Destination $ubuntuIso -Keyring '/usr/share/keyrings/ubuntu-archive-keyring.gpg'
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

# Create user-data
$userData = @"
#cloud-config
users:
  - name: $CloudInitUser
    shell: /bin/bash
    lock_passwd: true
$sudoConfig
    ssh_authorized_keys:
      - '$sshPublicKey'

ssh_pwauth: false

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
        throw 'No cloud-init ISO creation tool is available.'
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
$isoXmlPath = [System.Security.SecurityElement]::Escape((Resolve-Path -LiteralPath $ubuntuIso).Path)
    "    <disk type='file' device='cdrom'>
      <driver name='qemu' type='raw'/>
      <source file='$isoXmlPath'/>
      <target dev='sda' bus='sata'/>
      <readonly/>
    </disk>"
} else {
    ""
}

$diskXmlPath = [System.Security.SecurityElement]::Escape($diskImage)
$seedXmlPath = [System.Security.SecurityElement]::Escape($seedImage)
$consoleLogXml = if ($MonitorBoot) {
    $logPath = [System.Security.SecurityElement]::Escape("$vmStorageDir/console.log")
    "<log file='$logPath' append='on'/>"
} else { '' }
$xml = @"
<domain type='kvm'>
  <name>$VmName</name>
  <uuid>$uuid</uuid>
  <memory unit='KiB'>$memoryKiB</memory>
  <currentMemory unit='KiB'>$memoryKiB</currentMemory>
  <vcpu placement='static'>$CpuCount</vcpu>
  <os firmware='efi'>
    <type arch='x86_64' machine='q35'>hvm</type>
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
    <console type='pty'>
      <target type='serial' port='0'/>
    </console>
    <serial type='pty'>
      $consoleLogXml
      <target type='isa-serial' port='0'>
        <model name='isa-serial'/>
      </target>
    </serial>
    <disk type='file' device='disk'>
      <driver name='qemu' type='qcow2'/>
      <source file='$diskXmlPath'/>
      <target dev='vda' bus='virtio'/>
    </disk>
$isoDiskSection
    <disk type='file' device='cdrom'>
      <driver name='qemu' type='raw'/>
      <source file='$seedXmlPath'/>
      <target dev='sdb' bus='sata'/>
      <readonly/>
    </disk>
    $interfaceSection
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
Write-Host "  SSH public key: $SshPublicKeyPath" -ForegroundColor Gray
Write-Host "  Storage: $vmStorageDir" -ForegroundColor Gray
Write-Host "  Logs: $vmStorageDir/script.log" -ForegroundColor Gray
Write-Host "  Errors: $vmStorageDir/errors.log" -ForegroundColor Gray

# Auto-start and monitor if requested
if ($AutoStart) {
    Write-Log "Auto-starting VM: $VmName"
    
    $startResult = virsh start $VmName 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Log "VM started successfully" -Level "SUCCESS"
        
        # Wait for VM to boot
        $booted = Wait-ForVmBoot -Name $VmName -Timeout $BootTimeout
        if (-not $booted) {
            Write-ErrorLog "VM failed to boot within $BootTimeout seconds"
            Write-Host "`nTroubleshooting steps:" -ForegroundColor Yellow
            Write-Host "  1. Check VM state: virsh -c $Uri dominfo $VmName" -ForegroundColor White
            Write-Host "  2. Check logs: cat $vmStorageDir/errors.log" -ForegroundColor White
            Write-Host "  3. Try manual start: virsh -c $Uri start $VmName" -ForegroundColor White
            Write-Host "  4. View console: virsh -c $Uri console $VmName" -ForegroundColor White
            exit 1
        }
        
        if ($MonitorBoot -and -not (Test-CloudInitComplete -Name $VmName -StorageDir $vmStorageDir)) {
            throw "Cloud-init did not complete successfully. Inspect $vmStorageDir/console.log."
        }

        # Attach to console to view boot output
        Write-Host "`nAttaching to VM console (press Ctrl+] to disconnect)..." -ForegroundColor Cyan
        Write-Host "You should see boot output and cloud-init progress." -ForegroundColor Gray
        if (-not $NetworkName) {
            Write-Host "SSH after boot: ssh -p $SshPort $CloudInitUser@127.0.0.1" -ForegroundColor Gray
        }
        Write-Host ""
        
        # Attach to console - this will block until user disconnects
        # The console will show all boot output including GRUB and OS boot messages
        Write-Host "Connecting to console..." -ForegroundColor Green
        & virsh console $VmName
    } else {
        Write-ErrorLog "Failed to start VM: $startResult"
        Write-Host "`nTroubleshooting steps:" -ForegroundColor Yellow
        Write-Host "  1. Check VM definition: virsh -c $Uri dumpxml $VmName" -ForegroundColor White
        Write-Host "  2. Check logs: cat $vmStorageDir/errors.log" -ForegroundColor White
        Write-Host "  3. Try manual start: virsh -c $Uri start $VmName" -ForegroundColor White
        exit 1
    }
} else {
    Write-Host "`nTo start the VM and view console:" -ForegroundColor Yellow
    Write-Host "  virsh -c $Uri start $VmName" -ForegroundColor White
    Write-Host "  virsh -c $Uri console $VmName" -ForegroundColor White
}

# SSH Connection Instructions
Write-Host "`nSSH Connection Instructions:" -ForegroundColor Cyan
Write-Host "  After the VM boots, you can connect via SSH:" -ForegroundColor Gray
Write-Host ""
Write-Host "  1. Get the VM's IP address:" -ForegroundColor Yellow
Write-Host "     virsh -c $Uri domifaddr $VmName" -ForegroundColor White
Write-Host "     # Or check via console: ip addr show" -ForegroundColor Gray
Write-Host ""
Write-Host "  2. Connect via SSH:" -ForegroundColor Yellow
Write-Host "     ssh $CloudInitUser@<vm-ip-address>" -ForegroundColor White
Write-Host ""
Write-Host "  3. SSH Credentials:" -ForegroundColor Yellow
Write-Host "     Username: $CloudInitUser" -ForegroundColor White
Write-Host "     Authentication: SSH key from $SshPublicKeyPath" -ForegroundColor White
Write-Host ""
if (-not $NetworkName) {
    Write-Host "  Local SSH: ssh -p $SshPort $CloudInitUser@127.0.0.1" -ForegroundColor Gray
}
Write-Host "        Wait for cloud-init to complete before connecting via SSH." -ForegroundColor Gray

Write-Host "`nTo manage this VM, see VIRSH_COMMANDS.md" -ForegroundColor Yellow
Write-Log "Script completed successfully"

