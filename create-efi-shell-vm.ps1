[CmdletBinding(SupportsShouldProcess, ConfirmImpact='High')]
param(
    [string]$VmName = 'efi-shell-vm',
    [string]$Memory = '512M',
    [int]$CpuCount = 1,
    [string]$EfiShellPath = '',
    [string]$StorageDir = "$HOME/.local/share/vm-console/efi",
    [string]$Uri = 'qemu:///session',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/vm-common.ps1"
if ($WhatIfPreference) { Write-Host "Would create EFI VM $VmName."; return }
if (-not $IsLinux) { throw 'This script requires Linux.' }
foreach ($command in @('virsh', 'mkfs.vfat', 'mmd', 'mcopy', 'truncate')) {
    if (-not (Get-Command $command -ErrorAction SilentlyContinue)) {
        throw "Missing $command. Install libvirt-clients, dosfstools and mtools."
    }
}
if ($Memory -notmatch '^([1-9]\d*)(M|G)$' -or $CpuCount -lt 1) { throw 'Invalid memory or CPU count.' }
$memoryKiB = [long]$Matches[1] * $(if ($Matches[2] -eq 'G') { 1048576 } else { 1024 })
if (-not $EfiShellPath) { $EfiShellPath = '/usr/share/efi-shell-x64/shellx64.efi' }
if (-not (Test-Path -LiteralPath $EfiShellPath -PathType Leaf)) { throw "EFI Shell not found: $EfiShellPath" }
$EfiShellPath = (Resolve-Path -LiteralPath $EfiShellPath).Path
$path = Get-VmStoragePath $StorageDir $VmName
$names = @(Invoke-Virsh $Uri @('list', '--all', '--name'))
if (($names -contains $VmName) -or (Test-Path -LiteralPath $path)) {
    if (-not $Force) { throw "VM or storage already exists. Use -Force to replace a VM created by this tool." }
    if (-not $PSCmdlet.ShouldProcess("$VmName at $path", 'Delete existing VM and storage')) { return }
    Remove-OwnedVm $Uri $VmName $path
}

$uuid = [guid]::NewGuid().ToString()
New-VmStorage $path $VmName $uuid
$image = Join-Path $path 'shell.img'
& truncate -s 64M $image
if ($LASTEXITCODE -ne 0) { throw 'Failed to create FAT image.' }
& mkfs.vfat -F 32 $image | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Failed to format FAT image.' }
& mmd -i $image ::/EFI ::/EFI/BOOT
if ($LASTEXITCODE -ne 0) { throw 'Failed to create EFI directories.' }
& mcopy -i $image $EfiShellPath ::/EFI/BOOT/BOOTX64.EFI
if ($LASTEXITCODE -ne 0) { throw 'Failed to copy EFI Shell to disk.' }

$escapedImage = [System.Security.SecurityElement]::Escape($image)
$xml = @"
<domain type='kvm'>
  <name>$VmName</name>
  <uuid>$uuid</uuid>
  <memory unit='KiB'>$memoryKiB</memory>
  <vcpu>$CpuCount</vcpu>
  <os firmware='efi'><type arch='x86_64' machine='q35'>hvm</type>
    <firmware><feature enabled='no' name='secure-boot'/></firmware>
    <boot dev='hd'/>
  </os>
  <features><acpi/><apic/></features>
  <cpu mode='host-passthrough'/>
  <devices>
    <disk type='file' device='disk'><driver name='qemu' type='raw'/>
      <source file='$escapedImage'/><target dev='vda' bus='virtio'/></disk>
    <serial type='pty'><target port='0'/></serial>
    <console type='pty'><target type='serial' port='0'/></console>
  </devices>
</domain>
"@
$xmlFile = Join-Path $path 'domain.xml'
Set-Content -LiteralPath $xmlFile -Value $xml -Encoding utf8
$null = Invoke-Virsh $Uri @('define', $xmlFile)
Write-Host "Created $VmName. Start with: virsh -c $Uri start $VmName --console"
