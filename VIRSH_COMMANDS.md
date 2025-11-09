# Virsh Commands for EFI Shell VMs

This document provides utility commands and instructions for managing EFI Shell VMs created with `create-efi-shell-vm.ps1`.

## Creating a VM

Create a new EFI Shell VM:

```powershell
./create-efi-shell-vm.ps1 -VmName "my-efi-vm" -Memory "1G" -CpuCount 2
```

### Parameters

- `-VmName`: Name of the VM (default: `efi-shell-vm`)
- `-Memory`: Memory size, e.g., `512M`, `1G` (default: `512M`)
- `-CpuCount`: Number of CPUs (default: `1`)
- `-OvmfPath`: Path to OVMF firmware file (optional, auto-detected)
- `-EfiShellPath`: Path to EFI Shell file (optional, auto-detected)
- `-StorageDir`: Directory for VM storage (default: `/tmp/libvirt-efi-shell-vms`)
- `-Force`: Overwrite existing VM if it exists

### Examples

```powershell
# Create a basic VM with default settings
./create-efi-shell-vm.ps1

# Create a VM with custom name and resources
./create-efi-shell-vm.ps1 -VmName "test-vm" -Memory "2G" -CpuCount 4

# Create a VM with custom OVMF and EFI Shell paths
./create-efi-shell-vm.ps1 -OvmfPath "/path/to/OVMF.fd" -EfiShellPath "/path/to/Shell.efi"

# Overwrite an existing VM
./create-efi-shell-vm.ps1 -VmName "existing-vm" -Force
```

## Listing VMs

List all VMs (including stopped ones):

```bash
virsh list --all
```

List only running VMs:

```bash
virsh list
```

List only EFI Shell VMs (filter by name pattern):

```bash
virsh list --all | grep -E "efi-shell|Name"
```

## Starting a VM

Start a VM:

```bash
virsh start <vm-name>
```

Start a VM and connect to console immediately:

```bash
virsh start <vm-name> --console
```

Example:

```bash
virsh start efi-shell-vm --console
```

## Stopping a VM

### Graceful Shutdown

Request graceful shutdown:

```bash
virsh shutdown <vm-name>
```

Force shutdown (if graceful doesn't work):

```bash
virsh destroy <vm-name>
```

### Difference

- `shutdown`: Sends ACPI shutdown signal (graceful)
- `destroy`: Forcefully stops the VM (like unplugging power)

## Connecting to Console

### Serial Console

Connect to the VM's serial console:

```bash
virsh console <vm-name>
```

To exit the console, press `Ctrl+]` (or `Ctrl+5` on some terminals).

### Enable Console on Boot

To automatically connect to console when starting:

```bash
virsh start <vm-name> --console
```

### Console Settings

If console doesn't work, you may need to enable it in the VM:

```bash
# Edit VM configuration
virsh edit <vm-name>

# Look for the console section and ensure it's configured correctly
```

## Viewing VM Information

### Basic Info

View VM details:

```bash
virsh dominfo <vm-name>
```

### Full Configuration

View full XML configuration:

```bash
virsh dumpxml <vm-name>
```

Save configuration to file:

```bash
virsh dumpxml <vm-name> > vm-config.xml
```

### Status

Check if VM is running:

```bash
virsh dominfo <vm-name> | grep State
```

## Modifying VM Configuration

### Edit Configuration

Edit VM configuration interactively:

```bash
virsh edit <vm-name>
```

This opens the XML in your default editor. After saving, the changes are applied automatically.

### Common Modifications

#### Change Memory

```bash
virsh setmem <vm-name> <size> --config
# Example: virsh setmem efi-shell-vm 1G --config
```

#### Change CPU Count

```bash
virsh setvcpus <vm-name> <count> --config
# Example: virsh setvcpus efi-shell-vm 2 --config
```

Note: Use `--config` for persistent changes, or `--live` for temporary changes to running VMs.

## Deleting a VM

### Using the Delete Script (Recommended)

Use the provided PowerShell script to delete a VM:

```powershell
./delete-efi-shell-vm.ps1 -VmName <vm-name>
```

To keep the storage directory:

```powershell
./delete-efi-shell-vm.ps1 -VmName <vm-name> -KeepStorage
```

### Manual Deletion

#### Step 1: Stop the VM

If the VM is running, stop it first:

```bash
virsh destroy <vm-name>
```

#### Step 2: Undefine the VM

Remove the VM definition (with NVRAM):

```bash
virsh undefine <vm-name> --nvram
```

#### Step 3: Clean Up Storage (Optional)

The VM storage is located in `/tmp/libvirt-efi-shell-vms/<vm-name>/`. To remove it:

```bash
rm -rf /tmp/libvirt-efi-shell-vms/<vm-name>
```

Or remove all EFI Shell VM storage:

```bash
rm -rf /tmp/libvirt-efi-shell-vms
```

## Monitoring and Logs

### View VM Logs

View libvirt logs for the VM:

```bash
# System logs
sudo journalctl -u libvirtd -f

# VM-specific logs (if available)
virsh dumpxml <vm-name> | grep -i log
```

### Monitor Resource Usage

Monitor CPU and memory usage:

```bash
virsh dominfo <vm-name>
```

## Troubleshooting

### VM Won't Start

1. Check if libvirt service is running:
   ```bash
   sudo systemctl status libvirtd
   ```

2. Check VM configuration:
   ```bash
   virsh validate <vm-name>
   ```

3. Check for errors:
   ```bash
   virsh start <vm-name> --console
   ```

### Console Not Working

1. Ensure console is configured in VM XML:
   ```bash
   virsh dumpxml <vm-name> | grep -A 5 console
   ```

2. Try connecting with explicit serial:
   ```bash
   virsh console <vm-name> --force
   ```

### EFI Shell Not Booting

1. Verify EFI Shell file exists:
   ```bash
   ls -la /tmp/libvirt-efi-shell-vms/<vm-name>/fat/EFI/BOOT/
   ```

2. Check OVMF and NVRAM files:
   ```bash
   virsh dumpxml <vm-name> | grep -E "loader|nvram"
   ```

3. Try recreating the VM with `-Force` flag.

## Quick Reference

| Action | Command |
|--------|---------|
| Create VM | `./create-efi-shell-vm.ps1 -VmName "name"` |
| List VMs | `virsh list --all` |
| Start VM | `virsh start <vm-name>` |
| Start with console | `virsh start <vm-name> --console` |
| Connect console | `virsh console <vm-name>` |
| Stop VM | `virsh shutdown <vm-name>` |
| Force stop | `virsh destroy <vm-name>` |
| View info | `virsh dominfo <vm-name>` |
| View config | `virsh dumpxml <vm-name>` |
| Edit config | `virsh edit <vm-name>` |
| Delete VM | `./delete-efi-shell-vm.ps1 -VmName <vm-name>` or `virsh undefine <vm-name>` |

## Notes

- VMs are stored in `/tmp/libvirt-efi-shell-vms/<vm-name>/`
- Each VM has its own NVRAM file and FAT disk
- Console access requires proper serial configuration
- Use `Ctrl+]` to exit console sessions
- Changes made with `--config` flag persist across reboots
- Changes made with `--live` flag are temporary and lost on VM restart

