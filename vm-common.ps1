function Assert-VmName {
    param([string]$Name)
    if ($Name -notmatch '^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,62}$' -or $Name -in '.', '..') {
        throw "Invalid VM name '$Name'. Use letters, digits, '.', '_' or '-'."
    }
}

function Invoke-Virsh {
    param([string]$Uri, [string[]]$Arguments)
    $executable = (Get-Command virsh -CommandType Application | Select-Object -First 1).Source
    $result = & $executable -c $Uri @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "virsh $($Arguments -join ' ') failed: $($result -join "`n")"
    }
    return $result
}

function Get-VerifiedUbuntuImage {
    param([string]$BaseUrl, [string]$FileName, [string]$Destination, [string]$Keyring)
    if (-not (Get-Command gpgv -ErrorAction SilentlyContinue) -or -not (Test-Path -LiteralPath $Keyring)) {
        throw "gpgv and the Ubuntu signing keyring are required: $Keyring"
    }
    $temporary = Join-Path ([IO.Path]::GetTempPath()) "vm-console-download-$([guid]::NewGuid())"
    $null = New-Item -ItemType Directory -Path $temporary
    try {
        Invoke-WebRequest "$BaseUrl/SHA256SUMS" -OutFile "$temporary/SHA256SUMS"
        Invoke-WebRequest "$BaseUrl/SHA256SUMS.gpg" -OutFile "$temporary/SHA256SUMS.gpg"
        & gpgv --keyring $Keyring "$temporary/SHA256SUMS.gpg" "$temporary/SHA256SUMS"
        if ($LASTEXITCODE -ne 0) { throw 'Ubuntu checksum signature verification failed.' }
        $entries = @(Get-Content "$temporary/SHA256SUMS" | Where-Object { $_ -match "^[a-fA-F0-9]{64} \*?$([regex]::Escape($FileName))$" })
        if ($entries.Count -ne 1) { throw "No unique signed checksum for $FileName." }
        $expected = $entries[0].Substring(0, 64)
        Invoke-WebRequest "$BaseUrl/$FileName" -OutFile "$temporary/image"
        if ((Get-FileHash -LiteralPath "$temporary/image" -Algorithm SHA256).Hash -ne $expected) {
            throw 'Ubuntu image checksum verification failed.'
        }
        Move-Item -LiteralPath "$temporary/image" -Destination $Destination
    } finally {
        Remove-Item -LiteralPath $temporary -Recurse -Force
    }
}

function Get-VmStoragePath {
    param([string]$StorageDir, [string]$Name)
    Assert-VmName $Name
    $root = [System.IO.Path]::GetFullPath($StorageDir)
    if (-not [System.IO.Path]::IsPathFullyQualified($StorageDir) -or $root -eq '/') {
        throw "StorageDir must be an absolute, non-root path."
    }
    return [System.IO.Path]::Combine($root, $Name)
}

function New-VmStorage {
    param([string]$Path, [string]$Name, [string]$Uuid)
    $parent = Split-Path -Parent $Path
    $null = New-Item -ItemType Directory -Path $parent -Force
    & /usr/bin/mkdir -m 700 -- $Path
    if ($LASTEXITCODE -ne 0) { throw "Cannot create new VM storage: $Path" }
    @($Name, $Uuid) | Set-Content -LiteralPath (Join-Path $Path '.vm-console-owner')
}

function Assert-OwnedVmStorage {
    param([string]$Path, [string]$Name)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        throw "VM storage does not exist: $Path"
    }
    $directory = Get-Item -LiteralPath $Path -Force
    $marker = Join-Path $Path '.vm-console-owner'
    if ($directory.LinkType -or -not (Test-Path -LiteralPath $marker -PathType Leaf) -or
        (Get-Item -LiteralPath $marker -Force).LinkType) {
        throw "Refusing to remove unowned or linked VM storage: $Path"
    }
    $lines = @(Get-Content -LiteralPath $marker)
    if ($lines.Count -ne 2 -or $lines[0] -cne $Name -or $lines[1] -notmatch '^[0-9a-fA-F-]{36}$') {
        throw "Invalid VM ownership marker: $marker"
    }
    return $lines[1]
}

function Remove-OwnedVm {
    param([string]$Uri, [string]$Name, [string]$Path, [switch]$KeepStorage)
    $uuid = Assert-OwnedVmStorage $Path $Name
    $names = @(Invoke-Virsh $Uri @('list', '--all', '--name'))
    if ($names -contains $Name) {
        $actualUuid = (Invoke-Virsh $Uri @('domuuid', $Name) | Out-String).Trim()
        if ($actualUuid -ne $uuid) { throw "VM UUID does not match the storage marker; refusing to remove it." }
        $state = (Invoke-Virsh $Uri @('domstate', $Name) | Out-String).Trim()
        if ($state -ne 'shut off') { $null = Invoke-Virsh $Uri @('destroy', $Name) }
        $null = Invoke-Virsh $Uri @('undefine', $Name, '--nvram')
    }
    if (-not $KeepStorage) { Remove-Item -LiteralPath $Path -Recurse -Force }
}
