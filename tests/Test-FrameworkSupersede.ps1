#Requires -Version 5.1
# Reproduces the 2026-10-29 LTSC 2024 VM run: the Store service offered Microsoft.UI.Xaml.2.8 8.2501.31001.0 while
# 8.2511.26001.0 was already installed, so provisioning failed with "Element not found" and the run exited 5.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$tokens = $null; $parseErrors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..\install.ps1'), [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
$names = @('Wait-UserRegistration', 'Install-OnePackage', 'Find-InstalledFramework', 'Get-ProvisionedIdentity', 'Get-PackageIdentity', 'Get-PublisherId', 'Add-Failure', 'Format-ErrorText', 'Find-License', 'Test-InstallResult', 'Format-PackageLabel', 'Format-Brief', 'Invoke-Deployment', 'Test-SameOrNewerVersion', 'Test-StoreLicense', 'Read-PackageManifest', 'Copy-LicenseToFolder', 'Get-DeploymentErrorCode')
foreach ($node in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
    if ($node.Name -in $names) { . ([scriptblock]::Create($node.Extent.Text)) }
}
function Assert { param($Condition, $Message) if (-not $Condition) { throw $Message } }

$publisher = 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US'
$script:Log = New-Object System.Collections.Generic.List[string]
function Write-Log { param($Message, $Level = 'INFO', [switch]$Quiet, $Console) $script:Log.Add("[$Level] $Message") }
function Write-Item { param($Status, $Text, $Note) $script:Log.Add("ITEM $Status $Text ($Note)") }
$script:AppTitles = @{}
function Get-AppxProvisionedPackage { param([switch]$Online, $ErrorAction) foreach ($n in $script:ProvisionedNames) { [pscustomobject]@{ PackageName = $n } } }
function Get-AppxPackage {
    param($Name, [switch]$AllUsers, $ErrorAction)
    $source = if ($AllUsers) { $script:AllUsersPackages } else { $script:UserPackages }
    @($source | Where-Object Name -eq $Name)
}
function Add-AppxProvisionedPackage { param([switch]$Online, $PackagePath, $LicensePath, $Regions, [switch]$SkipLicense) $script:ProvisionCalls++; $script:LastLicense = $LicensePath; if ($script:ProvisionError) { throw $script:ProvisionError } }
function Add-AppxPackage { param($Path, [switch]$ForceTargetApplicationShutdown, [switch]$ForceUpdateFromAnyVersion) $script:InstallCalls++ }

function New-Installed($Version, $Arch = 'X64', $Status = 'Ok') { [pscustomobject]@{ Name = 'Microsoft.UI.Xaml.2.8'; Version = $Version; Architecture = $Arch; Publisher = $publisher; Status = $Status } }
$xaml = [pscustomobject]@{
    File     = [pscustomobject]@{ FullName = 'C:\pkgs\Microsoft.UI.Xaml.2.8_8.2501.31001.0_x64__8wekyb3d8bbwe.appx'; Name = 'Microsoft.UI.Xaml.2.8_8.2501.31001.0_x64__8wekyb3d8bbwe.appx' }
    Identity = [pscustomobject]@{ Name = 'Microsoft.UI.Xaml.2.8'; Version = [version]'8.2501.31001.0'; Arch = 'x64'; Family = 'Microsoft.UI.Xaml.2.8_8wekyb3d8bbwe'; Publisher = $publisher }
}
$store = [pscustomobject]@{
    File     = [pscustomobject]@{ FullName = 'C:\pkgs\store.msixbundle'; Name = 'store.msixbundle' }
    Identity = [pscustomobject]@{ Name = 'Microsoft.WindowsStore'; Version = [version]'22609.1401.8.0'; Arch = 'x64'; Family = 'Microsoft.WindowsStore_8wekyb3d8bbwe'; Publisher = $publisher
        Dependencies = @([pscustomobject]@{ Name = 'Microsoft.UI.Xaml.2.8'; Publisher = $publisher; MinVersion = [version]'8.2310.30001.0'; Arch = 'x64' }) }
}
$deploymentError = "Element not found.`r`n"

function Reset-State {
    param($Provisioned = @(), $User = @(), $AllUsers = @(), $ProvisionError = $null)
    $script:ProvisionedNames = $Provisioned; $script:UserPackages = $User; $script:AllUsersPackages = $AllUsers
    $script:ProvisionError = $ProvisionError; $script:ProvisionCalls = 0; $script:InstallCalls = 0
    $script:FailCount = 0; $script:Failures = New-Object System.Collections.Generic.List[string]
    $script:SupersededFrameworks = New-Object System.Collections.Generic.List[string]
    $script:ProvisionedCache = $null; $script:Log.Clear()
    $script:DoProvision = $true; $script:IsSystem = $false; $script:IsOnline = $true; $script:LicenseDirs = @()
    $script:LiveUi = $false; $script:InstallPosition = ''; $script:Counts = @{ Installed = 0; Present = 0; Failed = 0 }
    $script:RegistrationGraceSeconds = 0
    $script:RegistrationAttempts = 0
    $script:RegistrationBlocked = $false
}

# 1. Newer framework already provisioned: no older provisioning attempt, no failure.
Reset-State -Provisioned @('Microsoft.UI.Xaml.2.8_8.2511.26001.0_x64__8wekyb3d8bbwe') -User @(New-Installed '8.2511.26001.0') -AllUsers @(New-Installed '8.2511.26001.0')
$ok = Install-OnePackage -Package $xaml -IsFramework
Assert ($ok -and $script:FailCount -eq 0) 'A newer provisioned framework must not count as a failure.'
Assert ($script:ProvisionCalls -eq 0 -and $script:InstallCalls -eq 0) 'Older framework copies must not be deployed over newer ones.'

# 2. The VM case: newer installed but provisioning still rejects the older copy. Deferred to verification.
Reset-State -User @(New-Installed '8.2511.26001.0') -AllUsers @(New-Installed '8.2511.26001.0') -ProvisionError $deploymentError
$ok = Install-OnePackage -Package $xaml -IsFramework
Assert ($ok -and $script:FailCount -eq 0 -and $script:SupersededFrameworks.Count -eq 1) 'A provisioning rejection caused by a newer framework must be deferred, not counted.'
Assert ($script:InstallCalls -eq 0) 'Current-user registration must be skipped when a newer framework is registered.'
Assert (-not ($script:Log | Where-Object { $_ -match '\r|\n' })) 'Multi-line deployment errors must be logged on one line.'
Assert (@($script:Log | Where-Object { $_ -like 'ITEM *' }).Count -eq 1 -and ($script:Log -match '^ITEM SKIP .*version 8\.2511\.26001\.0 already installed')) 'The console must show one SKIP line naming the newer version.'

# 2a. Verification counts the failure when new users would lack the dependency.
$script:ProvisionedNames = @('Microsoft.WindowsStore_22609.1401.8.0_neutral_~_8wekyb3d8bbwe'); $script:UserPackages += [pscustomobject]@{ Name = 'Microsoft.WindowsStore'; Version = '22609.1401.8.0'; Status = 'Ok'; Publisher = $publisher }
$storeRegistered = Test-InstallResult -Applications @($store)
Assert ($storeRegistered -and $script:FailCount -eq 1) 'A dependency missing for new users must be a partial failure.'

# 2b. Verification passes when a newer provisioned framework satisfies the dependency.
$script:FailCount = 0; $script:Failures.Clear()
$script:ProvisionedNames += 'Microsoft.UI.Xaml.2.8_8.2511.26001.0_x64__8wekyb3d8bbwe'
$storeRegistered = Test-InstallResult -Applications @($store)
Assert ($storeRegistered -and $script:FailCount -eq 0) 'A newer provisioned framework satisfies the Store dependency.'

# 2c. A framework's own dependency is checked too (app -> UI.Xaml -> nested framework).
$script:FailCount = 0; $script:Failures.Clear()
$nestedDep = [pscustomobject]@{ Name = 'Microsoft.Nested.Framework'; Publisher = $publisher; MinVersion = [version]'1.0.0.0'; Arch = 'x64' }
$xamlWithDep = [pscustomobject]@{ File = $xaml.File; Identity = [pscustomobject]@{ Name = $xaml.Identity.Name; Version = $xaml.Identity.Version; Arch = 'x64'; Family = $xaml.Identity.Family; Publisher = $publisher; Dependencies = @($nestedDep) } }
$null = Test-InstallResult -Applications @($store) -Frameworks @($xamlWithDep)
Assert ($script:FailCount -eq 1) 'A nested framework missing for new users must be a partial failure.'

# 2d. An unprovisioned app is not reported as verified.
$script:FailCount = 0; $script:Failures.Clear(); $script:Log.Clear()
$script:ProvisionedNames = @('Microsoft.UI.Xaml.2.8_8.2511.26001.0_x64__8wekyb3d8bbwe')
$null = Test-InstallResult -Applications @($store)
Assert ($script:FailCount -eq 1 -and ($script:Log -match 'ITEM WARN New users: 0 of 1 attempted')) 'Missing provisioning must show a zero count and a warning.'

# 2e. A registration Windows is still finishing (2026-11-24 LTSC 2024 VM: App Installer missing for a moment while its
#     language pack was added) is waited for; one that never appears is still a failure.
$script:ProvisionedNames = @('Microsoft.WindowsStore_22609.1401.8.0_neutral_~_8wekyb3d8bbwe', 'Microsoft.UI.Xaml.2.8_8.2511.26001.0_x64__8wekyb3d8bbwe')
$script:UserPackages = @(); $script:Sleeps = 0
function Start-Sleep { param($Seconds) $script:Sleeps++; if ($script:Sleeps -eq 2) { $script:UserPackages = @([pscustomobject]@{ Name = 'Microsoft.WindowsStore'; Version = '22609.1401.8.0'; Status = 'Ok'; Publisher = $publisher }) } }
$script:FailCount = 0; $script:Failures.Clear(); $script:RegistrationGraceSeconds = 20
Assert ((Test-InstallResult -Applications @($store)) -and $script:FailCount -eq 0 -and $script:Sleeps -eq 2) 'A registration that appears within the grace period must pass without waiting longer.'
$script:UserPackages = @(); $script:Sleeps = 100; $script:FailCount = 0; $script:Failures.Clear(); $script:RegistrationGraceSeconds = 3
Assert (-not (Test-InstallResult -Applications @($store)) -and $script:FailCount -eq 1 -and $script:Sleeps -eq 103) 'A registration that never appears must fail after the grace period.'
$script:Log.Clear()
$failed = @{ 'Microsoft.WindowsStore' = @{ Registration = $true } }
$result = Test-InstallResult -Applications @($store) -FailedApps $failed
Assert (-not $result -and $script:FailCount -eq 1 -and $script:Sleeps -eq 103) 'A reported deployment failure must not be counted twice or incur the grace period.'
Assert (($script:Log -match 'ITEM WARN This user: 0 of 1 attempted') -and ($script:Log -match 'ITEM OK New users: 1 of 1 attempted')) 'Report provisioning independently of failed registration.'
$script:ProvisionedNames = @()
$null = Test-InstallResult -Applications @($store) -FailedApps $failed
Assert ($script:FailCount -eq 2 -and $script:Failures[-1] -match 'not provisioned') 'A registration error must not hide missing provisioning.'
$failed['Microsoft.WindowsStore'].Provisioning = $true
$null = Test-InstallResult -Applications @($store) -FailedApps $failed
Assert ($script:FailCount -eq 2) 'Reported provisioning and registration errors must not be counted again.'
Remove-Item Function:\Start-Sleep; $script:RegistrationGraceSeconds = 0

foreach ($provisioned in '', 'Microsoft.WindowsStore_1.0.0.0_neutral_~_8wekyb3d8bbwe') {
    Reset-State -Provisioned @($provisioned | Where-Object { $_ })
    $script:IsSystem = $true
    Assert (-not (Test-InstallResult @($store))) 'SYSTEM must reject missing or outdated Store provisioning.'
}
Reset-State -Provisioned @('Microsoft.WindowsStore_22609.1401.8.0_neutral_~_8wekyb3d8bbwe')
$script:IsSystem = $true
Assert (Test-InstallResult @($store)) 'SYSTEM must accept a provisioned Store even with a separate dependency warning.'
Reset-State
$script:DoProvision = $false
$userStore = [pscustomobject]@{ Name = 'Microsoft.WindowsStore'; Version = '1.0.0.0'; Status = 'Ok'; Publisher = $publisher }
$script:UserPackages = @($userStore)
Assert (-not (Test-InstallResult @($store))) 'Old registration must fail verification.'
$userStore.Version = '22610.0.0.0'; $userStore.Publisher = 'CN=Other'
Assert (-not (Test-InstallResult @($store))) 'Wrong publisher must fail verification.'
$userStore.Publisher = $publisher
Assert (Test-InstallResult @($store)) 'A newer registration must pass verification.'


# 3. A provisioning error without a newer framework remains a failure.
Reset-State -ProvisionError $deploymentError
$ok = Install-OnePackage -Package $xaml -IsFramework
Assert ((-not $ok) -and $script:FailCount -eq 1 -and $script:InstallCalls -eq 1) 'A genuine provisioning failure must be counted.'

# 4. An older installed version does not suppress deployment.
Reset-State -User @(New-Installed '8.2310.30001.0') -AllUsers @(New-Installed '8.2310.30001.0')
$ok = Install-OnePackage -Package $xaml -IsFramework
Assert ($ok -and $script:ProvisionCalls -eq 1 -and $script:InstallCalls -eq 1) 'An older framework must be upgraded.'

# 5. Other architectures do not count as the same framework.
Reset-State -User @(New-Installed '8.2511.26001.0' 'X86') -AllUsers @(New-Installed '8.2511.26001.0' 'X86') -ProvisionError $deploymentError
$null = Install-OnePackage -Package $xaml -IsFramework
Assert ($script:FailCount -eq 1) 'An x86 framework must not excuse an x64 provisioning failure.'

# 6. A current-user copy that needs repair is re-registered, not skipped.
Reset-State -Provisioned @('Microsoft.UI.Xaml.2.8_8.2511.26001.0_x64__8wekyb3d8bbwe') -User @(New-Installed '8.2511.26001.0' 'X64' 'NeedsRemediation') -AllUsers @(New-Installed '8.2511.26001.0')
$null = Install-OnePackage -Package $xaml -IsFramework
Assert ($script:InstallCalls -eq 1) 'An unhealthy registered framework must not suppress registration.'

# 7. Apps follow the same rule: a Store that updated itself is neither rolled back nor reported as a failure.
function New-App($Name, $Version, $Status = 'Ok') { [pscustomobject]@{ Name = $Name; Version = $Version; Architecture = 'X64'; Publisher = $publisher; Status = $Status } }
# A unique folder that is never created: Find-License must not pick up license files that happen to exist on the host.
$fixtureDir = Join-Path ([IO.Path]::GetTempPath()) ('store-fixture-' + [guid]::NewGuid().ToString('N'))
function New-AppPackage($Name, $Version, $PayloadVersion = $Version) {
    [pscustomobject]@{
        File     = [pscustomobject]@{ FullName = (Join-Path $fixtureDir "$Name.msixbundle"); Name = "$Name.msixbundle" }
        Identity = [pscustomobject]@{ Name = $Name; Version = [version]$Version; PayloadVersion = [version]$PayloadVersion; Arch = 'x64'; Family = "${Name}_8wekyb3d8bbwe"; Publisher = $publisher; Dependencies = @() }
    }
}
$storeApp = New-AppPackage 'Microsoft.WindowsStore' '22609.1401.8.0'
Reset-State -Provisioned @('Microsoft.WindowsStore_22610.1401.8.0_neutral_~_8wekyb3d8bbwe') -User @(New-App 'Microsoft.WindowsStore' '22610.1401.8.0') -AllUsers @(New-App 'Microsoft.WindowsStore' '22610.1401.8.0')
$ok = Install-OnePackage -Package $storeApp
Assert ($ok -and $script:FailCount -eq 0 -and $script:ProvisionCalls -eq 0 -and $script:InstallCalls -eq 0) 'A newer installed Store must be left alone.'
Assert ($script:Log -match '^ITEM SKIP .*version 22610\.1401\.8\.0 already installed') 'A newer installed Store must be reported as SKIP with its version.'
Assert ($script:Counts.Present -eq 1) 'A skipped app counts as already present in the summary.'

# 8. An older installed app is upgraded.
Reset-State -Provisioned @('Microsoft.WindowsStore_22000.1.1.0_neutral_~_8wekyb3d8bbwe') -User @(New-App 'Microsoft.WindowsStore' '22000.1.1.0') -AllUsers @(New-App 'Microsoft.WindowsStore' '22000.1.1.0')
$ok = Install-OnePackage -Package $storeApp
Assert ($ok -and $script:ProvisionCalls -eq 1 -and $script:InstallCalls -eq 1 -and $script:Counts.Installed -eq 1) 'An older installed Store must be upgraded.'

# 9. A registered bundle app reports its payload version (App Installer 2026.x registers as 1.29.x).
$wingetApp = New-AppPackage 'Microsoft.DesktopAppInstaller' '2026.917.151.0' '1.29.380.0'
Reset-State -Provisioned @('Microsoft.DesktopAppInstaller_2026.917.151.0_neutral_~_8wekyb3d8bbwe') -User @(New-App 'Microsoft.DesktopAppInstaller' '1.29.380.0')
$ok = Install-OnePackage -Package $wingetApp
Assert ($ok -and $script:ProvisionCalls -eq 0 -and $script:InstallCalls -eq 0) 'The same App Installer must be recognised by its payload version.'

# 10. Xbox Identity Provider version numbers are not monotonic: legacy 2017.x is replaced by 12.x.
$xboxApp = New-AppPackage 'Microsoft.XboxIdentityProvider' '12.130.16001.0'
Reset-State -Provisioned @('Microsoft.XboxIdentityProvider_2017.523.613.1000_neutral_~_8wekyb3d8bbwe') -User @(New-App 'Microsoft.XboxIdentityProvider' '2017.523.613.1000')
$ok = Install-OnePackage -Package $xboxApp
Assert ($ok -and $script:ProvisionCalls -eq 1 -and $script:InstallCalls -eq 1) 'The legacy Xbox Identity Provider must be replaced.'

# 11. Provisioning an app that is rejected because a newer copy is installed is deferred to verification.
Reset-State -AllUsers @(New-App 'Microsoft.WindowsStore' '22610.1401.8.0') -ProvisionError $deploymentError
$ok = Install-OnePackage -Package $storeApp
Assert ($ok -and $script:FailCount -eq 0) 'A provisioning rejection caused by a newer installed app must not count as a failure.'

# 12. App Installer without a license is installed but flagged: winget would report "No applicable app licenses found".
$wingetPkg = New-AppPackage 'Microsoft.DesktopAppInstaller' '2026.917.151.0' '1.29.380.0'
Reset-State; $script:IsOnline = $false
$ok = Install-OnePackage -Package $wingetPkg
Assert ($ok -and $script:FailCount -eq 1 -and ($script:Log -match '^ITEM WARN .*winget will not run')) 'App Installer without a license must be a WARN line and a partial failure offline.'
Reset-State
$ok = Install-OnePackage -Package $wingetPkg
Assert ($ok -and $script:FailCount -eq 0 -and ($script:Log -match '^ITEM WARN')) 'Online, the failed license download is counted once, not again per package.'

# 13. Licenses are recognised by their content, and a license found later is added to an installed App Installer.
$licenseDir = Join-Path ([IO.Path]::GetTempPath()) ('store-license-test-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $licenseDir
try {
    $family = 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe'
    $licenseXml = '<License xmlns="urn:schemas-microsoft-com:windows:store:licensing:ls"><Binding Binding_Type="Machine"><PFM>microsoft.desktopappinstaller_8wekyb3d8bbwe</PFM></Binding><Signature xmlns="http://www.w3.org/2000/09/xmldsig#"/></License>'
    $released = Join-Path $licenseDir 'e53e159d00e04f729cc2180cffd1c02e_License1.xml'
    Set-Content -LiteralPath $released -Value $licenseXml
    Set-Content -LiteralPath (Join-Path $licenseDir 'other_License1.xml') -Value $licenseXml.Replace('microsoft.desktopappinstaller', 'microsoft.windowsstore')
    Set-Content -LiteralPath (Join-Path $licenseDir 'unsigned.xml') -Value $licenseXml.Replace('<Signature xmlns="http://www.w3.org/2000/09/xmldsig#"/>', '')
    Assert (Test-StoreLicense $released $family) 'A signed license for the family must be accepted, whatever its case.'
    Assert (-not (Test-StoreLicense (Join-Path $licenseDir 'other_License1.xml') $family)) 'A license for another family must be rejected.'
    Assert (-not (Test-StoreLicense (Join-Path $licenseDir 'unsigned.xml') $family)) 'An unsigned license must be rejected.'

    $wingetPkg.File = [pscustomobject]@{ FullName = (Join-Path $licenseDir 'winget.msixbundle'); Name = 'winget.msixbundle' }
    Reset-State -Provisioned @('Microsoft.DesktopAppInstaller_2026.917.151.0_neutral_~_8wekyb3d8bbwe') -User @(New-App 'Microsoft.DesktopAppInstaller' '1.29.380.0') -AllUsers @(New-App 'Microsoft.DesktopAppInstaller' '1.29.380.0')
    $ok = Install-OnePackage -Package $wingetPkg
    Assert ($ok -and $script:ProvisionCalls -eq 1 -and $script:InstallCalls -eq 0 -and $script:LastLicense -eq $released) 'An installed App Installer must be provisioned again with the license found by its content.'
    Assert ($script:Log -match '^ITEM OK .*license added') 'The result line must say the license was added.'

    # A rejected license is a failure even though the app itself is installed: winget still would not run.
    Reset-State -Provisioned @('Microsoft.DesktopAppInstaller_2026.917.151.0_neutral_~_8wekyb3d8bbwe') -User @(New-App 'Microsoft.DesktopAppInstaller' '1.29.380.0') -AllUsers @(New-App 'Microsoft.DesktopAppInstaller' '1.29.380.0') -ProvisionError 'The license is not valid.'
    $ok = Install-OnePackage -Package $wingetPkg
    Assert ((-not $ok) -and $script:FailCount -eq 1 -and ($script:Log -match '^ITEM FAIL')) 'A failed license repair must not be reported as success.'

    Reset-State -Provisioned @('Microsoft.DesktopAppInstaller_2027.1.1.0_neutral_~_8wekyb3d8bbwe') -User @(New-App 'Microsoft.DesktopAppInstaller' '1.30.0.0')
    $null = Install-OnePackage -Package $wingetPkg
    Assert ($script:ProvisionCalls -eq 0) 'A newer installed App Installer must not be replaced to add a license.'

    # A license found beside the script is copied into the package folder, so a download-only folder is complete.
    $packages = Join-Path $licenseDir 'packages'
    $null = New-Item -ItemType Directory -Path $packages
    $copied = Copy-LicenseToFolder -Path $released -Destination $packages -Family $family
    Assert ($copied -eq (Join-Path $packages "$family.xml") -and (Test-StoreLicense $copied $family)) 'A license from another folder must be copied into the package folder.'
    Assert ((Copy-LicenseToFolder -Path $released -Destination $licenseDir -Family $family) -eq $released) 'A license already in the package folder is used where it is.'
    Assert ($script:Log -match 'ITEM OK App Installer license .*reused') 'Reusing a local license must be visible.'
    $script:Log.Clear()
    $null = Copy-LicenseToFolder -Path $copied -Destination $packages -Family $family
    Assert ($script:Log -match 'ITEM OK App Installer license .*reused') 'A cached family-named license must be reported too.'

    # A file with the expected name is used only when it really is the license: a truncated or unrelated file must
    # not reach Add-AppxProvisionedPackage, and must not hide a valid license elsewhere in the folder.
    $nameDir = Join-Path $licenseDir 'byname'
    $null = New-Item -ItemType Directory -Path $nameDir
    $wingetIdentity = [pscustomobject]@{ Name = 'Microsoft.DesktopAppInstaller'; Family = $family }
    $exact = Join-Path $nameDir "$family.xml"
    Set-Content -LiteralPath $exact -Value 'not a license'
    Set-Content -LiteralPath (Join-Path $nameDir 'Microsoft.DesktopAppInstaller_old.xml') -Value '<License/>'
    Assert ($null -eq (Find-License -PackagePath (Join-Path $nameDir 'winget.msixbundle') -Identity $wingetIdentity)) 'Files that only have a license name must be ignored.'
    Assert ($script:Log -match "^\[WARN\] Ignoring .*$([regex]::Escape("$family.xml")): not a signed license") 'An ignored license file must be logged.'
    $valid = Join-Path $nameDir 'e53e159d00e04f729cc2180cffd1c02e_License1.xml'
    Set-Content -LiteralPath $valid -Value $licenseXml
    Assert ((Find-License -PackagePath (Join-Path $nameDir 'winget.msixbundle') -Identity $wingetIdentity) -eq $valid) 'A valid license must win over an invalid file with the expected name.'
    Set-Content -LiteralPath $exact -Value $licenseXml
    Assert ((Find-License -PackagePath (Join-Path $nameDir 'winget.msixbundle') -Identity $wingetIdentity) -eq $exact) 'A valid <PackageFamilyName>.xml must still be preferred.'
} finally { Remove-Item -LiteralPath $licenseDir -Recurse -Force }


function Test-IsServiceSession { $script:ServiceSession }
function Add-AppxPackage { param($Path, [switch]$ForceTargetApplicationShutdown) throw $script:RegistrationError }
foreach ($case in @(
    @($true, 0, '0x80070005', $true),
    @($false, 0, '0x80070005', $false),
    @($true, 1, '0x80070005', $false),
    @($true, 0, '0x80073CF0', $false)
)) {
    Reset-State
    $script:ServiceSession, $script:RegistrationAttempts, $script:RegistrationError, $expected = $case
    $ok = Install-OnePackage -Package $xaml -IsFramework
    Assert (-not $ok -and $script:FailCount -eq 1) 'Registration errors must still count as failures.'
    Assert ($script:RegistrationBlocked -eq $expected) "Unexpected session stop for $case"
}

# Registration must close only the app being replaced, not every app that shares a framework with it.
function Add-AppxPackage {
    param($Path, [switch]$ForceApplicationShutdown, [switch]$ForceTargetApplicationShutdown)
    $script:Closing = "all=$ForceApplicationShutdown target=$ForceTargetApplicationShutdown"
}
Reset-State
Assert (Install-OnePackage -Package $xaml -IsFramework) 'The framework must be registered.'
Assert ($script:Closing -eq 'all=False target=True') "Registration must not close unrelated apps: $($script:Closing)"

# An older Store that is open: Windows finishes its own, postponed update moments after our registration failed.
function New-StoreCopy($Version) { [pscustomobject]@{ Name = 'Microsoft.WindowsStore'; Version = $Version; Architecture = 'X64'; Publisher = $publisher; Status = 'Ok' } }
function Add-AppxPackage { param($Path, [switch]$ForceTargetApplicationShutdown) throw $script:RegistrationError }
function Start-Sleep { param($Seconds) $script:Sleeps++; if ($script:Sleeps -eq $script:CompletesAfter) { $script:UserPackages = @(New-StoreCopy '22609.1401.8.0') } }
foreach ($case in @(@('0x80073CF9', 2, $true, 2), @('0x80073CF9', 0, $false, 5), @('0x80073CF0', 2, $false, 0))) {
    Reset-State -User @(New-StoreCopy '12107.1001.15.0')
    $script:RegistrationGraceSeconds = 5; $script:Sleeps = 0
    $hresult, $script:CompletesAfter, $expectedOk, $expectedSleeps = $case
    $script:RegistrationError = "Deployment failed with HRESULT: $hresult, Install failed."
    $ok = Install-OnePackage -Package $store
    Assert ([bool]$ok -eq $expectedOk -and $script:FailCount -eq [int](-not $expectedOk)) "Unexpected result for $($case -join ' '): $ok"
    Assert ($script:Sleeps -eq $expectedSleeps) "Unexpected wait for $($case -join ' '): $($script:Sleeps)"
}
Remove-Item Function:\Start-Sleep

Write-Host 'PASS: superseded frameworks and newer installed apps are skipped or deferred to verification, older apps are upgraded, real failures are counted, errors log on one line, and App Installer gets its license.'
