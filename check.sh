#!/bin/bash

echo "=== Checking QEMU/KVM and Libvirt Installation ==="

# Check if packages are installed
echo ""
echo "Checking installed packages..."
packages_installed=true
if dpkg -l | grep -q "^ii.*qemu-kvm"; then
    echo "✓ QEMU/KVM packages are installed"
else
    echo "✗ QEMU/KVM packages are not installed"
    packages_installed=false
fi

if dpkg -l | grep -q "^ii.*libvirt-daemon"; then
    echo "✓ Libvirt packages are installed"
else
    echo "✗ Libvirt packages are not installed"
    packages_installed=false
fi

# Check KVM support
echo ""
echo "Checking KVM support..."
if [ -c /dev/kvm ]; then
    echo "✓ /dev/kvm exists"
else
    echo "✗ /dev/kvm not found"
fi

# Check libvirt service (only if packages are installed)
if [ "$packages_installed" = true ]; then
    echo ""
    echo "Checking libvirt service..."
    if systemctl is-active --quiet libvirtd 2>/dev/null || sudo systemctl is-active --quiet libvirtd 2>/dev/null; then
        echo "✓ libvirtd is running"
    else
        echo "✗ libvirtd is not running"
        if ! systemctl list-unit-files | grep -q libvirtd; then
            echo "  (Service may not be enabled)"
        fi
    fi
fi

# Check user groups
echo ""
echo "Checking user groups..."
if getent group libvirt >/dev/null 2>&1; then
    if id -nG | grep -q libvirt; then
        echo "✓ User is in libvirt group"
    else
        # Check if user is actually in the group (may need logout/login)
        if getent group libvirt | grep -q "$USER"; then
            echo "⚠ User is in libvirt group but session not updated"
            echo "  (Restart WSL2: wsl --shutdown && wsl)"
        else
            echo "⚠ User is not in libvirt group"
            echo "  (Run install.sh and restart WSL2)"
        fi
    fi
else
    if [ "$packages_installed" = true ]; then
        echo "⚠ libvirt group does not exist (packages may not be fully installed)"
    else
        echo "⚠ libvirt group does not exist (packages not installed)"
    fi
fi

if getent group kvm >/dev/null 2>&1; then
    if id -nG | grep -q kvm; then
        echo "✓ User is in kvm group"
    else
        # Check if user is actually in the group (may need logout/login)
        if getent group kvm | grep -q "$USER"; then
            echo "⚠ User is in kvm group but session not updated"
            echo "  (Restart WSL2: wsl --shutdown && wsl)"
        else
            echo "⚠ User is not in kvm group"
            echo "  (Run install.sh and restart WSL2)"
        fi
    fi
else
    if [ "$packages_installed" = true ]; then
        echo "⚠ kvm group does not exist (packages may not be fully installed)"
    else
        echo "⚠ kvm group does not exist (packages not installed)"
    fi
fi

# Check nested virtualization
echo ""
echo "Checking nested virtualization..."
if [ -f /sys/module/kvm_intel/parameters/nested ]; then
    nested=$(cat /sys/module/kvm_intel/parameters/nested)
    if [ "$nested" = "Y" ] || [ "$nested" = "1" ]; then
        echo "✓ Nested virtualization is enabled"
    else
        echo "✗ Nested virtualization is not enabled"
    fi
else
    echo "⚠ Cannot check nested virtualization status"
fi

# Check if virsh is available
echo ""
echo "Checking virsh command..."
if command -v virsh >/dev/null 2>&1; then
    echo "✓ virsh is available"
else
    echo "✗ virsh is not available"
fi

# Additional verification commands
if [ "$packages_installed" = true ]; then
    echo ""
    echo "=== Additional Verification ==="
    echo ""
    echo "To list VMs, run:"
    echo "  virsh list --all"
    echo ""
    echo "To validate host configuration, run:"
    echo "  virt-host-validate"
    echo ""
    echo "To start virt-manager GUI (if you have X11 forwarding):"
    echo "  virt-manager"
fi

