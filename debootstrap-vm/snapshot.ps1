param(
    [Parameter(Mandatory)]
    [string]$VmDir,
    [Parameter(Mandatory)]
    [ValidateSet('list', 'create', 'restore', 'delete')]
    [string]$Action,
    [string]$Name = '',
    [switch]$Locked
)

$ErrorActionPreference = 'Stop'
if ($Action -eq 'list' -and $Name) { throw 'List does not take a snapshot name.' }
if ($Action -ne 'list' -and $Name -notmatch '^[a-zA-Z0-9][a-zA-Z0-9_.-]*$') {
    throw "Snapshot name must contain only letters, digits, '.', '_' or '-'."
}
if (-not (Test-Path -LiteralPath "$VmDir/disk.qcow2" -PathType Leaf)) { throw "Missing VM disk in $VmDir" }
$VmDir = (Resolve-Path -LiteralPath $VmDir).Path
if (-not $Locked) {
    $arguments = @('-NoProfile', '-File', $PSCommandPath, '-VmDir', $VmDir, '-Action', $Action, '-Locked')
    if ($Name) { $arguments += @('-Name', $Name) }
    & flock -n "$VmDir/.lock" (Get-Command pwsh).Source @arguments
    if ($LASTEXITCODE -ne 0) { throw "Snapshot operation failed or VM is in use (exit $LASTEXITCODE)." }
    return
}
switch ($Action) {
    list { & qemu-img snapshot -l "$VmDir/disk.qcow2" }
    create { & qemu-img snapshot -c $Name "$VmDir/disk.qcow2" }
    restore { & qemu-img snapshot -a $Name "$VmDir/disk.qcow2" }
    delete { & qemu-img snapshot -d $Name "$VmDir/disk.qcow2" }
}
if ($LASTEXITCODE -ne 0) { throw "qemu-img snapshot failed with exit code $LASTEXITCODE." }
