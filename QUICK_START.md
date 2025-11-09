# Quick Start Guide - Ubuntu VM Creation

## Prerequisites

Make sure you have the required tools installed:
```bash
sudo apt install libvirt-clients qemu-utils xorriso cloud-image-utils
```

## Basic Usage

### 1. Create VM with Ubuntu Cloud Image (Recommended - Fully Unattended)

This is the fastest and most reliable method. It downloads Ubuntu Cloud Image and sets it up automatically:

```bash
cd /home/dmitriy/src/vm-console
pwsh ./create-ubuntu-vm.ps1 -UseCloudImage -DownloadIso -AutoStart
```

**What this does:**
- Downloads Ubuntu Server 24.04 Cloud Image (~600MB)
- Creates VM with cloud-init configuration
- Automatically starts the VM
- Sets up WSL2-friendly NAT network
- Default user: `ubuntu` / password: `ubuntu`

### 2. Create VM with Custom Name and Configuration

```bash
pwsh ./create-ubuntu-vm.ps1 \
  -VmName my-ubuntu-vm \
  -UseCloudImage \
  -DownloadIso \
  -AutoStart \
  -Memory 4G \
  -CpuCount 4 \
  -DiskSize 40G \
  -CloudInitUser admin \
  -CloudInitPassword mypassword
```

### 3. Create VM and Monitor Cloud-init Completion

```bash
pwsh ./create-ubuntu-vm.ps1 \
  -UseCloudImage \
  -DownloadIso \
  -AutoStart \
  -MonitorBoot \
  -BootTimeout 120 \
  -CloudInitTimeout 600
```

**What this does:**
- Creates and starts VM
- Monitors boot progress
- Waits for cloud-init to complete
- Shows success/failure status

### 4. Create VM Without Auto-start

```bash
pwsh ./create-ubuntu-vm.ps1 -UseCloudImage -DownloadIso
```

Then manually start it:
```bash
virsh start ubuntu-server-vm
virsh console ubuntu-server-vm
```

### 5. Create VM with Existing Cloud Image

If you already have the cloud image downloaded:

```bash
pwsh ./create-ubuntu-vm.ps1 -UseCloudImage
```

The script will find and use the existing image.

## Managing VMs

### List all VMs
```bash
virsh list --all
```

### Start a VM
```bash
virsh start <vm-name>
```

### Connect to VM console
```bash
virsh console <vm-name>
```
Press `Ctrl+]` to exit the console.

### Stop a VM
```bash
virsh shutdown <vm-name>
```

### Force stop a VM
```bash
virsh destroy <vm-name>
```

### Delete a VM
```bash
virsh undefine <vm-name> --nvram
```

### View VM information
```bash
virsh dominfo <vm-name>
```

### View VM configuration
```bash
virsh dumpxml <vm-name>
```

## Network Information

The script automatically creates a WSL2-friendly NAT network:
- **Network name:** `wsl2-vmnet`
- **Bridge:** `virbr1`
- **Subnet:** `192.168.100.0/24`
- **Gateway:** `192.168.100.1`
- **DHCP Range:** `192.168.100.2` - `192.168.100.254`

VMs will automatically get IP addresses from this range and can access the internet through WSL2's NAT.

## View Logs

Each VM has its own log directory:
```bash
# View script logs
cat /tmp/libvirt-ubuntu-vms/<vm-name>/script.log

# View errors
cat /tmp/libvirt-ubuntu-vms/<vm-name>/errors.log

# View console output (if monitoring was enabled)
cat /tmp/libvirt-ubuntu-vms/<vm-name>/console.log
```

## Example Workflow

1. **Create and start a VM:**
   ```bash
   pwsh ./create-ubuntu-vm.ps1 -VmName test-vm -UseCloudImage -DownloadIso -AutoStart
   ```

2. **Connect to console:**
   ```bash
   virsh console test-vm
   ```

3. **Login:**
   - Username: `ubuntu` (or your custom user)
   - Password: `ubuntu` (or your custom password)

4. **Check network:**
   ```bash
   # Inside the VM
   ip addr show
   ping 8.8.8.8
   ```

5. **Stop the VM:**
   ```bash
   virsh shutdown test-vm
   ```

6. **Delete the VM:**
   ```bash
   virsh destroy test-vm
   virsh undefine test-vm --nvram
   rm -rf /tmp/libvirt-ubuntu-vms/test-vm
   ```

## Troubleshooting

### VM won't start
```bash
# Check VM state
virsh dominfo <vm-name>

# Check logs
cat /tmp/libvirt-ubuntu-vms/<vm-name>/errors.log

# Try manual start
virsh start <vm-name>
```

### Network issues
```bash
# Check network status
virsh net-list --all
virsh net-info wsl2-vmnet

# Check bridge
ip addr show virbr1
```

### Console not working
```bash
# Try with force flag
virsh console <vm-name> --force
```

## Script Parameters

| Parameter | Description | Default |
|-----------|-------------|---------|
| `-VmName` | VM name | `ubuntu-server-vm` |
| `-Memory` | Memory size | `2G` |
| `-CpuCount` | Number of CPUs | `2` |
| `-DiskSize` | Disk size | `20G` |
| `-UbuntuVersion` | Ubuntu version | `24.04` |
| `-CloudInitUser` | Cloud-init username | `ubuntu` |
| `-CloudInitPassword` | Cloud-init password | `ubuntu` |
| `-UseCloudImage` | Use Ubuntu Cloud Image | `false` |
| `-DownloadIso` | Download ISO/Image | `false` |
| `-AutoStart` | Auto-start VM | `false` |
| `-MonitorBoot` | Monitor cloud-init | `false` |
| `-BootTimeout` | Boot timeout (seconds) | `300` |
| `-CloudInitTimeout` | Cloud-init timeout (seconds) | `600` |
| `-Force` | Overwrite existing VM | `false` |

