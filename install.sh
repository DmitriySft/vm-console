#!/usr/bin/env bash
set -euo pipefail

# Install dependencies only; host networking, groups and services are managed separately.
sudo apt-get update
sudo apt-get install -y qemu-system-x86 qemu-utils ovmf efi-shell-x64 \
    libvirt-daemon-system libvirt-clients dosfstools mtools \
    cloud-image-utils ubuntu-cloudimage-keyring ubuntu-keyring passt

echo "Dependencies installed. Use ./check.sh to inspect host access."
echo "For system libvirt or KVM access, update group membership and start a fresh login session if needed."
