$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$source = Join-Path $PSScriptRoot '..\install.ps1'
$tokens = $null; $errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$names = @('Get-PackageIdentity', 'Get-PublisherId', 'Read-PackageManifest', 'Get-PackageMetadata', 'Test-TargetDeviceFamily', 'Get-ProvisionedIdentity', 'Get-ArchRank', 'Get-PackageDependencyState', 'Format-MissingDependency', 'Get-DependencyInstallOrder', 'Select-NewerPackage', 'Test-SameOrNewerVersion')
foreach ($node in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
    if ($node.Name -in $names) { Invoke-Expression $node.Extent.Text }
}
function Write-Log { param($Message, $Level) }
$script:UserQueries = 0
function Get-AppxPackage { param($Name, $ErrorAction) $script:UserQueries++; return @() }
function Get-AppxProvisionedPackage { param([switch]$Online, $ErrorAction) return $script:ProvisionedFixtures }
function Assert { param($Condition, $Message) if (-not $Condition) { throw $Message } }
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$temp = Join-Path ([IO.Path]::GetTempPath()) ('store-selection-test-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $temp
function New-Fixture {
    param($Name, $Arch, $Version = '1.0.0.0', $Dependencies = '', [switch]$Framework)
    $path = Join-Path $temp ([guid]::NewGuid().ToString('N') + '.appx')
    $archive = [IO.Compression.ZipFile]::Open($path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        $entry = $archive.CreateEntry('AppxManifest.xml')
        $writer = New-Object IO.StreamWriter($entry.Open())
        try { $writer.Write('<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10"><Identity Name="' + $Name + '" Version="' + $Version + '" Publisher="CN=Test" ProcessorArchitecture="' + $Arch + '"/><Properties><Framework>' + $Framework.IsPresent.ToString().ToLowerInvariant() + '</Framework></Properties><Dependencies>' + $Dependencies + '</Dependencies></Package>') } finally { $writer.Dispose() }
    } finally { $archive.Dispose() }
    return [pscustomobject]@{ File = Get-Item $path; Identity = Get-PackageMetadata $path 'x64' 26100; Rank = Get-ArchRank $Arch 'x64' 26100 }
}
try {
    $script:ProvisionedFixtures = @(); $script:ProvisionedCache = $null
    $script:DoProvision = $false
    Assert ((Get-PublisherId 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US') -eq '8wekyb3d8bbwe') 'Publisher ID must match the known Microsoft publisher.'
    $native = New-Fixture 'Microsoft.WindowsStore' 'x64'
    $foreign = New-Fixture 'Microsoft.WindowsStore' 'arm64' '2.0.0.0'
    Assert ($native.Identity.Name -eq 'Microsoft.WindowsStore') 'Renamed package must use manifest identity.'
    $selected = $null
    foreach ($pkg in @($native, $foreign)) { if ($pkg.Rank -gt 0) { $selected = Select-NewerPackage $selected $pkg } }
    Assert ($selected.Identity.Arch -eq 'x64') 'Incompatible newer app must not win.'
    $emulated = New-Fixture 'Microsoft.WindowsStore' 'x86'
    Assert ((Select-NewerPackage $emulated $native).Identity.Arch -eq 'x64') 'Equal-version app must prefer native architecture.'
    # Xbox Identity Provider 2017.x is the legacy app; 12.x replaced it despite the lower number. Either order.
    $xboxNew = New-Fixture 'Microsoft.XboxIdentityProvider' 'x64' '12.130.16001.0'
    $xboxLegacy = New-Fixture 'Microsoft.XboxIdentityProvider' 'x64' '2017.523.613.1000'
    Assert ((Select-NewerPackage $xboxNew $xboxLegacy).Identity.Version -eq [version]'12.130.16001.0') 'Legacy Xbox Identity Provider 2017.x must not replace 12.x.'
    Assert ((Select-NewerPackage $xboxLegacy $xboxNew).Identity.Version -eq [version]'12.130.16001.0') 'Xbox Identity Provider 12.x must replace legacy 2017.x.'
    $xboxNewer = New-Fixture 'Microsoft.XboxIdentityProvider' 'x64' '12.131.0.0'
    Assert ((Select-NewerPackage $xboxNew $xboxNewer).Identity.Version -eq [version]'12.131.0.0') 'Newer 12.x must still win over older 12.x.'
    $base = New-Fixture 'Test.Base' 'x64' -Framework
    $dep = '<PackageDependency Name="Test.Base" Publisher="CN=Test" MinVersion="1.0.0.0"/>'
    $top = New-Fixture 'Test.Top' 'x64' -Framework -Dependencies $dep
    $app = New-Fixture 'Test.App' 'x64' -Dependencies '<PackageDependency Name="Test.Top" Publisher="CN=Test" MinVersion="1.0.0.0"/>'
    $order = @(Get-DependencyInstallOrder @($top, $base) @($app))
    Assert ($order[0].Identity.Name -eq 'Test.Base' -and $order[1].Identity.Name -eq 'Test.Top') 'Frameworks must install in dependency order.'
    $states = @{}; $users = @{}; $script:UserQueries = 0
    $second = New-Fixture 'Test.Other' 'x64' -Dependencies $dep
    foreach ($root in @($top, $second, $top)) {
        try { $null = Get-DependencyInstallOrder @() @($root) -States $states -UserPackages $users }
        catch { if ($_.Exception.Message -notlike '*Missing dependency*Test.Base*') { throw } }
    }
    Assert ($script:UserQueries -eq 1 -and $states.Count -eq 2) 'Preflight must share raw installed queries and resolve each package once.'
    $failed = $false
    try { $null = Get-DependencyInstallOrder @($top) @($app) } catch { $failed = $_.Exception.Message -like '*Missing dependency*Test.Base*' }
    Assert $failed 'Missing dependency must fail before installation.'
    $base.Identity.Dependencies = @([pscustomobject]@{ Name='Test.Top'; Publisher='CN=Test'; MinVersion=[version]'1.0.0.0'; Arch='x64' })
    $failed = $false
    try { $null = Get-DependencyInstallOrder @($top, $base) @() } catch { $failed = $_.Exception.Message -like '*cycle*' }
    Assert $failed 'Framework dependency cycle must fail.'
    $newOS = New-Fixture 'Test.NewOS' 'x64' -Dependencies '<TargetDeviceFamily Name="Windows.Desktop" MinVersion="10.0.99999.0"/>'
    Assert (-not $newOS.Identity.Supported) 'Unsupported minimum OS version must remain a filterable candidate.'
    Assert $native.Identity.Supported 'Compatible candidate in a mixed folder must remain usable.'
    $revisionPackage = New-Fixture 'Test.Revision' 'x64' -Dependencies '<TargetDeviceFamily Name="Windows.Desktop" MinVersion="10.0.26100.1000"/>'
    Assert (-not $revisionPackage.Identity.Supported) 'A package requiring a later update revision must remain unsupported.'
    $revisionMetadata = Get-PackageMetadata $revisionPackage.File.FullName 'x64' 26100 -Revision 1000
    Assert $revisionMetadata.Supported 'Installed update revision must satisfy the exact minimum version.'
    $olderRevisionMetadata = Get-PackageMetadata $revisionPackage.File.FullName 'x64' 26100 -Revision 999
    Assert (-not $olderRevisionMetadata.Supported) 'An older update revision must not satisfy the minimum version.'
    $script:DoProvision = $true
    $publisherId = Get-PublisherId 'CN=Test'
    $script:ProvisionedFixtures = @([pscustomobject]@{ PackageName = "Test.Top_1.0.0.0_x64__$publisherId" }); $script:ProvisionedCache = $null
    $provisionedOrder = @(Get-DependencyInstallOrder @() @($app))
    Assert ($provisionedOrder.Count -eq 0) 'Provisioned framework must satisfy dependencies without per-user registration.'
    $script:DoProvision = $false
    # A bundle with an incompatible payload listed first must choose its native payload.
    $bundlePath = Join-Path $temp 'renamed.msixbundle'
    $archive = [IO.Compression.ZipFile]::Open($bundlePath, [IO.Compression.ZipArchiveMode]::Create)
    try {
        $entry = $archive.CreateEntry('AppxMetadata/AppxBundleManifest.xml')
        $writer = New-Object IO.StreamWriter($entry.Open())
        try { $writer.Write('<Bundle><Identity Name="Microsoft.WindowsStore" Version="1.0.0.0" Publisher="CN=Test"/><Packages><Package Type="application" Architecture="arm64" FileName="arm.appx"/><Package Type="application" Architecture="x64" FileName="native.appx"/></Packages></Bundle>') } finally { $writer.Dispose() }
        $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $native.File.FullName, 'native.appx')
        $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $foreign.File.FullName, 'arm.appx')
    } finally { $archive.Dispose() }
    $bundle = Get-PackageMetadata $bundlePath 'x64' 26100
    Assert ($bundle.Arch -eq 'x64' -and $bundle.Name -eq 'Microsoft.WindowsStore') 'Bundle must select compatible native payload.'
    # App Installer bundles list a stub payload per architecture, with a backslash path, before the real one.
    $stubBundle = Join-Path $temp 'stub.msixbundle'
    $archive = [IO.Compression.ZipFile]::Open($stubBundle, [IO.Compression.ZipArchiveMode]::Create)
    try {
        $writer = New-Object IO.StreamWriter($archive.CreateEntry('AppxMetadata/AppxBundleManifest.xml').Open())
        try { $writer.Write('<Bundle xmlns:b5="urn:test"><Identity Name="Microsoft.DesktopAppInstaller" Version="2026.1.1.0" Publisher="CN=Test"/><Packages><b5:Package Type="application" Version="1.0.0.0" Architecture="x64" FileName="AppxMetadata\Stub\stub.appx" IsStub="true"/><Package Type="application" Version="1.5.0.0" Architecture="x64" FileName="Payload\native.appx"><Dependencies><TargetDeviceFamily Name="Windows.Universal" MinVersion="10.0.17763.0"/></Dependencies></Package></Packages></Bundle>') } finally { $writer.Dispose() }
        $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $native.File.FullName, 'Payload/native.appx')
    } finally { $archive.Dispose() }
    $stubbed = Get-PackageMetadata $stubBundle 'x64' 19044
    Assert ($stubbed.Arch -eq 'x64' -and $stubbed.Supported) 'A bundle must use its real payload, not the stub listed first.'
    Assert ($stubbed.Version -eq [version]'2026.1.1.0' -and $stubbed.PayloadVersion -eq [version]'1.5.0.0') 'A bundle must report both its own and its payload version.'
    # A neutral package needs frameworks of the machine's architecture.
    $neutralApp = New-Fixture 'Test.Neutral' 'neutral' -Dependencies '<PackageDependency Name="Test.Base" Publisher="CN=Test" MinVersion="1.0.0.0"/>'
    Assert ($neutralApp.Identity.Dependencies[0].Arch -eq 'x64') 'A neutral package must depend on native-architecture frameworks.'
    Write-Host 'PASS: package identity, architecture and Windows-version selection, dependency order, and bundle payloads.'
}
finally { Remove-Item -LiteralPath $temp -Recurse -Force }
