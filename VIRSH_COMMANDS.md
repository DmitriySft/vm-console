# Managing libvirt VMs

Use the same URI used during creation (`qemu:///session` by default):

```bash
virsh -c qemu:///session list --all
virsh -c qemu:///session start efi-playground --console
virsh -c qemu:///session console efi-playground
virsh -c qemu:///session shutdown efi-playground
virsh -c qemu:///session destroy efi-playground  # force stop
virsh -c qemu:///session dumpxml efi-playground
```

Ctrl+] disconnects from a serial console without stopping the VM. Avoid
multiple simultaneous writers. `shutdown` depends on guest support; `destroy`
immediately powers the guest off.

Remove managed VMs with `delete-efi-shell-vm.ps1` or `delete-ubuntu-vm.ps1`;
pass the same `-Uri` and `-StorageDir` used at creation. `-Force` on creation
replaces only tool-owned storage and its matching VM, with confirmation.
