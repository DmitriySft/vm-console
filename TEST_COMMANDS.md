# Checks

```bash
pwsh -NoProfile -File ./tests/checks.ps1
pwsh -NoProfile -File ./run-efi-shell.ps1 -Timeout 30
```

The second command boots the actual EFI Shell and stops QEMU after 30 seconds.
The first tests parsing and lifecycle safety without altering libvirt VMs.
Managed VM and Ubuntu provisioning need libvirt access, available storage, and
the packages listed in `install.sh`; a full Ubuntu boot also downloads a large
image and requires network access.
