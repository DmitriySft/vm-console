[CmdletBinding(SupportsShouldProcess, ConfirmImpact='High')]
param(
    [Parameter(Mandatory)]
    [string]$VmName,
    [string]$StorageDir = "$HOME/.local/share/vm-console/ubuntu",
    [string]$Uri = 'qemu:///session',
    [switch]$KeepStorage
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/vm-common.ps1"
$path = Get-VmStoragePath $StorageDir $VmName
if ($PSCmdlet.ShouldProcess("$VmName at $path", 'Remove VM')) {
    Remove-OwnedVm $Uri $VmName $path -KeepStorage:$KeepStorage
    Write-Host "Removed VM $VmName$(if ($KeepStorage) { '; storage retained' })."
}
