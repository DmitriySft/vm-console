# QEMU/KVM and Libvirt for WSL2

## Installation

Run the installation script:

```bash
./install.sh
```

## Verification

After installation (and restarting WSL2 if needed), check the installation:

```bash
./check.sh
```

**Note**: You may need to restart WSL2 after installation for group changes to take effect:
```bash
# In Windows PowerShell/CMD:
wsl --shutdown
wsl
```
