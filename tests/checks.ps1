$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. "$root/vm-common.ps1"

function Assert-True([bool]$Value, [string]$Message) {
    if (-not $Value) { throw $Message }
}
function Assert-Throws([scriptblock]$Action, [string]$Message) {
    $failed = $false
    try { & $Action } catch { $failed = $true }
    if (-not $failed) { throw $Message }
}

$temporary = Join-Path ([IO.Path]::GetTempPath()) "vm-console-tests-$([guid]::NewGuid())"
$oldPath = $env:PATH
try {
    $null = New-Item -ItemType Directory -Path "$temporary/bin" -Force
    Get-ChildItem "$root/*.ps1" | ForEach-Object {
        $tokens = $null
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$tokens, [ref]$errors)
        Assert-True ($errors.Count -eq 0) "Invalid PowerShell syntax in $($_.Name): $errors"
    }

    foreach ($badName in @('../outside', '.', 'a/b', '', '-bad')) {
        Assert-Throws { Assert-VmName $badName } "Accepted unsafe name: $badName"
    }
    Assert-VmName 'my-vm_1'
    Assert-Throws { Get-VmStoragePath '/' 'test' } 'Accepted root as a storage directory'

    $stub = @'
#!/bin/sh
case "$*" in
  *"list --all --name"*) [ -z "$VM_TEST_DOMAIN" ] || printf '%s\n' "$VM_TEST_DOMAIN";;
  *"domuuid"*) printf '%s\n' "$VM_TEST_UUID";;
  *"domstate"*) echo "shut off";;
  *"dominfo"*) echo "State: running";;
  *"start ubuntu-monitor"*) printf 'cloud-init[1]: installing liberror-perl\nCloud-init v. 26.1 finished\n' > "$VM_TEST_LOG";;
  *"undefine"*) [ "$VM_TEST_FAIL_UNDEFINE" != 1 ] || exit 1;;
esac
exit 0
'@
    Set-Content -LiteralPath "$temporary/bin/virsh" -Value $stub -NoNewline
    $qemuStub = @'
#!/bin/sh
case "$1" in
  convert) cp "$4" "$5";;
  resize) exit 0;;
  *) exit 1;;
esac
'@
    Set-Content -LiteralPath "$temporary/bin/qemu-img" -Value $qemuStub -NoNewline
    Set-Content -LiteralPath "$temporary/bin/cloud-localds" -Value "#!/bin/sh`ntouch `"`$1`"`n" -NoNewline
    Set-Content -LiteralPath "$temporary/bin/passt" -Value "#!/bin/sh`nexit 0`n" -NoNewline
    foreach ($tool in @('mkfs.vfat', 'mmd', 'mcopy')) {
        Set-Content -LiteralPath "$temporary/bin/$tool" -Value "#!/bin/sh`nexit 0`n" -NoNewline
    }
    & chmod +x "$temporary/bin/virsh" "$temporary/bin/qemu-img" "$temporary/bin/cloud-localds" `
        "$temporary/bin/passt" "$temporary/bin/mkfs.vfat" "$temporary/bin/mmd" "$temporary/bin/mcopy"
    if ($LASTEXITCODE -ne 0) { throw 'Failed to prepare test commands.' }
    $env:PATH = "$temporary/bin$([IO.Path]::PathSeparator)$oldPath"
    $env:VM_TEST_DOMAIN = 'owned-vm'
    $env:VM_TEST_UUID = 'ad265e14-8f83-450b-a15d-5dd6266a4fb5'
    $owned = "$temporary/owned-vm"
    $null = New-Item -ItemType Directory -Path $owned
    @('owned-vm', $env:VM_TEST_UUID) | Set-Content "$owned/.vm-console-owner"
    Set-Content "$owned/data" 'retain me'

    $env:VM_TEST_UUID = '22bb6027-32c8-4cff-9684-973b0a7a7a52'
    Assert-Throws { Remove-OwnedVm 'qemu:///session' 'owned-vm' $owned } 'Deleted VM with mismatched UUID'
    Assert-True (Test-Path "$owned/data") 'Storage lost on UUID mismatch'

    $env:VM_TEST_UUID = 'ad265e14-8f83-450b-a15d-5dd6266a4fb5'
    $env:VM_TEST_FAIL_UNDEFINE = '1'
    Assert-Throws { Remove-OwnedVm 'qemu:///session' 'owned-vm' $owned } 'Ignored undefine failure'
    Assert-True (Test-Path "$owned/data") 'Storage lost after failed undefine'
    $env:VM_TEST_FAIL_UNDEFINE = ''
    Remove-OwnedVm 'qemu:///session' 'owned-vm' $owned -KeepStorage
    Assert-True (Test-Path "$owned/data") 'KeepStorage removed data'

    $env:VM_TEST_DOMAIN = ''
    Set-Content "$temporary/shell.efi" 'fake shell'
    & pwsh -NoProfile -File "$root/create-efi-shell-vm.ps1" -VmName efi-test `
        -StorageDir "$temporary/efi" -EfiShellPath "$temporary/shell.efi"
    if ($LASTEXITCODE -ne 0) { throw 'EFI provisioning failed with test tools.' }
    $efiXml = [xml](Get-Content "$temporary/efi/efi-test/domain.xml" -Raw)
    Assert-True ($efiXml.domain.os.firmware -eq 'efi' -and $efiXml.domain.devices.disk.driver.type -eq 'raw') 'EFI boot disk configuration missing'
    if (Get-Command virt-xml-validate -ErrorAction SilentlyContinue) {
        & virt-xml-validate "$temporary/efi/efi-test/domain.xml" domain
        if ($LASTEXITCODE -ne 0) { throw 'Generated EFI domain XML is invalid.' }
    }

    $imageRoot = "$temporary/ubuntu"
    $null = New-Item -ItemType Directory -Path $imageRoot
    Set-Content "$imageRoot/ubuntu-26.04-server-cloudimg-amd64.img" 'fake image'
    Set-Content "$temporary/key.pub" 'ssh-ed25519 AAAA test'
    & pwsh -NoProfile -File "$root/create-ubuntu-vm.ps1" -VmName ubuntu-test `
        -StorageDir $imageRoot -SshPublicKeyPath "$temporary/key.pub"
    if ($LASTEXITCODE -ne 0) { throw 'Ubuntu provisioning failed with test tools.' }
    $userData = Get-Content "$imageRoot/ubuntu-test/cloud-init/user-data" -Raw
    $xml = [xml](Get-Content "$imageRoot/ubuntu-test/domain.xml" -Raw)
    Assert-True ($userData -match 'ssh_pwauth: false' -and $userData -notmatch 'NOPASSWD') 'Unsafe SSH or sudo defaults'
    Assert-True ($xml.domain.uuid -eq (Get-Content "$imageRoot/ubuntu-test/.vm-console-owner")[1]) 'Domain UUID and ownership marker differ'
    Assert-True ($xml.domain.os.firmware -eq 'efi') 'EFI firmware autoselection missing'
    Assert-True ($xml.domain.devices.interface.portForward.address -eq '127.0.0.1') 'SSH forwarding is not restricted to loopback'
    if (Get-Command virt-xml-validate -ErrorAction SilentlyContinue) {
        & virt-xml-validate "$imageRoot/ubuntu-test/domain.xml" domain
        if ($LASTEXITCODE -ne 0) { throw 'Generated Ubuntu domain XML is invalid.' }
    }
    $env:VM_TEST_LOG = "$imageRoot/ubuntu-monitor/console.log"
    & pwsh -NoProfile -File "$root/create-ubuntu-vm.ps1" -VmName ubuntu-monitor `
        -StorageDir $imageRoot -SshPublicKeyPath "$temporary/key.pub" -AutoStart -MonitorBoot
    if ($LASTEXITCODE -ne 0) { throw 'Cloud-init monitoring failed with test tools.' }
    $monitorXml = [xml](Get-Content "$imageRoot/ubuntu-monitor/domain.xml" -Raw)
    Assert-True ($monitorXml.domain.devices.serial.log.file -eq $env:VM_TEST_LOG) 'Serial log configuration missing'
    if (Get-Command virt-xml-validate -ErrorAction SilentlyContinue) {
        & virt-xml-validate "$imageRoot/ubuntu-monitor/domain.xml" domain
        if ($LASTEXITCODE -ne 0) { throw 'Monitored Ubuntu domain XML is invalid.' }
    }
    Write-Host 'All checks passed.'
} finally {
    $env:PATH = $oldPath
    Remove-Item Env:VM_TEST_DOMAIN, Env:VM_TEST_UUID, Env:VM_TEST_FAIL_UNDEFINE, Env:VM_TEST_LOG -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Recurse -Force }
}
