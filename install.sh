#!/bin/bash
set -e

echo "=== Installing QEMU/KVM and Libvirt in WSL2 ==="

# Update package list
echo "Updating package list..."
sudo apt update

# Install QEMU/KVM packages
echo "Installing QEMU/KVM packages..."
sudo apt install -y qemu-kvm qemu-system-x86 qemu-utils \
    libvirt-daemon-system libvirt-clients \
    bridge-utils virt-manager virt-viewer \
    libguestfs-tools libosinfo-bin \
    ebtables dnsmasq

# Add user to libvirt and kvm groups
echo "Adding user to libvirt and kvm groups..."
sudo usermod -aG libvirt $USER
sudo usermod -aG kvm $USER

# Configure libvirt
echo "Configuring libvirt..."

# Enable nested virtualization if not already enabled
if [ -f /sys/module/kvm_intel/parameters/nested ]; then
    if [ "$(cat /sys/module/kvm_intel/parameters/nested)" != "Y" ]; then
        echo "Enabling nested virtualization..."
        echo "options kvm_intel nested=1" | sudo tee /etc/modprobe.d/kvm.conf
        echo "options kvm nested=1" | sudo tee -a /etc/modprobe.d/kvm.conf
    fi
fi

# Start and enable libvirt services
echo "Starting libvirt services..."
sudo systemctl enable libvirtd
sudo systemctl start libvirtd

echo ""
echo "=== Installation Complete ==="
echo ""
echo "IMPORTANT: You may need to log out and log back in (or restart WSL2) for group changes to take effect."
echo ""
echo "Run ./check.sh to verify the installation."

