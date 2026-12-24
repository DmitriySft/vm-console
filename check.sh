#!/usr/bin/env bash
set -u

for cmd in pwsh qemu-system-x86_64 qemu-img virsh mkfs.vfat mcopy cloud-localds gpgv passt; do
    if command -v "$cmd" >/dev/null 2>&1; then
        printf 'OK      %s\n' "$cmd"
    else
        printf 'MISSING %s\n' "$cmd"
    fi
done
for file in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_VARS_4M.fd \
    /usr/share/efi-shell-x64/shellx64.efi; do
    if [ -r "$file" ]; then printf 'OK      %s\n' "$file"; else printf 'MISSING %s\n' "$file"; fi
done
if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
    echo 'OK      KVM access'
else
    echo 'NOTICE  KVM unavailable; the direct EFI runner can use software emulation'
fi
for uri in qemu:///session qemu:///system; do
    if virsh -c "$uri" list --all >/dev/null 2>&1; then
        printf 'OK      %s\n' "$uri"
    else
        printf 'NOTICE  %s not accessible from this process\n' "$uri"
    fi
done
