# Ubuntu 26.04 from debootstrap

This builds an x86-64 Ubuntu 26.04 VM from Ubuntu packages, not a cloud image.
The GPT disk contains exactly two partitions: a 1 GiB FAT32 EFI System Partition
mounted at `/boot/efi`, and an LVM physical volume. The latter contains a thin
pool with an ext4 root logical volume. The EFI fallback loader is
systemd-boot; it loads a unified kernel image (UKI) on the EFI partition.
Dracut generates the initramfs and systemd-ukify builds a UKI with the kernel,
initramfs, and kernel command line.

## Host requirements

Ubuntu 26.04 and PowerShell 7. Install `debootstrap`,
`qemu-system-x86`, `qemu-utils`, `ovmf`, `dosfstools`, `e2fsprogs`,
`fdisk`, `util-linux`, `lvm2`, and `thin-provisioning-tools` using the host's
package manager. Building needs
sudo, loop devices, mount privileges, internet access and free disk space.
The builder creates and formats only a new temporary image file; never provide
an existing directory. The VM's final disk is a qcow2 image.

```bash
sudo pwsh -File ./debootstrap-vm/build.ps1 -VmDir "$HOME/vms/ubuntu-test"
pwsh -File ./debootstrap-vm/run.ps1 -VmDir "$HOME/vms/ubuntu-test"
```

The parent directory (`$HOME/vms` in this example) must already exist. The build
can take several minutes. It installs Ubuntu's current 26.04 virtual kernel and
systemd-boot packages, using the New Zealand FSMG Ubuntu mirror for the base,
updates, and security suites. The UKI is unsigned and Secure Boot must remain
disabled. The default OVMF firmware has Secure Boot disabled. The VM has user-mode NAT
internet access and exposes SSH on host loopback only:

```bash
ssh -p 2222 vm@127.0.0.1
```

The unstriped thin pool uses 80% of the volume group, leaving the remainder
free for expansion. Its root volume has the same virtual size as the pool.
The default 128 KiB thin-pool chunk is a starting point for mixed SSD workloads,
not a measured optimum. Set `-ThinPoolChunkKiB` to another multiple of 64
between 64 and 1048576 to compare choices. Monitor pool data and metadata usage
with `sudo lvs -a`; extend the pool before either fills. Snapshots and other
thin volumes share this capacity. To build the previous non-LVM layout instead,
pass `-RootLayout ext4`. The VM disk supports discard, allowing guest `fstrim`
to release unused thin-pool and qcow2 blocks.

Ubuntu's virtual kernel depends on a ZFS module package. The package is still
downloaded and registered, but a persistent dpkg path filter excludes its ZFS
kernel module files, including on future kernel installations.

Use a different SSH port with `-SshPort`. The test account is **`vm` / `vm`**
and has **passwordless sudo**. It works on the serial console and over SSH. An
SSH public key can also be added using `-SshPublicKeyPath /absolute/path/to/key.pub`.
These credentials are intentionally insecure: do not expose the VM to
untrusted networks, and remove the test account and its sudoers file before
shipping the image.
QEMU console output is serial. Cleanly shut down using `sudo poweroff` inside
the guest; `Ctrl+A`, then `X` forcibly terminates QEMU.

## Checkpoints

Snapshots are disk-only and must be taken with the VM stopped, preferably after
a clean guest shutdown. They are stored in the qcow2 file. A fresh build has
an `installed` checkpoint:

```bash
pwsh -File ./debootstrap-vm/snapshot.ps1 -VmDir "$HOME/vms/ubuntu-test" -Action list
pwsh -File ./debootstrap-vm/snapshot.ps1 -VmDir "$HOME/vms/ubuntu-test" -Action create -Name checkpoint1
pwsh -File ./debootstrap-vm/snapshot.ps1 -VmDir "$HOME/vms/ubuntu-test" -Action restore -Name checkpoint1
pwsh -File ./debootstrap-vm/snapshot.ps1 -VmDir "$HOME/vms/ubuntu-test" -Action delete -Name checkpoint1
```

Restoring discards changes made since the checkpoint. The scripts use an
exclusive lock to prevent starting the VM and modifying snapshots together.
UEFI variables are recreated from the OVMF template on each run, so snapshots
do not include persistent firmware settings. Firmware boots the fallback EFI
loader from the disk. Use matching `OVMF_CODE` and `OVMF_VARS` environment
variables to override the Ubuntu defaults.
If overriding them, ensure that Secure Boot is disabled in the chosen firmware.

Ubuntu's systemd-boot kernel hooks automatically create and remove versioned
UKIs when kernels are installed or removed. The configuration is in
`/etc/kernel/install.conf` and `/etc/kernel/cmdline`; ukify uses its packaged
`/usr/lib/kernel/uki.conf` defaults. systemd-boot selects the newest matching
`ubuntu-*.efi` entry, while older installed kernels remain available.
