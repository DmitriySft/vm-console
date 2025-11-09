# Manual Testing Commands for EFI Shell VMs

This document provides step-by-step PowerShell commands to manually test and interact with EFI Shell VMs.

## Step 1: Create a VM

Create a test VM with EFI Shell support:

```powershell
./create-efi-shell-vm.ps1 -VmName "my-test-vm" -Memory "512M" -CpuCount 1
```

Or with more resources:

```powershell
./create-efi-shell-vm.ps1 -VmName "my-test-vm" -Memory "1G" -CpuCount 2
```

## Step 2: Verify VM was Created

Check that the VM exists:

```powershell
virsh list --all
```

You should see your VM in the list (status: "shut off").

## Step 3: Start VM with Console

Start the VM and connect to console immediately:

```powershell
virsh start my-test-vm --console
```

**Note**: This will start the VM and connect you to the serial console. You'll see the EFI boot menu.

### Alternative: Start VM Separately

If you want to start the VM first, then connect to console separately:

```powershell
# Start the VM
virsh start my-test-vm

# Wait a moment for it to boot, then connect to console
virsh console my-test-vm
```

## Step 4: Interact with EFI Setup

Once connected to the console, you can:

- **Navigate**: Use arrow keys (↑ ↓ ← →)
- **Select**: Press `Enter`
- **Go Back**: Press `ESC`
- **Exit Console**: Press `Ctrl+]` (or `Ctrl+5` on some terminals)

### EFI Menu Options

You'll typically see:
- Boot Manager
- Device Manager
- Boot Maintenance Manager
- Continue
- Reset
- Shutdown

### Exploring EFI Shell (if available)

If EFI Shell is available, you can:
- Type commands like `help` to see available commands
- Navigate with `fs0:`, `fs1:`, etc. for file systems
- Use `ls` to list files
- Use `exit` to return to EFI menu

## Step 5: Stop the VM

### Graceful Shutdown

From within the EFI menu:
- Navigate to "Shutdown" or "Reset" and select it

Or from PowerShell:

```powershell
virsh shutdown my-test-vm
```

### Force Stop

If graceful shutdown doesn't work:

```powershell
virsh destroy my-test-vm
```

## Step 6: Clean Up

Delete the VM when done testing:

```powershell
./delete-efi-shell-vm.ps1 -VmName "my-test-vm"
```

Or manually:

```powershell
# Stop if running
virsh destroy my-test-vm

# Undefine VM
virsh undefine my-test-vm --nvram

# Remove storage (optional)
Remove-Item -Recurse -Force /tmp/libvirt-efi-shell-vms/my-test-vm
```

## Complete Test Sequence

Here's a complete sequence you can copy-paste:

```powershell
# 1. Create VM
./create-efi-shell-vm.ps1 -VmName "test-vm" -Memory "512M" -CpuCount 1

# 2. Start with console (interactive - you'll see EFI menu)
virsh start test-vm --console

# 3. When done exploring, exit console with Ctrl+]
# Then stop the VM
virsh destroy test-vm

# 4. Clean up
./delete-efi-shell-vm.ps1 -VmName "test-vm"
```

## Advanced: Start VM in Background and Connect Later

If you want to start the VM and connect to console later:

```powershell
# Start VM in background
virsh start test-vm

# Check status
virsh dominfo test-vm | grep State

# Connect to console when ready
virsh console test-vm

# Exit console: Ctrl+]
```

## Advanced: View VM Output Without Console

You can also view VM serial output:

```powershell
# Start VM
virsh start test-vm

# View serial console output
virsh console test-vm --force
```

## Troubleshooting Console Connection

If console doesn't work:

```powershell
# Try with force flag
virsh console test-vm --force

# Check VM configuration
virsh dumpxml test-vm | grep -A 10 console

# Check if VM is running
virsh list
```

## Tips for EFI Exploration

1. **Take Screenshots**: Use your terminal's screenshot feature to capture EFI menu screens
2. **Explore Boot Options**: Check out "Boot Manager" to see available boot devices
3. **Device Manager**: Explore hardware configuration in "Device Manager"
4. **Boot Maintenance**: Check "Boot Maintenance Manager" for advanced options
5. **EFI Shell Commands**: If EFI Shell is available, try:
   - `help` - Show all commands
   - `map` - Show device mappings
   - `drivers` - List loaded drivers
   - `devices` - Show device tree

## Example: Full Interactive Session

```powershell
# Create and start VM
./create-efi-shell-vm.ps1 -VmName "playground" -Memory "1G" -CpuCount 2
virsh start playground --console

# Now you're in the EFI menu - explore!
# Use arrow keys, Enter, ESC
# When done: Ctrl+] to exit console

# Stop and clean up
virsh destroy playground
./delete-efi-shell-vm.ps1 -VmName "playground"
```

