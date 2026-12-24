# Quick start

## Managed EFI Shell

```bash
pwsh -File ./create-efi-shell-vm.ps1 -VmName efi-playground
virsh -c qemu:///session start efi-playground --console
```

Disconnect with Ctrl+]. Stop the VM with
`virsh -c qemu:///session destroy efi-playground`. EFI shell media is a real FAT image populated with `mtools`
without sudo or loop mounts. Firmware is selected by libvirt. The default
Ubuntu package is `efi-shell-x64`; use `-EfiShellPath` for another shell.

```bash
pwsh -File ./delete-efi-shell-vm.ps1 -VmName efi-playground
```

Deletion and `-Force` replacement require confirmation and an ownership marker
whose UUID matches the libvirt domain. `-KeepStorage` retains storage. Existing
VMs from older scripts are not automatically adopted or deleted.

## Ubuntu 26.04 cloud image

Create an SSH key first if necessary (`ssh-keygen -t ed25519`), then:

```bash
pwsh -File ./create-ubuntu-vm.ps1 -DownloadIso -AutoStart -MonitorBoot
```

`-DownloadIso` retains its historical name but downloads the cloud image by
default. Downloads are checked against Canonical's signed SHA256SUMS using the
installed Ubuntu cloud-image keyring. Locally supplied or previously cached
images are trusted as-is: verify them independently before use. Supply a local
cloud image explicitly with `-CloudImagePath /absolute/path/to/image.img`.

The guest account defaults to `vmuser`, accepts `~/.ssh/id_ed25519.pub`, and
has no password or sudo access by default. Set `-SshPublicKeyPath` to use
another public key. `-PasswordlessSudo` explicitly grants that account
passwordless administrative access. To use an interactive installer instead,
pass `-UbuntuIsoPath /absolute/path/to/verified.iso`; the installer is not
automated and `-MonitorBoot` applies only to cloud images.

With `-AutoStart`, the script connects to the serial console; disconnect with
Ctrl+]. `-MonitorBoot` first waits for a cloud-init completion message in
`console.log`, which can contain sensitive guest output. A running libvirt VM
alone does not prove that the guest booted successfully.

Remove a managed Ubuntu VM with
`pwsh -File ./delete-ubuntu-vm.ps1 -VmName ubuntu-server-vm`. Deletion uses
the same ownership checks and confirmation as the EFI VM.

The default `passt` user-mode network forwards host `127.0.0.1:2222` to guest
SSH: `ssh -p 2222 vmuser@127.0.0.1`. Set `-SshPort` to a free port for another
VM. Pass `-NetworkName default` (with a configured and active libvirt network)
to use a libvirt NAT network instead; no SSH port is forwarded in that mode.
Manage network setup separately; no host network is created by the script.

## Storage and management

The default storage roots are `~/.local/share/vm-console/efi` and
`~/.local/share/vm-console/ubuntu`. Use `-StorageDir` and `-Uri` consistently
for creation and management. VM directories are private to the creating user.
For system libvirt, grant its QEMU user access to the chosen directory and its
parents before starting the VM. Temporary or unowned directories are never
adopted automatically. See [VIRSH_COMMANDS.md](VIRSH_COMMANDS.md).
