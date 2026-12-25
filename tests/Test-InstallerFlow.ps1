#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
# Deployment orchestration runs in Windows PowerShell in production, including PS7 entry points.
if ($PSVersionTable.PSEdition -eq 'Core') {
    & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -NonInteractive -File $PSCommandPath
    exit $LASTEXITCODE
}
$source = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\install.ps1') -Raw
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$command = $ast.Find({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'New-Module' }, $true)
$body = @($command.CommandElements | Where-Object { $_ -is [Management.Automation.Language.ScriptBlockExpressionAst] })[0].ScriptBlock
$mainTry = @($body.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.TryStatementAst] })[-1]
$mocks = @'
function Test-IsElevated { if ($null -ne $global:ReviewElevated) { $global:ReviewElevated } else { $true } }
function Invoke-Relaunch { $global:ReviewRelaunches++; throw 'Unexpected engine switch' }
function Save-Diagnostics { $global:ReviewDiagnostics++; return 0 }
function Save-OnlinePackages {
    param($MetadataCache, $Families)
    $global:ReviewDownloads++
    $global:ReviewFamilies = @($Families)
    if ($global:ReviewIncomplete) { Add-Failure 'Missing companion' }
    $script:PackageNotOffered = [bool]$global:ReviewNotOffered
    if (-not $global:ReviewOnlineFixture) { throw 'offline (test)' }
    $file = Get-Item -LiteralPath $global:ReviewOnlineFixture
    $identity = Get-PackageMetadata $file.FullName x64 26100
    $MetadataCache[$file.FullName] = @{ Length = $file.Length; Modified = $file.LastWriteTimeUtc; Identity = $identity }
    if ($global:ReviewStaleCache) { $MetadataCache[$file.FullName].Length++ }
    $file
}
# The test packages are unsigned: accept the folder's packages as if store-packages.json had verified them.
function Test-OfflineManifest {
    param($Directory, $OsArch, $Build, $Families)
    if ($global:ReviewManifestError) { throw $global:ReviewManifestError }
    if ($global:ReviewWingetLeftOut) { $script:WingetLeftOut = $true }
    Get-ChildItem -LiteralPath $Directory -Filter '*.appx' -File | Where-Object { -not $global:ReviewNoUsableStore -or $_.Name -notlike 'Microsoft.WindowsStore_*' }
}
function Test-IsSystemAccount { $global:ReviewSystem }
function Test-IsServiceSession { [bool]$global:ReviewServiceSession }
function Get-OtherDesktopUser { $global:ReviewDesktopUser }
function Get-OsArch { 'x64' }
function Get-ItemProperty { param($Path) [pscustomobject]@{ CurrentBuildNumber = '26100'; UBR = 0 } }
function Unblock-File { [CmdletBinding()]param([Parameter(ValueFromPipeline)]$InputObject) process { $global:ReviewUnblocked += $InputObject.Name } }
function Install-OnePackage {
    param($Package, [switch]$IsFramework, [hashtable]$FailedSteps = @{})
    $global:ReviewInstallCalls++
    if ($global:ReviewInstallCalls -lt $global:ReviewDenyRegistration) {
        $global:ReviewRegistered += $Package.Identity
        $script:Counts.Present++
        return $true
    }
    if ($global:ReviewUnprovisioned -contains $Package.Identity.Name) {
        # Registered for this user, but adding it for new users failed.
        $global:ReviewRegistered += $Package.Identity
        $FailedSteps.Provisioning = $true
        Add-Failure "Provisioning failed: $($Package.Identity.Name)"
        return $false
    }
    if ($global:ReviewFailedApps -contains $Package.Identity.Name) {
        $FailedSteps.Registration = $true
        Add-Failure "Registration failed for $($Package.Identity.Name)"
        return $false
    }
    if ($global:ReviewDenyRegistration -and -not $script:IsSystem) {
        $script:RegistrationBlocked = $true
        $FailedSteps.Registration = $true
        $script:Counts.Failed++
        Add-Failure 'Registration denied'
        return $false
    }
    if ($global:ReviewUnregistered -notcontains $Package.Identity.Name) { $global:ReviewRegistered += $Package.Identity }
    $true
}
function Get-AppxPackage {
    param($Name, [switch]$AllUsers, $ErrorAction)
    foreach ($id in $global:ReviewRegistered) {
        if ($id.Name -eq $Name) { [pscustomobject]@{ Name = $Name; Version = $id.Version; Publisher = $id.Publisher; Status = 'Ok' } }
    }
}
function Get-AppxProvisionedPackage {
    param([switch]$Online, $ErrorAction)
    foreach ($id in $global:ReviewRegistered) {
        [pscustomobject]@{ PackageName = "$($id.Name)_$($id.Version)_x64__8wekyb3d8bbwe" }
    }
}
function Get-ServiceStartValue { param($Name) 3 }
function Test-ServiceCanStart { param($Name) $true }
function Get-PolicyValue { param($Hive, $Key, $Name) }
function Test-WingetCommand { $true }
function Write-Item { param($Status, $Text, $Note) $global:ReviewItems += "$Status $Text" }
function Write-Host { param($Object, $ForegroundColor, [switch]$NoNewline) $global:ReviewOutput += "$Object" }
function Start-Sleep { param($Seconds, $Milliseconds) }
'@
$bodyText = $body.Extent.Text
$offset = $mainTry.Extent.StartOffset - $body.Extent.StartOffset
$bodyText = $bodyText.Insert($offset, $mocks + "`n")
$bodyText = $bodyText.Substring(1, $bodyText.Length - 2)
$bodyText = $bodyText.Replace('$zip = [IO.Compression.ZipFile]::OpenRead($Path)', '$global:ReviewReads++; $zip = [IO.Compression.ZipFile]::OpenRead($Path)')
$moduleScript = [scriptblock]::Create($bodyText)
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('store-flow-test-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $testRoot
function New-TestPackage($Name, $Arch = 'x64', $Version = '1.0.0.0', $Dependencies = '', $Publisher = 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US', [switch]$Framework) {
    $path = Join-Path $testRoot ($Name + '_' + $Version + '_' + $Arch + '__8wekyb3d8bbwe.appx')
    $archive = [IO.Compression.ZipFile]::Open($path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        $writer = New-Object IO.StreamWriter($archive.CreateEntry('AppxManifest.xml').Open())
        try { $writer.Write('<Package><Identity Name="' + $Name + '" Version="' + $Version + '" Publisher="' + $Publisher + '" ProcessorArchitecture="' + $Arch + '"/><Properties><Framework>' + $Framework.IsPresent.ToString().ToLowerInvariant() + '</Framework></Properties><Dependencies>' + $Dependencies + '</Dependencies></Package>') } finally { $writer.Dispose() }
    } finally { $archive.Dispose() }
    $path
}

function Invoke-Flow($WorkDir = $testRoot, $Source = 'Local', [switch]$DownloadOnly, [switch]$CollectLogs, [switch]$SkipWinget, [switch]$Provision) {
    $global:ReviewItems = @()
    $global:ReviewOutput = @()
    $global:ReviewReads = 0
    $global:ReviewUnblocked = @()
    $global:ReviewInstallCalls = 0
    $global:ReviewRegistered = @()
    $global:ReviewRelaunches = 0
    $global:ReviewDownloads = 0
    $invocation = @{ Params = @{ WorkDir=$WorkDir; LogDir=(Join-Path $testRoot 'Logs'); Source=$Source; DownloadDir=''; DownloadTimeoutSeconds=1; KeepDownloads=$false; NoProvision=$true; SkipWinget=$false }; Bound=@{}; ScriptPath=$null; ScriptText='' }
    $invocation.Params.DownloadOnly = [bool]$DownloadOnly
    # Download-only keeps its folder, so use one that the cleanup of $testRoot removes.
    if ($DownloadOnly) { $invocation.Params.DownloadDir = Join-Path $testRoot 'Downloads' }
    $invocation.Params.SkipWinget = [bool]$SkipWinget
    $invocation.Params.CollectLogs = [bool]$CollectLogs
    if ($global:ReviewSystem -or $Provision) { $invocation.Params.NoProvision = $false }
    $result = @(New-Module -Name StoreFlowTest -ArgumentList $invocation -ReturnResult -ScriptBlock $moduleScript)
    return $result[-1]
}
$global:ReviewSystem = $false
$global:ReviewServiceSession = $false
$global:ReviewDenyRegistration = $false
$global:ReviewFailedApps = @()
$global:ReviewUnprovisioned = @()
$global:ReviewDesktopUser = $null
$global:ReviewWingetLeftOut = $false
$global:ReviewNoUsableStore = $false
$global:ReviewFamilies = @()
$global:ReviewNotOffered = $false
$global:ReviewOnlineFixture = ''
$global:ReviewIncomplete = $false
$global:ReviewStaleCache = $false
$global:ReviewManifestError = ''
$global:ReviewUnregistered = @()
$global:ReviewDiagnostics = 0
$global:ReviewElevated = $null   # $null: elevated, as in the other tests (the installer runs under StrictMode)
try {
    # A folder without packages is a missing package (4), not an internal error (7).
    $code = Invoke-Flow
    if ($code -ne 4 -or -not ($global:ReviewOutput -match 'No Appx, Msix or bundle packages found in')) { throw "An empty local folder expected code4, got $code / $global:ReviewOutput" }
    $null = New-TestPackage Microsoft.WindowsStore
    $code = Invoke-Flow
    if ($code -ne 5 -or $global:ReviewInstallCalls -ne 1) { throw "Store-only local flow expected code5 and one install, got $code / $global:ReviewInstallCalls" }
    foreach ($name in 'Microsoft.StorePurchaseApp','Microsoft.XboxIdentityProvider','Microsoft.DesktopAppInstaller') { $null = New-TestPackage $name }
    $null = New-TestPackage Microsoft.WindowsStore arm64 9.0.0.0
    $code = Invoke-Flow
    if ($code -ne 0 -or $global:ReviewInstallCalls -ne 4) { throw "Complete mixed-architecture flow expected code0/four installs, got $code / $global:ReviewInstallCalls" }
    $global:ReviewFailedApps = @('Microsoft.StorePurchaseApp','Microsoft.XboxIdentityProvider','Microsoft.DesktopAppInstaller')
    try { $code = Invoke-Flow } finally { $global:ReviewFailedApps = @() }
    if ($code -ne 5 -or -not ($global:ReviewItems -match 'WARN This user: 1 of 4 attempted')) { throw "Failed apps disappeared from verification: $global:ReviewItems" }
    $code = Invoke-Flow -SkipWinget
    if ($code -ne 0 -or -not ($global:ReviewItems -match 'OK This user: 3 of 3 attempted')) { throw 'An intentionally excluded app must not count as attempted.' }
    $global:ReviewDenyRegistration = $true
    try { $code = Invoke-Flow } finally { $global:ReviewDenyRegistration = $false }
    if ($code -ne 6 -or @($global:ReviewItems -match 'not attempted').Count -ne 3 -or -not ($global:ReviewItems -match 'WARN This user: 0 of 1 attempted')) { throw "Unattempted apps must be separate: $global:ReviewItems" }
    if (-not ($global:ReviewOutput -match '3 not attempted') -or -not ($global:ReviewOutput -match 'Run again from an elevated desktop')) { throw 'Final Store failure summary must include recovery advice and unattempted count.' }
    $global:ReviewDenyRegistration = 2
    try { $code = Invoke-Flow } finally { $global:ReviewDenyRegistration = $false }
    if ($code -ne 5 -or -not ($global:ReviewOutput -match '2 not attempted') -or -not ($global:ReviewOutput -match 'Run again from an elevated desktop')) { throw "Companion denial after healthy Store: $code / $global:ReviewOutput" }
    # A Store that works for this user is installed, even when adding it for new users failed.
    $global:ReviewUnprovisioned = @('Microsoft.WindowsStore')
    try {
        $code = Invoke-Flow
        if ($code -ne 5 -or -not ($global:ReviewOutput -match 'Microsoft Store is installed, with problems')) { throw "A registered Store with failed provisioning expected code5, got $code / $global:ReviewOutput" }
        # SYSTEM only provisions, so there the same failure means no Store.
        $global:ReviewSystem = $true
        if ((Invoke-Flow) -ne 6) { throw 'SYSTEM must fail when the Store is not provisioned.' }
    } finally { $global:ReviewUnprovisioned = @(); $global:ReviewSystem = $false }
    # Without provisioning, a user who elevated with another account does not get the Store.
    $global:ReviewDesktopUser = 'kim'
    try { $code = Invoke-Flow } finally { $global:ReviewDesktopUser = $null }
    if ($code -ne 0 -or -not ($global:ReviewOutput -match 'kim is signed in to this desktop')) { throw "A different desktop user must be told where the apps went: $code / $global:ReviewOutput" }
    $log = Get-ChildItem -LiteralPath (Join-Path $testRoot 'Logs') -Filter '*.log' | Select-String -Pattern 'kim' -SimpleMatch
    if ($log) { throw 'The other account must not be named in the log.' }
    # Provisioned apps reach that user too, so there is nothing to warn about.
    $global:ReviewDesktopUser = 'kim'
    try { $code = Invoke-Flow -Provision } finally { $global:ReviewDesktopUser = $null }
    if ($code -ne 0 -or $global:ReviewOutput -match 'kim') { throw "No desktop user warning expected when provisioning: $code / $global:ReviewOutput" }
    # Relative and implicit -Source Local folders resolve against the PowerShell location, not the process directory.
    Push-Location -LiteralPath (Split-Path -Parent $testRoot)
    try { $code = Invoke-Flow (Split-Path -Leaf $testRoot) } finally { Pop-Location }
    if ($code -ne 0 -or $global:ReviewInstallCalls -ne 4) { throw "Relative WorkDir expected code0/four installs, got $code / $global:ReviewInstallCalls" }
    Push-Location -LiteralPath $testRoot
    try { $code = Invoke-Flow '' } finally { Pop-Location }
    if ($code -ne 0 -or $global:ReviewInstallCalls -ne 4) { throw "Local source without WorkDir expected the current folder, got $code / $global:ReviewInstallCalls" }
    # A reported install that Windows does not show as registered is not a success.
    $global:ReviewUnregistered = @('Microsoft.WindowsStore')
    try { $code = Invoke-Flow } finally { $global:ReviewUnregistered = @() }
    if ($code -ne 6) { throw "Store missing after a reported install must be a Store failure, got $code" }
    $global:ReviewUnregistered = @('Microsoft.DesktopAppInstaller')
    try { $code = Invoke-Flow } finally { $global:ReviewUnregistered = @() }
    if ($code -ne 5) { throw "Companion missing after a reported install must be a partial failure, got $code" }
    $global:ReviewSystem = $true
    try {
        $global:ReviewUnregistered = @('Microsoft.WindowsStore')
        if ((Invoke-Flow) -ne 6) { throw 'SYSTEM must fail when only the Store is missing from provisioning.' }
        $global:ReviewUnregistered = @('Microsoft.StorePurchaseApp')
        if ((Invoke-Flow) -ne 5) { throw 'SYSTEM must report a partial failure for a missing companion.' }
        if (($global:ReviewItems -match 'This user:') -or -not ($global:ReviewItems -match 'WARN New users: 3 of 4 attempted')) { throw 'SYSTEM should show only provisioning results.' }
        $global:ReviewUnregistered = @()
        if ((Invoke-Flow) -ne 0) { throw 'SYSTEM must accept a complete provisioned set.' }
    } finally { $global:ReviewSystem = $false; $global:ReviewUnregistered = @() }
    $null = New-TestPackage Microsoft.XboxIdentityProvider x64 2.0.0.0 '<PackageDependency Name="Missing.Framework" Publisher="CN=Microsoft Corporation" MinVersion="1.0.0.0"/>'
    $code = Invoke-Flow
    if ($code -ne 5 -or $global:ReviewInstallCalls -ne 3) { throw "Optional app with a missing dependency must be skipped without blocking the Store, got $code / $global:ReviewInstallCalls" }
    $nested = New-TestPackage Missing.Framework x64 1.0.0.0 '<PackageDependency Name="Missing.Child" MinVersion="1.0.0.0"/>' 'CN=Microsoft Corporation' -Framework
    try {
        $code = Invoke-Flow
        if ($code -ne 5 -or $global:ReviewInstallCalls -ne 3 -or $global:ReviewUnblocked.Count -ne 3) { throw 'Broken companion chain must be isolated.' }
    } finally { Remove-Item -LiteralPath $nested }
    $cycle = New-TestPackage Missing.Framework x64 1.0.0.0 '<PackageDependency Name="Missing.Framework" MinVersion="1.0.0.0"/>' 'CN=Microsoft Corporation' -Framework
    try {
        if ((Invoke-Flow) -ne 5 -or $global:ReviewInstallCalls -ne 3) { throw 'A companion-only cycle must not block the Store.' }
    } finally { Remove-Item -LiteralPath $cycle }
    $null = New-TestPackage Microsoft.WindowsStore x64 2.0.0.0 '<PackageDependency Name="Missing.Framework" Publisher="CN=Microsoft Corporation" MinVersion="1.0.0.0"/>'
    $code = Invoke-Flow
    if ($code -ne 4 -or $global:ReviewInstallCalls -ne 0) { throw "Missing dependency should reject before any install, got $code / $global:ReviewInstallCalls" }
    # Only frameworks an app declares are installed: four apps plus the one declared framework.
    if ($global:ReviewUnblocked.Count) { throw 'Failed selection must not unblock files.' }
    $null = New-TestPackage Missing.Framework x64 1.0.0.0 '' 'CN=Microsoft Corporation' -Framework
    $null = New-TestPackage Unused.Framework x64 1.0.0.0 '' 'CN=Microsoft Corporation' -Framework
    $code = Invoke-Flow
    if ($code -ne 0 -or $global:ReviewInstallCalls -ne 5) { throw "Undeclared framework must be skipped, got $code / $global:ReviewInstallCalls" }
    # Only the Store set is installed: an unrelated package sharing the folder is ignored.
    $null = New-TestPackage Contoso.Unrelated
    $code = Invoke-Flow
    if ($code -ne 0 -or $global:ReviewInstallCalls -ne 5) { throw "Unrelated package must be ignored, got $code / $global:ReviewInstallCalls" }
    if ($global:ReviewUnblocked.Count -ne 5 -or ($global:ReviewUnblocked -match 'Unused|Contoso|arm64')) { throw 'Only selected packages may be unblocked.' }
    Write-Host 'PASS: actual installer orchestration resolves relative folders, reports partial sets, selects usable apps, skips optional apps with missing dependencies, rejects missing Store dependencies before installation, skips undeclared frameworks, and ignores unrelated packages.'

    # -Source Auto uses a folder only when a download made it: a Store package without store-packages.json is often a
    # leftover from another guide (in Downloads, say), so the run downloads instead and says how to use the folder.
    $code = Invoke-Flow -Source Auto
    if ($global:ReviewReads) { throw 'Auto without a manifest must not read archives.' }
    if ($code -ne 8 -or $global:ReviewDownloads -ne 1 -or $global:ReviewInstallCalls -ne 0) { throw "Auto without store-packages.json must download instead of installing the folder, got $code / $global:ReviewDownloads download(s) / $global:ReviewInstallCalls install(s)" }
    $latestLog = Get-ChildItem -LiteralPath (Join-Path $testRoot 'Logs') -Filter '*.log' | Sort-Object LastWriteTime | Select-Object -Last 1
    if ((Get-Content -LiteralPath $latestLog.FullName -Raw) -notmatch 'no store-packages\.json.*-Source Local') { throw 'Auto must say why it ignored the local Store package and how to use it.' }
    $null = New-Item -ItemType File -Path (Join-Path $testRoot 'store-packages.json')
    foreach ($reason in 'bad JSON', 'missing file', 'hash mismatch') {
        $global:ReviewManifestError = $reason
        $code = Invoke-Flow
        if ($code -ne 4 -or $global:ReviewInstallCalls -or $global:ReviewUnblocked.Count) { throw "Invalid manifest must stop with 4 for $reason" }
    }
    $global:ReviewManifestError = ''
    # A folder made with -SkipWinget installs without repeating the option, and winget does not count as missing.
    $global:ReviewWingetLeftOut = $true
    try { $code = Invoke-Flow -Source Auto } finally { $global:ReviewWingetLeftOut = $false }
    if ($code -ne 0 -or $global:ReviewInstallCalls -ne 4 -or -not ($global:ReviewOutput -match 'downloaded with -SkipWinget')) { throw "A folder without winget must install the rest, got $code / $global:ReviewInstallCalls" }
    # When that folder's Store does not suit this PC, Auto downloads the full set: winget was only left out of the folder.
    $global:ReviewWingetLeftOut = $true; $global:ReviewNoUsableStore = $true
    try { $code = Invoke-Flow -Source Auto } finally { $global:ReviewWingetLeftOut = $false; $global:ReviewNoUsableStore = $false }
    if ($global:ReviewDownloads -ne 1 -or -not ($global:ReviewFamilies -match 'DesktopAppInstaller')) { throw "Auto must include winget when it downloads instead, got $global:ReviewDownloads download(s) of $global:ReviewFamilies" }
    # -WorkDir without -Source downloads. Say that the folder already has packages, also when an offline PC cannot.
    $code = Invoke-Flow -Source Online
    if ($code -ne 8 -or @($global:ReviewOutput -match '-Source Local -WorkDir').Count -lt 2) { throw "Ignoring a prepared folder must be explained: $code / $global:ReviewOutput" }
    try { $code = Invoke-Flow -Source Auto } finally { Remove-Item -LiteralPath (Join-Path $testRoot 'store-packages.json') }
    if ($code -ne 0 -or $global:ReviewDownloads -ne 0 -or $global:ReviewInstallCalls -ne 5) { throw "Auto with store-packages.json must install the folder, got $code / $global:ReviewDownloads download(s) / $global:ReviewInstallCalls install(s)" }
    if ($global:ReviewReads -ne @(Get-ChildItem -LiteralPath $testRoot -Filter '*.appx').Count) { throw 'Auto must read each archive once.' }
    $global:ReviewOnlineFixture = (Get-ChildItem -LiteralPath $testRoot -Filter 'Microsoft.WindowsStore_1*.appx' | Select-Object -First 1).FullName
    $global:ReviewIncomplete = $true
    $code = Invoke-Flow -Source Online -DownloadOnly
    if ($code -ne 5 -or $global:ReviewOutput -match 'Install later with' -or -not ($global:ReviewOutput -match 'Run the download again')) { throw "Incomplete download advice: $code / $global:ReviewOutput" }
    $global:ReviewNotOffered = $true
    $code = Invoke-Flow -Source Online -DownloadOnly
    if ($code -ne 5 -or $global:ReviewOutput -match 'Run the download again' -or -not ($global:ReviewOutput -match 'another download will not complete')) { throw "A package that is not offered needs other advice: $code / $global:ReviewOutput" }
    $global:ReviewNotOffered = $false
    $global:ReviewIncomplete = $false
    if ((Invoke-Flow -Source Online -DownloadOnly) -ne 0 -or -not ($global:ReviewOutput -match 'Install later with')) { throw 'Complete downloads must show offline installation instructions.' }
    $code = Invoke-Flow -Source Online
    if ($code -ne 0 -or $global:ReviewReads -ne 1 -or $global:ReviewInstallCalls -ne 1) { throw 'Online metadata should be reused.' }
    $global:ReviewStaleCache = $true
    $code = Invoke-Flow -Source Online
    if ($code -ne 4 -or $global:ReviewInstallCalls) { throw 'Metadata must not survive package changes.' }
    $global:ReviewOnlineFixture = ''
    Write-Host 'PASS: -Source Auto installs a downloaded folder (store-packages.json) and downloads instead of using stray Store packages.'

    $global:ReviewElevated = $false
    try {
        foreach ($mode in 'Local', 'Auto', 'Online') {
            $code = Invoke-Flow -Source $mode
            if ($code -ne 1 -or $global:ReviewRelaunches -or $global:ReviewInstallCalls -or $global:ReviewDownloads -or $global:ReviewReads) {
                throw "A standard-user $mode install must stop before relaunch, download or deployment."
            }
        }
        # The mocked downloader always fails offline. Reaching it proves no elevation was required.
        if ((Invoke-Flow -Source Online -DownloadOnly) -ne 8 -or $global:ReviewDownloads -ne 1) { throw 'Download-only must work without elevation.' }
        if ((Invoke-Flow -CollectLogs) -ne 0 -or $global:ReviewDiagnostics -ne 1) { throw 'Limited diagnostics must work without elevation.' }
    } finally { $global:ReviewElevated = $null }
    Write-Host 'PASS: installation requires explicit elevation and download-only and diagnostics remain available.'

    # LTSC 2021 accepts registrations even when nobody is signed in.
    $global:ReviewServiceSession = $true
    try {
        $code = Invoke-Flow
        if ($code -ne 0 -or $global:ReviewInstallCalls -ne 5) { throw "Session 0 must allow successful registration, got $code." }
        $global:ReviewDenyRegistration = $true
        $code = Invoke-Flow
        if ($code -ne 6 -or $global:ReviewInstallCalls -ne 1) { throw "A blocked registration must stop deployment after one call, got $code / $global:ReviewInstallCalls." }
        if ((Invoke-Flow -Source Online -DownloadOnly) -ne 8 -or $global:ReviewDownloads -ne 1) { throw 'Download-only must work without a desktop session.' }
        $global:ReviewDiagnostics = 0
        if ((Invoke-Flow -CollectLogs) -ne 0 -or $global:ReviewDiagnostics -ne 1) { throw 'Limited diagnostics must work without a desktop session.' }
        # SYSTEM always runs in session 0 and only provisions.
        $global:ReviewSystem = $true
        $code = Invoke-Flow
        if ($code -eq 7 -or $global:ReviewInstallCalls -eq 0) { throw "SYSTEM in session 0 must still install, got $code / $global:ReviewInstallCalls" }
    } finally { $global:ReviewServiceSession = $false; $global:ReviewSystem = $false }
    Write-Host 'PASS: session 0 permits registration and stops on a confirmed denial. Download-only, diagnostics and SYSTEM remain available.'
} finally {
    $resolved = [IO.Path]::GetFullPath($testRoot)
    if ($resolved.StartsWith([IO.Path]::GetFullPath([IO.Path]::GetTempPath()), [StringComparison]::OrdinalIgnoreCase) -and (Split-Path $resolved -Leaf) -like 'store-flow-test-*') { Remove-Item -LiteralPath $resolved -Recurse -Force }
    Remove-Variable -Name ReviewSystem, ReviewServiceSession, ReviewDenyRegistration, ReviewItems, ReviewFailedApps, ReviewOutput -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable -Name ReviewReads, ReviewOnlineFixture, ReviewStaleCache, ReviewUnblocked, ReviewManifestError -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable -Name ReviewUnprovisioned, ReviewDesktopUser, ReviewWingetLeftOut, ReviewNotOffered, ReviewNoUsableStore, ReviewFamilies -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable -Name ReviewDiagnostics -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable -Name ReviewInstallCalls, ReviewRegistered, ReviewUnregistered, ReviewElevated, ReviewRelaunches, ReviewDownloads, ReviewIncomplete -Scope Global -ErrorAction SilentlyContinue
}
