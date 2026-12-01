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
function Test-CanPromptForElevation { $true }
function Invoke-Relaunch { param([switch]$Elevate) $global:ReviewRelaunches++; 0 }
function Save-OnlinePackages { $global:ReviewDownloads++; throw 'offline (test)' }
# The test packages are unsigned: accept the folder's packages as if store-packages.json had verified them.
function Test-OfflineManifest { param($Directory, $OsArch, $Build, $Families) Get-ChildItem -LiteralPath $Directory -Filter '*.appx' -File }
function Test-IsSystemAccount { $false }
function Get-OsArch { 'x64' }
function Get-ItemProperty { param($Path) [pscustomobject]@{ CurrentBuildNumber = '26100'; UBR = 0 } }
function Unblock-File { [CmdletBinding()]param([Parameter(ValueFromPipeline)]$InputObject) process {} }
function Install-OnePackage {
    param($Package, [switch]$IsFramework)
    $global:ReviewInstallCalls++
    if ($global:ReviewUnregistered -notcontains $Package.Identity.Name) { $global:ReviewRegistered += $Package.Identity.Name }
    $true
}
function Get-AppxPackage { param($Name, [switch]$AllUsers, $ErrorAction) if ($global:ReviewRegistered -contains $Name) { [pscustomobject]@{ Name = $Name; Version = '1.0.0.0'; Status = 'Ok' } } }
function Get-AppxProvisionedPackage { param([switch]$Online, $ErrorAction) }
function Get-ServiceStartValue { param($Name) 3 }
function Test-ServiceCanStart { param($Name) $true }
function Get-PolicyValue { param($Hive, $Key, $Name) }
function Test-WingetCommand { $true }
function Start-Sleep { param($Seconds, $Milliseconds) }
'@
$bodyText = $body.Extent.Text
$offset = $mainTry.Extent.StartOffset - $body.Extent.StartOffset
$bodyText = $bodyText.Insert($offset, $mocks + "`n")
$bodyText = $bodyText.Substring(1, $bodyText.Length - 2)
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
function Invoke-Flow($WorkDir = $testRoot, $Source = 'Local', [hashtable] $Bound = @{}) {
    $global:ReviewInstallCalls = 0
    $global:ReviewRegistered = @()
    $global:ReviewRelaunches = 0
    $global:ReviewDownloads = 0
    $invocation = @{ Params = @{ WorkDir=$WorkDir; LogDir=(Join-Path $testRoot 'Logs'); Source=$Source; DownloadDir=''; DownloadTimeoutSeconds=1; DownloadOnly=$false; KeepDownloads=$false; NoProvision=$true; SkipWinget=$false }; Bound=$Bound; ScriptPath=$null; ScriptText='' }
    $result = @(New-Module -Name StoreFlowTest -ArgumentList $invocation -ReturnResult -ScriptBlock $moduleScript)
    return $result[-1]
}
$global:ReviewUnregistered = @()
$global:ReviewElevated = $null   # $null: elevated, as in the other tests (the installer runs under StrictMode)
try {
    $null = New-TestPackage Microsoft.WindowsStore
    $code = Invoke-Flow
    if ($code -ne 5 -or $global:ReviewInstallCalls -ne 1) { throw "Store-only local flow expected code5 and one install, got $code / $global:ReviewInstallCalls" }
    foreach ($name in 'Microsoft.StorePurchaseApp','Microsoft.XboxIdentityProvider','Microsoft.DesktopAppInstaller') { $null = New-TestPackage $name }
    $null = New-TestPackage Microsoft.WindowsStore arm64 9.0.0.0
    $code = Invoke-Flow
    if ($code -ne 0 -or $global:ReviewInstallCalls -ne 4) { throw "Complete mixed-architecture flow expected code0/four installs, got $code / $global:ReviewInstallCalls" }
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
    $null = New-TestPackage Microsoft.XboxIdentityProvider x64 2.0.0.0 '<PackageDependency Name="Missing.Framework" Publisher="CN=Microsoft Corporation" MinVersion="1.0.0.0"/>'
    $code = Invoke-Flow
    if ($code -ne 5 -or $global:ReviewInstallCalls -ne 3) { throw "Optional app with a missing dependency must be skipped without blocking the Store, got $code / $global:ReviewInstallCalls" }
    $null = New-TestPackage Microsoft.WindowsStore x64 2.0.0.0 '<PackageDependency Name="Missing.Framework" Publisher="CN=Microsoft Corporation" MinVersion="1.0.0.0"/>'
    $code = Invoke-Flow
    if ($code -ne 4 -or $global:ReviewInstallCalls -ne 0) { throw "Missing dependency should reject before any install, got $code / $global:ReviewInstallCalls" }
    # Only frameworks an app declares are installed: four apps plus the one declared framework.
    $null = New-TestPackage Missing.Framework x64 1.0.0.0 '' 'CN=Microsoft Corporation' -Framework
    $null = New-TestPackage Unused.Framework x64 1.0.0.0 '' 'CN=Microsoft Corporation' -Framework
    $code = Invoke-Flow
    if ($code -ne 0 -or $global:ReviewInstallCalls -ne 5) { throw "Undeclared framework must be skipped, got $code / $global:ReviewInstallCalls" }
    # Only the Store set is installed: an unrelated package sharing the folder is ignored.
    $null = New-TestPackage Contoso.Unrelated
    $code = Invoke-Flow
    if ($code -ne 0 -or $global:ReviewInstallCalls -ne 5) { throw "Unrelated package must be ignored, got $code / $global:ReviewInstallCalls" }
    Write-Host 'PASS: actual installer orchestration resolves relative folders, reports partial sets, selects usable apps, skips optional apps with missing dependencies, rejects missing Store dependencies before installation, skips undeclared frameworks, and ignores unrelated packages.'

    # -Source Auto uses a folder only when a download made it: a Store package without store-packages.json is often a
    # leftover from another guide (in Downloads, say), so the run downloads instead and says how to use the folder.
    $code = Invoke-Flow -Source Auto
    if ($code -ne 8 -or $global:ReviewDownloads -ne 1 -or $global:ReviewInstallCalls -ne 0) { throw "Auto without store-packages.json must download instead of installing the folder, got $code / $global:ReviewDownloads download(s) / $global:ReviewInstallCalls install(s)" }
    $latestLog = Get-ChildItem -LiteralPath (Join-Path $testRoot 'Logs') -Filter '*.log' | Sort-Object LastWriteTime | Select-Object -Last 1
    if ((Get-Content -LiteralPath $latestLog.FullName -Raw) -notmatch 'no store-packages\.json.*-Source Local') { throw 'Auto must say why it ignored the local Store package and how to use it.' }
    $null = New-Item -ItemType File -Path (Join-Path $testRoot 'store-packages.json')
    try { $code = Invoke-Flow -Source Auto } finally { Remove-Item -LiteralPath (Join-Path $testRoot 'store-packages.json') }
    if ($code -ne 0 -or $global:ReviewDownloads -ne 0 -or $global:ReviewInstallCalls -ne 5) { throw "Auto with store-packages.json must install the folder, got $code / $global:ReviewDownloads download(s) / $global:ReviewInstallCalls install(s)" }
    Write-Host 'PASS: -Source Auto installs a downloaded folder (store-packages.json) and downloads instead of using stray Store packages.'

    # Without administrator rights the installer asks once (UAC). The copy that request starts must not ask again:
    # when Windows runs it without administrator rights (UAC turned off, a standard user) it would open window after window.
    $global:ReviewElevated = $false
    try {
        $code = Invoke-Flow
        if ($code -ne 0 -or $global:ReviewRelaunches -ne 1 -or $global:ReviewInstallCalls -ne 0) { throw "A run without administrator rights must ask for them once, got $code / $global:ReviewRelaunches relaunch(es)" }
        $code = Invoke-Flow -Bound @{ ElevatedRelaunch = $true; PauseAtEnd = $true }
        if ($code -ne 1 -or $global:ReviewRelaunches -ne 0 -or $global:ReviewInstallCalls -ne 0) { throw "A UAC relaunch still without administrator rights must stop with exit 1, got $code / $global:ReviewRelaunches relaunch(es)" }
    } finally { $global:ReviewElevated = $null }
    Write-Host 'PASS: a UAC relaunch that still lacks administrator rights stops with exit 1 instead of asking again.'

    # A standard user started it and an administrator approved UAC: the window runs as the administrator, so
    # -NoProvision (Invoke-Flow's default) would install for the wrong account. The same account must run as usual.
    $code = Invoke-Flow -Bound @{ ElevatedRelaunch = $true; LaunchedBy = 'OTHER-PC\standarduser' }
    if ($code -ne 7 -or $global:ReviewInstallCalls -ne 0) { throw "-NoProvision for another account must stop with exit 7 before installing, got $code / $global:ReviewInstallCalls install(s)" }
    $code = Invoke-Flow -Bound @{ ElevatedRelaunch = $true; LaunchedBy = "$env:USERDOMAIN\$env:USERNAME" }
    if ($code -ne 0 -or $global:ReviewInstallCalls -eq 0) { throw "A UAC relaunch for the same account must install as usual, got $code / $global:ReviewInstallCalls install(s)" }
    Write-Host 'PASS: -NoProvision stops when an administrator approved UAC for another account.'
} finally {
    $resolved = [IO.Path]::GetFullPath($testRoot)
    if ($resolved.StartsWith([IO.Path]::GetFullPath([IO.Path]::GetTempPath()), [StringComparison]::OrdinalIgnoreCase) -and (Split-Path $resolved -Leaf) -like 'store-flow-test-*') { Remove-Item -LiteralPath $resolved -Recurse -Force }
    Remove-Variable -Name ReviewInstallCalls, ReviewRegistered, ReviewUnregistered, ReviewElevated, ReviewRelaunches, ReviewDownloads -Scope Global -ErrorAction SilentlyContinue
}
