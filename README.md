# VM console playground

Linux x86-64 scripts for an interactive UEFI Shell or an Ubuntu cloud VM using
QEMU and libvirt. Ubuntu defaults to 26.04 LTS. PowerShell 7 is required.

Install host packages with `./install.sh` or manage them separately; run
`./check.sh` to inspect prerequisites. Installation does not change host
groups, networking, kernel settings, or services. For system libvirt or KVM,
access may require a new login after an administrator updates group membership.

## Quick EFI console

```bash
pwsh -File ./run-efi-shell.ps1
```

QEMU runs in the foreground. The terminal can be shared with a collaborator;
only one party should type at a time. Stop QEMU with Ctrl+C. Temporary firmware
state is isolated per run. KVM is used when available; otherwise QEMU falls
back to slower software emulation. Use `-Acceleration kvm` to require KVM.
`-ConsoleLog /path/to/new.log` optionally captures serial output, which may
contain sensitive data. Protect and delete the log as appropriate.

For managed EFI and Ubuntu VMs see [QUICK_START.md](QUICK_START.md). The managed
scripts default to `qemu:///session`, not the system connection shown in many
virt-manager setups; pass `-Uri qemu:///system` explicitly to use that connection.
System QEMU must have access to the chosen storage directory.

Run the local checks in [TEST_COMMANDS.md](TEST_COMMANDS.md).
