param(
    [Parameter(Mandatory)]
    [string]$VmDir,
    [string]$SshPublicKeyPath = '',
    [switch]$MountNamespace
)

$ErrorActionPreference = 'Stop'
function Invoke-Tool {
    param([string]$Command, [string[]]$Arguments)
    & $Command @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Command failed with exit code $LASTEXITCODE" }
}

if (-not $IsLinux -or (& id -u) -ne '0') {
    throw 'Run this script as root using sudo pwsh -File.'
}
if (-not $MountNamespace) {
    $buildArgs = @('-NoProfile', '-File', $PSCommandPath, '-VmDir', $VmDir, '-MountNamespace')
    if ($SshPublicKeyPath) { $buildArgs += @('-SshPublicKeyPath', $SshPublicKeyPath) }
    & unshare --mount --propagation private (Get-Command pwsh).Source @buildArgs
    exit $LASTEXITCODE
}
if (-not [IO.Path]::IsPathFullyQualified($VmDir) -or
    ($SshPublicKeyPath -and -not [IO.Path]::IsPathFullyQualified($SshPublicKeyPath))) {
    throw 'VM directory and optional SSH public key must be absolute paths.'
}
$VmDir = [IO.Path]::GetFullPath($VmDir).TrimEnd('/')
if (-not $VmDir -or (Test-Path -LiteralPath $VmDir) -or
    (Get-Item -LiteralPath $VmDir -Force -ErrorAction SilentlyContinue)) {
    throw 'VM directory must be a new, non-root path.'
}
$key = ''
if ($SshPublicKeyPath) {
    if (-not (Test-Path -LiteralPath $SshPublicKeyPath -PathType Leaf)) {
        throw "SSH public key not found: $SshPublicKeyPath"
    }
    $key = (Get-Content -LiteralPath $SshPublicKeyPath -Raw).Trim()
    if ($key -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)) [A-Za-z0-9+/=]+(?: [^\r\n]*)?$') {
        throw 'Expected a single OpenSSH public key.'
    }
}
foreach ($command in @('debootstrap', 'qemu-img', 'sfdisk', 'losetup', 'mkfs.vfat',
        'mkfs.ext4', 'blkid', 'mount', 'umount', 'mountpoint', 'chroot', 'systemctl', 'unshare')) {
    if (-not (Get-Command $command -ErrorAction SilentlyContinue)) { throw "Missing command: $command" }
}

& /usr/bin/mkdir -m 700 -- $VmDir
if ($LASTEXITCODE -ne 0) { throw "Could not create VM directory: $VmDir" }
$VmDir = (Resolve-Path -LiteralPath $VmDir).Path
$work = Join-Path $VmDir ".build-$([guid]::NewGuid())"
$root = Join-Path $work 'root'
$raw = Join-Path $work 'disk.raw'
$image = Join-Path $VmDir 'disk.qcow2'
$loop = $null
$completed = $false
try {
    $null = New-Item -ItemType Directory -Path $root -Force
    Invoke-Tool truncate @('-s', '12G', $raw)
    @'
label: gpt
size=1G, type=U
type=L
'@ | & sfdisk $raw
    if ($LASTEXITCODE -ne 0) { throw 'Failed to partition the temporary disk image.' }
    $loop = (& losetup --find --show --partscan $raw | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or -not $loop) { throw 'Failed to attach the temporary disk image.' }
    for ($i = 0; $i -lt 50; $i++) {
        if ((Test-Path "${loop}p1") -and (Test-Path "${loop}p2")) { break }
        Start-Sleep -Milliseconds 100
    }
    if (-not (Test-Path "${loop}p1") -or -not (Test-Path "${loop}p2")) {
        throw 'Loop partitions are not available.'
    }
    Invoke-Tool mkfs.vfat @('-F', '32', '-n', 'EFI', "${loop}p1")
    Invoke-Tool mkfs.ext4 @('-F', '-L', 'root', "${loop}p2")
    $rootUuid = (& blkid -s UUID -o value "${loop}p2" | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or -not $rootUuid) { throw 'Could not read ext4 UUID.' }
    $efiUuid = (& blkid -s UUID -o value "${loop}p1" | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or -not $efiUuid) { throw 'Could not read EFI filesystem UUID.' }
    Invoke-Tool mount @("${loop}p2", $root)
    $null = New-Item -ItemType Directory -Path "$root/boot/efi" -Force
    Invoke-Tool mount @("${loop}p1", "$root/boot/efi")
    Invoke-Tool debootstrap @('--arch=amd64', '--variant=minbase', '--include=ca-certificates',
        'resolute', $root, 'https://mirror.fsmg.org.nz/ubuntu/')

    @'
deb https://mirror.fsmg.org.nz/ubuntu resolute main universe
deb https://mirror.fsmg.org.nz/ubuntu resolute-updates main universe
deb https://mirror.fsmg.org.nz/ubuntu resolute-security main universe
'@ | Set-Content -LiteralPath "$root/etc/apt/sources.list"
    Remove-Item -LiteralPath "$root/etc/resolv.conf" -Force -ErrorAction SilentlyContinue
    Invoke-Tool cp @('-L', '/etc/resolv.conf', "$root/etc/resolv.conf")
    Invoke-Tool mount @('--rbind', '/dev', "$root/dev")
    Invoke-Tool mount @('--make-rslave', "$root/dev")
    Invoke-Tool mount @('-t', 'proc', 'proc', "$root/proc")
    Invoke-Tool mount @('--rbind', '/sys', "$root/sys")
    Invoke-Tool mount @('--make-rslave', "$root/sys")
    if (Test-Path -LiteralPath "$root/sys/firmware/efi/efivars" -PathType Container) {
        # Package hooks must not modify the host's firmware variables.
        Invoke-Tool mount @('-t', 'tmpfs', '-o', 'ro,mode=000', 'tmpfs', "$root/sys/firmware/efi/efivars")
    }
    @("UUID=$rootUuid / ext4 defaults 0 1", "UUID=$efiUuid /boot/efi vfat umask=0077 0 2") |
        Set-Content -LiteralPath "$root/etc/fstab"
    $null = New-Item -ItemType Directory -Path "$root/etc/kernel" -Force
    @('layout=uki', 'initrd_generator=dracut', 'uki_generator=ukify', 'BOOT_ROOT=/boot/efi') |
        Set-Content -LiteralPath "$root/etc/kernel/install.conf"
    'ubuntu' | Set-Content -LiteralPath "$root/etc/kernel/entry-token"
    "root=UUID=$rootUuid rw console=tty0 console=ttyS0,115200" |
        Set-Content -LiteralPath "$root/etc/kernel/cmdline"
    'path-exclude=/usr/lib/modules/*/ubuntu/dkms/zfs/*' |
        Set-Content -LiteralPath "$root/etc/dpkg/dpkg.cfg.d/99-exclude-zfs"
    # Prevent package installation from starting services on the host.
    "#!/bin/sh`nexit 101`n" | Set-Content -LiteralPath "$root/usr/sbin/policy-rc.d" -NoNewline
    Invoke-Tool chmod @('755', "$root/usr/sbin/policy-rc.d")
    Invoke-Tool chroot @($root, 'env', 'DEBIAN_FRONTEND=noninteractive', 'apt-get', 'update')
    Invoke-Tool chroot @($root, 'env', 'DEBIAN_FRONTEND=noninteractive', 'apt-get', 'install', '-y',
        '--no-install-recommends', 'dracut', 'binutils', 'systemd-sysv', 'systemd-resolved',
        'systemd-boot', 'systemd-boot-efi', 'systemd-ukify', 'openssh-server', 'sudo', 'ca-certificates')
    Invoke-Tool chroot @($root, 'bootctl', '--esp-path=/boot/efi', '--no-variables', 'install')
    @('default ubuntu-*.efi', 'timeout 2') | Set-Content -LiteralPath "$root/boot/efi/loader/loader.conf"
    Invoke-Tool chroot @($root, 'env', 'DEBIAN_FRONTEND=noninteractive', 'apt-get', 'install', '-y',
        '--no-install-recommends', 'linux-image-virtual')
    Remove-Item -LiteralPath "$root/usr/sbin/policy-rc.d" -Force

    'ubuntu-vm' | Set-Content -LiteralPath "$root/etc/hostname"
    @('127.0.0.1 localhost', '127.0.1.1 ubuntu-vm') | Set-Content -LiteralPath "$root/etc/hosts"
    $null = New-Item -ItemType Directory -Path "$root/etc/systemd/network" -Force
    @'
[Match]
Name=en* eth*

[Network]
DHCP=yes
'@ | Set-Content -LiteralPath "$root/etc/systemd/network/20-wired.network"
    Remove-Item -LiteralPath "$root/etc/resolv.conf" -Force
    Invoke-Tool ln @('-s', '/run/systemd/resolve/stub-resolv.conf', "$root/etc/resolv.conf")
    Invoke-Tool systemctl @("--root=$root", 'enable', 'systemd-networkd', 'systemd-resolved', 'ssh', 'serial-getty@ttyS0.service')
    Invoke-Tool chroot @($root, 'useradd', '--create-home', '--shell', '/bin/bash', 'vm')
    'vm:vm' | & chroot $root chpasswd
    if ($LASTEXITCODE -ne 0) { throw 'Failed to set the temporary test password.' }
    if ($key) {
        $null = New-Item -ItemType Directory -Path "$root/home/vm/.ssh" -Force
        Set-Content -LiteralPath "$root/home/vm/.ssh/authorized_keys" -Value $key
        Invoke-Tool chmod @('700', "$root/home/vm/.ssh")
        Invoke-Tool chmod @('600', "$root/home/vm/.ssh/authorized_keys")
        Invoke-Tool chroot @($root, 'chown', '-R', 'vm:vm', '/home/vm/.ssh')
    }
    $null = New-Item -ItemType Directory -Path "$root/etc/ssh/sshd_config.d" -Force
    Set-Content -LiteralPath "$root/etc/ssh/sshd_config.d/10-vm-console.conf" -Value 'PasswordAuthentication yes'
    Set-Content -LiteralPath "$root/etc/sudoers.d/vm" -Value 'vm ALL=(ALL) NOPASSWD:ALL'
    Invoke-Tool chmod @('440', "$root/etc/sudoers.d/vm")

    $kernel = Get-ChildItem -LiteralPath "$root/boot" -Filter 'vmlinuz-*' -File |
        Sort-Object Name | Select-Object -Last 1
    if (-not $kernel) { throw 'No installed kernel found.' }
    $kernelVersion = $kernel.Name.Substring(8)
    if (-not (Test-Path -LiteralPath "$root/boot/efi/EFI/Linux/ubuntu-$kernelVersion.efi" -PathType Leaf)) {
        throw "The kernel installation did not generate a UKI for $kernelVersion."
    }
    Invoke-Tool sync @()
    Invoke-Tool umount @('-R', '--', $root)
    Invoke-Tool losetup @('-d', $loop)
    $loop = $null
    Invoke-Tool qemu-img @('convert', '-f', 'raw', '-O', 'qcow2', $raw, $image)
    Invoke-Tool qemu-img @('snapshot', '-c', 'installed', $image)
    if ($env:SUDO_UID -and $env:SUDO_GID) {
        Invoke-Tool chown @("$($env:SUDO_UID):$($env:SUDO_GID)", $VmDir, $image)
    }
    $completed = $true
    Write-Host "Ubuntu 26.04 image created at $image; snapshot: installed"
} finally {
    & mountpoint -q $root
    if ($LASTEXITCODE -eq 0) {
        & umount -R -- $root
        if ($LASTEXITCODE -ne 0) { throw "Could not unmount $root; build files preserved." }
    }
    if ($loop) {
        & losetup -d $loop
        if ($LASTEXITCODE -ne 0) { throw "Could not detach $loop; build files preserved." }
    }
    if (Test-Path -LiteralPath $raw) { Remove-Item -LiteralPath $raw -Force }
    if (Test-Path -LiteralPath $root) { [IO.Directory]::Delete($root) }
    if (Test-Path -LiteralPath $work) { [IO.Directory]::Delete($work) }
    if (-not $completed) { Write-Warning "Build failed; inspect $VmDir before retrying." }
}
