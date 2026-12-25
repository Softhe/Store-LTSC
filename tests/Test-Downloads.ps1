#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$tokens = $null; $parseErrors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..\install.ps1'), [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
foreach ($name in @('Format-AppTitle', 'Test-OfflineManifest', 'Save-OnlinePackages', 'Test-PackageFile', 'Save-PackageDownload', 'Save-OnlinePackage', 'Add-Failure', 'Get-PublisherId', 'Assert-DiskSpace', 'Get-FreeBytes', 'Get-Fe3Timestamp', 'Test-DiskFullError', 'Test-PermanentWebError', 'Invoke-WithRetry')) {
    $node = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }.GetNewClosure(), $true)
    . ([scriptblock]::Create($node.Extent.Text))
}
function Write-Log { param($Message, $Level) if ($Level -eq 'WARN') { $script:Warnings += $Message } }
$script:Warnings = @()
$script:WingetFamily = 'AppInstaller'; $script:WingetLeftOut = $false
function Write-Item { param($Status, $Text, $Note) }
function Show-Activity { param($Text, $Fraction, $Detail) }
function Clear-LiveLine { }
function Format-Clock { param($Time) '0:00' }
function Format-PackageLabel { param($Identity) $Identity.Name }
function Get-AuthenticodeSignature { param($LiteralPath) [pscustomobject]@{Status='Valid'; SignerCertificate=[pscustomobject]@{Subject='CN=Microsoft Corporation, O=Microsoft Corporation'}} }
function Assert-Throws { param([scriptblock]$Action, [string]$Pattern) try { & $Action; throw 'Expected rejection was absent' } catch { if ($_.Exception.Message -notmatch $Pattern) { throw } } }
$folder = Join-Path ([IO.Path]::GetTempPath()) ('StoreLtsc-test-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $folder
try {
    $package = Join-Path $folder 'sample.appx'
    Set-Content -LiteralPath $package -Value 'test bytes'
    $manifest = @{SchemaVersion=1; OsArch='x64'; Build=19041; RequestedFamilies=@('Store'); MissingFamilies=@(); Files=@(@{Name='sample.appx'; Size=(Get-Item $package).Length; Sha256=(Get-FileHash $package).Hash})}
    $manifestPath = Join-Path $folder 'store-packages.json'
    function Save-Manifest { $manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $manifestPath -Encoding UTF8 }
    Save-Manifest
    $result = @(Test-OfflineManifest -Directory $folder -OsArch x64 -Build 19041 -Families Store)
    if ($result.Count -ne 1) { throw 'Expected one verified file' }
    if ($script:Warnings.Count) { throw 'Matching builds must not warn.' }
    $result = @(Test-OfflineManifest -Directory $folder -OsArch x64 -Build 19044 -Families Store)
    if ($result.Count -ne 1 -or -not ($script:Warnings -match '19041.*19044')) { throw 'Different builds must warn and still verify the package.' }
    Assert-Throws { Test-OfflineManifest -Directory $folder -OsArch arm64 -Build 19041 -Families Store } 'target'
    Assert-Throws { Test-OfflineManifest -Directory $folder -OsArch x64 -Build 19041 -Families Winget } 'does not include'
    if ($script:WingetLeftOut) { throw 'Only a missing App Installer request means -SkipWinget.' }
    # A folder downloaded with -SkipWinget does not list App Installer: that is a choice, not an incomplete set.
    $result = @(Test-OfflineManifest -Directory $folder -OsArch x64 -Build 19041 -Families Store, AppInstaller)
    if ($result.Count -ne 1 -or -not $script:WingetLeftOut) { throw 'A folder downloaded with -SkipWinget must be accepted.' }
    $manifest.RequestedFamilies = @('Store', 'AppInstaller'); $manifest.MissingFamilies = @('AppInstaller'); Save-Manifest
    Assert-Throws { Test-OfflineManifest -Directory $folder -OsArch x64 -Build 19041 -Families Store, AppInstaller } 'missing requested'
    $manifest.RequestedFamilies = @('Store')
    $manifest.MissingFamilies = @('Winget'); Save-Manifest
    $null = Test-OfflineManifest -Directory $folder -OsArch x64 -Build 19041 -Families Store
    $manifest.MissingFamilies = @('Store'); Save-Manifest
    Assert-Throws { Test-OfflineManifest -Directory $folder -OsArch x64 -Build 19041 -Families Store } 'missing requested'
    $manifest.MissingFamilies = @(); $manifest.Files[0].Name = '..\sample.appx'; Save-Manifest
    Assert-Throws { Test-OfflineManifest -Directory $folder -OsArch x64 -Build 19041 -Families Store } 'Invalid'
    $manifest.Files[0].Name = 'sample.appx'; Save-Manifest
    Add-Content -LiteralPath $package -Value 'changed'
    Assert-Throws { Test-OfflineManifest -Directory $folder -OsArch x64 -Build 19041 -Families Store } 'mismatch'
    Write-Host 'PASS: offline manifest verifies files and rejects incompatible, missing, unsafe, or corrupt inputs.'
    # A loopback server accepts the request but never sends a response.
    $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    try {
        $port = $listener.LocalEndpoint.Port
        $watch = [Diagnostics.Stopwatch]::StartNew()
        Assert-Throws { Save-PackageDownload -Url "http://127.0.0.1:$port/stall" -Path (Join-Path $folder 'stall.part') -TimeoutSeconds 1 } 'time limit'
        if ($watch.Elapsed.TotalSeconds -gt 10) { throw 'Download cancellation took too long' }
    } finally { $listener.Stop() }
    Write-Host 'PASS: stalled download cancels within its deadline.'
    # A loopback server that honours Range requests: a full download reports progress, and a partial file is resumed.
    $payload = New-Object byte[] 700000; (New-Object Random 7).NextBytes($payload)
    $requests = [Collections.ArrayList]::Synchronized((New-Object Collections.ArrayList))
    $server = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
    $server.Start()
    $serverShell = [powershell]::Create().AddScript({
        param($listener, $bytes, $requests)
        while ($true) {
            try { $client = $listener.AcceptTcpClient() } catch { break }
            try {
                $stream = $client.GetStream()
                $reader = New-Object IO.StreamReader($stream)
                $start = 0
                while (($line = $reader.ReadLine())) { if ($line -match '^Range: bytes=(\d+)-') { $start = [int]$Matches[1] } }
                $null = $requests.Add($start)
                $head = if ($start -gt 0) { "HTTP/1.1 206 Partial Content`r`nContent-Range: bytes $start-$($bytes.Length - 1)/$($bytes.Length)`r`n" } else { "HTTP/1.1 200 OK`r`n" }
                $head = [Text.Encoding]::ASCII.GetBytes($head + "Content-Length: $($bytes.Length - $start)`r`nConnection: close`r`n`r`n")
                $stream.Write($head, 0, $head.Length); $stream.Write($bytes, $start, $bytes.Length - $start); $stream.Flush()
            } catch { } finally { $client.Close() }
        }
    }).AddArgument($server).AddArgument($payload).AddArgument($requests)
    $serverRun = $serverShell.BeginInvoke()
    try {
        $url = "http://127.0.0.1:$($server.LocalEndpoint.Port)/package"
        $full = Join-Path $folder 'full.part'
        $script:Reports = New-Object System.Collections.Generic.List[object]
        Save-PackageDownload -Url $url -Path $full -TimeoutSeconds 30 -OnProgress { param($received, $total) $script:Reports.Add(@($received, $total)) }
        if ((Get-FileHash $full).Hash -ne (Get-FileHash -InputStream ([IO.MemoryStream]::new($payload))).Hash) { throw 'Downloaded file differs from the served content' }
        if ($script:Reports.Count -eq 0 -or $script:Reports[-1][0] -ne $payload.Length -or $script:Reports[-1][1] -ne $payload.Length) { throw 'Download progress must end at the full size' }
        $partial = Join-Path $folder 'resume.part'
        [IO.File]::WriteAllBytes($partial, [byte[]]$payload[0..299999])
        Save-PackageDownload -Url $url -Path $partial -TimeoutSeconds 30
        if ($requests[-1] -ne 300000) { throw "A partial file must be resumed from its length, requested from $($requests[-1])" }
        if ((Get-FileHash $partial).Hash -ne (Get-FileHash $full).Hash) { throw 'Resumed file differs from the served content' }
        # A connection that drops early is an error, and the bytes received stay on disk for the next attempt to resume.
        $dropper = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
        $dropper.Start()
        $dropShell = [powershell]::Create().AddScript({
            param($listener, $bytes)
            $client = $listener.AcceptTcpClient()
            $stream = $client.GetStream(); $reader = New-Object IO.StreamReader($stream)
            while ($reader.ReadLine()) { }
            $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`n`r`n")
            $stream.Write($head, 0, $head.Length); $stream.Write($bytes, 0, 300000); $stream.Flush(); $client.Close()
        }).AddArgument($dropper).AddArgument($payload)
        $null = $dropShell.BeginInvoke()
        try {
            $dropped = Join-Path $folder 'dropped.part'
            Assert-Throws { Save-PackageDownload -Url "http://127.0.0.1:$($dropper.LocalEndpoint.Port)/package" -Path $dropped -TimeoutSeconds 30 } '^(?!Expected rejection was absent)'
        } finally { $dropper.Stop(); $dropShell.Dispose() }
        $kept = (Get-Item -LiteralPath $dropped).Length
        if ($kept -le 0 -or $kept -ge $payload.Length) { throw "A dropped connection must leave a partial file, got $kept bytes" }
        Save-PackageDownload -Url $url -Path $dropped -TimeoutSeconds 30
        if ($requests[-1] -ne $kept -or (Get-FileHash $dropped).Hash -ne (Get-FileHash $full).Hash) { throw 'A dropped download must resume from the bytes it kept' }
    } finally { $server.Stop(); $serverShell.Dispose() }
    Write-Host 'PASS: download reports progress and resumes a partial file, also after a dropped connection.'
    # The delivery service rejects a time without colons, which is how a Finnish regional format writes it.
    $culture = [Threading.Thread]::CurrentThread.CurrentCulture
    try {
        foreach ($name in 'fi-FI', 'th-TH', 'ar-SA', 'en-US') {
            [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo($name)
            $stamp = Get-Fe3Timestamp -AddMinutes 5
            if ($stamp -notmatch '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$') { throw "Request time is not an XML dateTime under $name`: $stamp" }
            $minutes = ([Xml.XmlConvert]::ToDateTime($stamp, [Xml.XmlDateTimeSerializationMode]::Utc) - [DateTime]::UtcNow).TotalMinutes
            if ($minutes -lt 4 -or $minutes -gt 5.1) { throw "Request time is wrong under $name`: $stamp" }
        }
    } finally { [Threading.Thread]::CurrentThread.CurrentCulture = $culture }
    Write-Host 'PASS: request times do not depend on the regional format.'
    function Initialize-Network { }
    function Test-Clock { }
    function Get-Fe3DeviceAttributes { param($OsArch, $Build) 'test' }
    function Get-Fe3Cookie { 'test' }
    function Get-WuCategoryId { param($PackageFamilyName) if ($PackageFamilyName -eq 'Winget') { throw 'mock lookup failure' }; 'store-category' }
    function Get-ArchRank { param($Arch, $OsArch, $Build) 1 }
    function Get-Fe3PackageList {
        param($CategoryId, $Cookie, $DeviceAttributes)
        [pscustomobject]@{Moniker='sample'; Extension='.appx'; Size=(Get-Item $package).Length; IsFramework=$false; PackageRank=1; Identity=[pscustomobject]@{Name='Store'; Family='Store'; Arch='x64'; Version=[version]'1.0'}; Sha256=[Convert]::ToBase64String([byte[]](1..32)); Sha1='unused'}
    }
    function Test-PackageFile { param($Path, $Package) return $null }
    $script:StoreFamily = 'Store'; $script:FailCount = 0; $script:Failures = New-Object System.Collections.Generic.List[string]
    $script:OnlineFrameworkNames = New-Object 'System.Collections.Generic.HashSet[string]'
    $DownloadTimeoutSeconds = 2
    function Get-PackageMetadata { param($Path, $OsArch, $Build, $Revision) [pscustomobject]@{ Dependencies = @(); Supported = $true; Arch = 'x64' } }
    $result = @(Save-OnlinePackages -Destination $folder -Families @('Store', 'Winget') -OsArch x64 -Build 19041)
    if ($script:FailCount -ne 1 -or $result.Count -ne 1) { throw 'Missing requested app did not record partial failure' }
    $saved = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if (@($saved.MissingFamilies) -notcontains 'Winget' -or @($saved.Files).Count -ne 1) { throw 'Incomplete download was not recorded in manifest' }
    Write-Host 'PASS: missing requested companion records partial failure and incomplete manifest.'
    # Frameworks are downloaded only when an app, or a framework it needs, declares them.
    foreach ($n in 'used', 'nested', 'unused') { Set-Content -LiteralPath (Join-Path $folder "$n.appx") -Value $n }
    function New-Offer($Moniker, $Name, [switch]$Framework) { [pscustomobject]@{Moniker=$Moniker; Extension='.appx'; Size=1; IsFramework=[bool]$Framework; PackageRank=1; Identity=[pscustomobject]@{Name=$Name; Family=$Name; Arch='x64'; Version=[version]'2.0'}; Sha256=$null; Sha1='unused'} }
    function Get-Fe3PackageList { param($CategoryId, $Cookie, $DeviceAttributes) (New-Offer sample Store); (New-Offer used Fw.Used -Framework); (New-Offer nested Fw.Nested -Framework); (New-Offer unused Fw.Unused -Framework) }
    function Get-PackageMetadata {
        param($Path, $OsArch, $Build, $Revision)
        $declared = @{ 'sample.appx' = 'Fw.Used'; 'used.appx' = 'Fw.Nested' }[[IO.Path]::GetFileName($Path)]
        $leaf = [IO.Path]::GetFileName($Path)
        $name = @{ 'used.appx' = 'Fw.Used'; 'nested.appx' = 'Fw.Nested'; 'older.appx' = 'Fw.Used' }[$leaf]
        $version = if ($leaf -eq 'older.appx') { [version]'1.0' } else { [version]'2.0' }
        [pscustomobject]@{ Name = $name; Version = $version; Supported = ($script:Unsupported -notcontains $leaf); Arch = 'x64'; Dependencies = @(if ($declared) { [pscustomobject]@{ Name = $declared; Publisher = $null; MinVersion = [version]'1.0'; Arch = 'x64' } }) }
    }
    $script:Unsupported = @()
    $script:FailCount = 0; $script:Failures.Clear()
    $result = @(Save-OnlinePackages -Destination $folder -Families @('Store') -OsArch x64 -Build 19041)
    $names = @($result | ForEach-Object Name | Sort-Object)
    if (($names -join ',') -ne 'nested.appx,sample.appx,used.appx') { throw "Expected only declared frameworks, got $($names -join ',')" }
    $saved = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if (@($saved.Files).Count -ne 3) { throw 'Manifest must list only downloaded files' }
    Write-Host 'PASS: only declared frameworks (including nested dependencies) are downloaded.'
    # A framework an app declares but the service does not offer: an install may still find it on the PC, but a
    # download-only folder would be incomplete, so -RequireComplete makes it a failure and the manifest records it.
    function Get-Fe3PackageList { param($CategoryId, $Cookie, $DeviceAttributes) (New-Offer sample Store); (New-Offer used Fw.Used -Framework) }
    $script:FailCount = 0; $script:Failures.Clear()
    $null = @(Save-OnlinePackages -Destination $folder -Families @('Store') -OsArch x64 -Build 19041)
    $saved = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($script:FailCount -ne 0 -or @($saved.MissingDependencies) -notcontains 'Fw.Nested 1.0 or newer (x64)') { throw "An install run must record, not fail, a framework the service does not offer (failures $script:FailCount, manifest '$(@($saved.MissingDependencies) -join ', ')')" }
    $null = @(Save-OnlinePackages -Destination $folder -Families @('Store') -OsArch x64 -Build 19041 -RequireComplete)
    if ($script:FailCount -ne 1 -or $script:Failures[0] -notmatch 'Framework not offered: Fw\.Nested') { throw 'A download-only run must fail when a declared framework is not offered.' }
    Write-Host 'PASS: a declared framework the service does not offer fails a download-only run and is recorded in the manifest.'
    # A companion app that cannot be downloaded is a partial failure; the Store itself, or a full disk, stops the run.
    & {
        function Get-WuCategoryId { param($PackageFamilyName) $PackageFamilyName }
        function Get-Fe3PackageList { param($CategoryId, $Cookie, $DeviceAttributes) if ($CategoryId -eq 'Store') { New-Offer sample Store } else { New-Offer companion Companion } }
        $download = ${function:Save-OnlinePackage}
        function Save-OnlinePackage { param($Package, $Destination, $DeviceAttributes) if ($Package.Moniker -eq $script:BrokenDownload) { throw $script:DownloadError }; & $download @PSBoundParameters }
        $script:BrokenDownload = 'companion'; $script:DownloadError = New-Object InvalidOperationException 'mock download failure'
        $script:FailCount = 0; $script:Failures.Clear()
        $result = @(Save-OnlinePackages -Destination $folder -Families @('Store', 'Companion') -OsArch x64 -Build 19041)
        $saved = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
        if ($result[0].Name -ne 'sample.appx' -or $script:FailCount -ne 1 -or $script:Failures[0] -notmatch 'could not be downloaded: Companion' -or @($saved.MissingFamilies) -notcontains 'Companion') { throw 'A companion download failure must keep the Store and be recorded once.' }
        $script:DownloadError.Data['StoreLtscDiskSpace'] = $true
        Assert-Throws { Save-OnlinePackages -Destination $folder -Families @('Store', 'Companion') -OsArch x64 -Build 19041 } 'mock download failure'
        $script:BrokenDownload = 'sample'; $script:DownloadError = New-Object InvalidOperationException 'mock Store failure'
        Assert-Throws { Save-OnlinePackages -Destination $folder -Families @('Store', 'Companion') -OsArch x64 -Build 19041 } 'mock Store failure'
    }
    Write-Host 'PASS: a failed companion download does not stop the Store install.'
    # The same for a framework only a companion needs. The Store's own frameworks, and a full disk, still stop the run.
    & {
        function Get-WuCategoryId { param($PackageFamilyName) $PackageFamilyName }
        function Get-Fe3PackageList {
            param($CategoryId, $Cookie, $DeviceAttributes)
            if ($CategoryId -eq 'Store') { New-Offer sample Store; New-Offer used Fw.Used -Framework; return }
            if ($CategoryId -eq 'Companion2') { New-Offer second Companion2; return }
            if ($CategoryId -eq 'NotOffered') { return }
            New-Offer companion Companion
            New-Offer nested Fw.Nested -Framework
            $older = New-Offer older Fw.Nested -Framework; $older.Identity.Version = [version]'1.0'; $older
        }
        $dependencies = @{ sample = 'Fw.Used'; companion = 'Fw.Nested' }
        function Get-PackageMetadata {
            param($Path, $OsArch, $Build, $Revision)
            $leaf = [IO.Path]::GetFileNameWithoutExtension($Path)
            if ($unreadable -contains $leaf) { throw 'mock unreadable framework' }
            [pscustomobject]@{ Name = @{ used = 'Fw.Used'; nested = 'Fw.Nested'; older = 'Fw.Nested' }[$leaf]; Version = [version]$(if ($leaf -eq 'older') { '1.0' } else { '2.0' }); Supported = $true; Arch = 'x64'
                Dependencies = @(if ($dependencies[$leaf]) { [pscustomobject]@{ Name = $dependencies[$leaf]; Publisher = $null; MinVersion = [version]'1.0'; Arch = 'x64' } }) }
        }
        function Save-OnlinePackage {
            param($Package, $Destination, $DeviceAttributes)
            if ($failing -contains $Package.Moniker) { throw $mockError }
            $file = Join-Path $Destination ($Package.Moniker + '.appx'); Set-Content -LiteralPath $file -Value 'x'; Get-Item -LiteralPath $file
        }
        $run = { param([switch]$Complete) $script:FailCount = 0; $script:Failures.Clear(); (@(Save-OnlinePackages -Destination $folder -Families @('Store', 'Companion') -OsArch x64 -Build 19041 -RequireComplete:$Complete) | ForEach-Object Name) -join ',' }
        $unreadable = @(); $failing = @('nested'); $mockError = New-Object InvalidOperationException 'mock framework failure'
        $names = & $run
        if ($names -ne 'sample.appx,companion.appx,used.appx' -or $script:FailCount) { throw "A companion framework failure must keep the Store set and leave the companion to the dependency check, got $names / $script:FailCount" }
        $names = & $run -Complete
        $saved = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
        if ($script:FailCount -ne 1 -or -not $script:DownloadRetryHelps -or $script:PackageNotOffered -or @($saved.MissingDependencies) -notcontains 'Fw.Nested 1.0 or newer (x64)') { throw 'A download-only run must record the failed framework once.' }
        # A later companion that settles for the older framework completes the set for the earlier one too.
        $dependencies['second'] = 'Fw.Nested'; $script:FailCount = 0; $script:Failures.Clear()
        $names = @(Save-OnlinePackages -Destination $folder -Families @('Store', 'Companion', 'Companion2') -OsArch x64 -Build 19041 -RequireComplete | ForEach-Object Name) -join ','
        $saved = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
        if ($names -ne 'sample.appx,companion.appx,second.appx,used.appx,older.appx' -or $script:FailCount -or @($saved.MissingDependencies).Count) { throw "A framework added for a later companion must clear the earlier failure, got $names / $script:FailCount" }
        # That failed download no longer matters, so it must not suggest another download when the only gap is an app
        # Microsoft does not offer.
        $script:FailCount = 0; $script:Failures.Clear()
        $null = @(Save-OnlinePackages -Destination $folder -Families @('Store', 'Companion', 'Companion2', 'NotOffered') -OsArch x64 -Build 19041 -RequireComplete)
        if ($script:FailCount -ne 1 -or $script:DownloadRetryHelps -or -not $script:PackageNotOffered) { throw "A replaced framework must not suggest another download: $script:FailCount / $script:DownloadRetryHelps / $script:PackageNotOffered" }
        # When the older framework is unreadable, the framework is still missing and downloading the newer one again can help.
        $unreadable = @('older'); $script:FailCount = 0; $script:Failures.Clear()
        $null = @(Save-OnlinePackages -Destination $folder -Families @('Store', 'Companion', 'Companion2', 'NotOffered') -OsArch x64 -Build 19041 -RequireComplete)
        if ($script:FailCount -ne 2 -or -not $script:DownloadRetryHelps -or -not $script:PackageNotOffered) { throw "A framework that is still missing after a failed download must suggest another download: $script:FailCount / $script:DownloadRetryHelps / $script:PackageNotOffered" }
        Remove-Item -LiteralPath (Join-Path $folder 'second.appx')
        $failing = @(); $unreadable = @('nested')
        if ((& $run -Complete) -ne 'sample.appx,companion.appx,used.appx,older.appx' -or $script:FailCount) { throw 'An unreadable framework must fall back to an older one.' }
        $unreadable = @('used')
        Assert-Throws { & $run } 'Microsoft Store needs Fw\.Used.*mock unreadable framework'
        $unreadable = @(); $failing = @('used')
        Assert-Throws { & $run } 'mock framework failure'
        $failing = @('nested'); $mockError.Data['StoreLtscDiskSpace'] = $true
        Assert-Throws { & $run } 'mock framework failure'
        Remove-Item -LiteralPath (Join-Path $folder 'companion.appx')
    }
    Write-Host 'PASS: a framework that only a companion app needs does not stop the Store install.'
    & {
        function Get-Fe3PackageList {
            param($CategoryId, $Cookie, $DeviceAttributes)
            New-Offer sample Store
            New-Offer used Companion
            $older = New-Offer nested Companion
            $older.Identity.Version = [version]'1.0'
            $older
        }
        function Get-PackageMetadata {
            param($Path, $OsArch, $Build, $Revision)
            if ([IO.Path]::GetFileName($Path) -in $unreadable) { throw 'mock unreadable manifest' }
            [pscustomobject]@{ Supported = $true; Arch = 'x64'; Dependencies = @() }
        }
        $script:FailCount = 0; $script:Failures.Clear()
        $unreadable = @('used.appx')
        $result = @(Save-OnlinePackages -Destination $folder -Families @('Store', 'Companion') -OsArch x64 -Build 19041)
        if ($script:FailCount -or ($result.Name -join ',') -ne 'sample.appx,nested.appx') { throw 'Unreadable companion metadata must allow an older candidate.' }
        $unreadable += 'nested.appx'
        $null = @(Save-OnlinePackages -Destination $folder -Families @('Store', 'Companion') -OsArch x64 -Build 19041)
        if ($script:FailCount -ne 1 -or $script:Failures[0] -notmatch 'metadata.*Companion') { throw 'Report unreadable companion metadata once.' }
        $unreadable += 'sample.appx'
        Assert-Throws { Save-OnlinePackages -Destination $folder -Families @('Store') -OsArch x64 -Build 19041 } 'mock unreadable manifest'
    }
    # A disk that fills up during a companion download stops the run at once. Other write errors are retried.
    & {
        function Start-Sleep { param($Seconds) }
        function Get-WuCategoryId { param($PackageFamilyName) $PackageFamilyName }
        function Get-Fe3PackageList { param($CategoryId, $Cookie, $DeviceAttributes) if ($CategoryId -eq 'Store') { New-Offer sample Store } else { New-Offer diskfull Companion } }
        function Get-Fe3FileUrl { param($Package, $DeviceAttributes) 'unused' }
        function Save-PackageDownload {
            param($Url, $Path, $TimeoutSeconds, $OnProgress)
            $script:WriteAttempts++
            # Same shape as a failed FileStream.Write: PowerShell wraps the IOException.
            throw (New-Object Management.Automation.MethodInvocationException 'mock write failure', (New-Object IO.IOException 'mock', $script:WriteError))
        }
        $DownloadTimeoutSeconds = 30
        foreach ($code in 0x80070070, 0x80070027) {
            $script:WriteError = $code; $script:WriteAttempts = 0; $caught = $null
            try { $null = @(Save-OnlinePackages -Destination $folder -Families @('Store', 'Companion') -OsArch x64 -Build 19041) } catch { $caught = $_.Exception }
            if (-not $caught -or -not $caught.Data.Contains('StoreLtscDiskSpace')) { throw "A full disk must stop the run as a disk-space failure, got: $caught" }
            if ($script:WriteAttempts -ne 1) { throw "A full disk must not be retried, got $($script:WriteAttempts) attempts" }
        }
        # ERROR_NETNAME_DELETED: a dropped network folder is not a full disk.
        $script:WriteError = 0x80070040; $script:WriteAttempts = 0; $script:FailCount = 0; $script:Failures.Clear()
        $null = @(Save-OnlinePackages -Destination $folder -Families @('Store', 'Companion') -OsArch x64 -Build 19041)
        if ($script:WriteAttempts -ne 3 -or $script:FailCount -ne 1) { throw 'Another write error must be retried and stay a partial failure.' }
    }
    Write-Host 'PASS: a disk that fills up during a companion download stops the run.'
    $script:Unsupported = @('used.appx'); $script:FailCount = 0; $script:Failures.Clear()
    $result = @(Save-OnlinePackages -Destination $folder -Families @('Store') -OsArch x64 -Build 19041 -RequireComplete)
    $saved = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($script:FailCount -ne 1 -or $saved.MissingDependencies -notcontains 'Fw.Used 1.0 or newer (x64)' -or $result.Count -ne 1) { throw 'Incompatible framework must leave the set incomplete.' }
    Set-Content -LiteralPath (Join-Path $folder 'older.appx') -Value 'older'
    function Get-Fe3PackageList {
        New-Offer sample Store
        New-Offer used Fw.Used -Framework
        $older = New-Offer older Fw.Used -Framework
        $older.Identity.Version = [version]'1.0'
        $older
    }
    $cache = @{}; $script:FailCount = 0; $script:Failures.Clear()
    $result = @(Save-OnlinePackages -Destination $folder -Families @('Store') -OsArch x64 -Build 19041 -RequireComplete -MetadataCache $cache)
    if ($script:FailCount -or ($result.Name -join ',') -ne 'sample.appx,older.appx' -or $cache.Count -ne 2) { throw 'Expected compatible framework fallback and metadata for both selected packages.' }
    Write-Host 'PASS: unsupported frameworks fall back or mark the set incomplete.'
    # The service offers the same packages to every Windows build. A best version that needs a newer Windows
    # is replaced by the next version on offer; with no usable Store version the download fails.
    foreach ($n in 'new', 'old') { Set-Content -LiteralPath (Join-Path $folder "$n.appx") -Value $n }
    function Get-Fe3PackageList {
        param($CategoryId, $Cookie, $DeviceAttributes)
        $newer = New-Offer new Store; $newer.PackageRank = 2; $newer.Identity.Version = [version]'3.0'
        $newer; (New-Offer old Store)
    }
    $script:Unsupported = @('new.appx'); $script:FailCount = 0; $script:Failures.Clear()
    $beforeHash = (Get-FileHash -LiteralPath (Join-Path $folder 'new.appx')).Hash
    $result = @(Save-OnlinePackages -Destination $folder -Families @('Store') -OsArch x64 -Build 19044)
    if (($result | ForEach-Object Name) -join ',' -ne 'old.appx' -or $script:FailCount -ne 0) { throw "Expected the older supported Store version, got $(($result | ForEach-Object Name) -join ',')" }
    if ((Get-FileHash -LiteralPath (Join-Path $folder 'new.appx')).Hash -ne $beforeHash) { throw 'Fallback damaged a cached package.' }
    $script:Unsupported = @('new.appx', 'old.appx')
    Assert-Throws { Save-OnlinePackages -Destination $folder -Families @('Store') -OsArch x64 -Build 17763 } 'no Microsoft Store version'
    if ((Get-FileHash -LiteralPath (Join-Path $folder 'new.appx')).Hash -ne $beforeHash) { throw 'Failed fallback damaged a cached package.' }
    Write-Host 'PASS: an app version this Windows build cannot run falls back to an older offered version.'

    # Disk space is checked once, before the first download. An install also needs room on the system drive.
    if ($null -eq (Get-FreeBytes $folder)) { throw 'The temporary folder must report its free space' }
    if ($null -ne (Get-FreeBytes '\\server\share\pkgs')) { throw 'A network path has no measurable free space and must be skipped' }
    # The fixtures below name drives C: and D:, so pin the system drive to C: whatever this machine uses.
    $systemDrive = $env:SystemDrive
    $env:SystemDrive = 'C:'
    try {
        $script:FreeBytes = @{ 'C:\' = 900MB; 'D:\' = 300MB }
        function Get-FreeBytes { param([string] $Path) $script:FreeBytes[$Path] }
        Assert-DiskSpace -Destination 'D:\pkgs' -DownloadBytes 50MB
        Assert-DiskSpace -Destination 'D:\pkgs' -DownloadBytes 50MB -InstallBytes 600MB
        Assert-Throws { Assert-DiskSpace -Destination 'D:\pkgs' -DownloadBytes 200MB } 'Not enough free space on D:.*400 MB.*300 MB is free.*-DownloadDir'
        Assert-Throws { Assert-DiskSpace -Destination 'd:\pkgs' -DownloadBytes 200MB -InstallBytes 10MB } 'Not enough free space on D:'
        # Only the system drive is short: -DownloadDir would not help, so the message must not suggest it.
        try { Assert-DiskSpace -Destination 'D:\pkgs' -DownloadBytes 10MB -InstallBytes 800MB; throw 'no exception' }
        catch { if ($_.Exception.Message -notmatch 'on C:.*system drive' -or $_.Exception.Message -match 'DownloadDir') { throw "Wrong advice for a short system drive: $($_.Exception.Message)" } }
        # Downloads and installed apps on one drive add up: 400 MB + 400 MB + 200 MB margin > 900 MB.
        Assert-Throws { Assert-DiskSpace -Destination 'C:\Temp\pkgs' -DownloadBytes 400MB -InstallBytes 400MB } 'Not enough free space on C:.*1.000 MB'
        Assert-DiskSpace -Destination 'C:\Temp\pkgs' -DownloadBytes 400MB
        # Everything already downloaded (a reused -DownloadDir): only the installed apps count.
        Assert-DiskSpace -Destination 'C:\Temp\pkgs' -DownloadBytes 0 -InstallBytes 600MB
        Assert-DiskSpace -Destination '\\server\share\pkgs' -DownloadBytes 10GB
        try { Assert-DiskSpace -Destination 'D:\pkgs' -DownloadBytes 1GB; throw 'no exception' } catch { if (-not $_.Exception.Data.Contains('StoreLtscDiskSpace')) { throw 'The disk-space failure must be recognizable by the caller' } }
        # Save-OnlinePackages stops before it downloads anything...
        $script:FreeBytes = @{}; foreach ($letter in [char[]]'CDEFGHIJKLMNOPQRSTUVWXYZ') { $script:FreeBytes["$($letter):\"] = 1MB }
        $before = @(Get-ChildItem -LiteralPath $folder -File).Count
        Assert-Throws { Save-OnlinePackages -Destination $folder -Families @('Store') -OsArch x64 -Build 19044 } 'Not enough free space'
        if (@(Get-ChildItem -LiteralPath $folder -File).Count -ne $before) { throw 'A disk-space failure must stop before the first download' }
        # ...but needs no download space for a copy that is already in the folder (here new.appx, the first candidate).
        # The mock offers are 1 byte. With 1 MB free, only a copy that needs no download space can pass the check.
        [IO.File]::WriteAllBytes((Join-Path $folder 'new.appx'), [byte[]](0x41))
        $script:Unsupported = @()
        $result = @(Save-OnlinePackages -Destination $folder -Families @('Store') -OsArch x64 -Build 19044 -RequireComplete)
        if (($result | ForEach-Object Name) -join ',' -ne 'new.appx') { throw "A reused download must not need free space, got $(($result | ForEach-Object Name) -join ',')" }
        function Test-PackageFile { param($Path, $Package) 'bad hash' }
        Assert-Throws { Save-OnlinePackages -Destination $folder -Families @('Store') -OsArch x64 -Build 19044 -RequireComplete } 'Not enough free space'
        Assert-Throws { Save-OnlinePackage -Destination $folder -Package (New-Offer fresh Fw.New -Framework) -DeviceAttributes test } 'Not enough free space'
    }
    finally { $env:SystemDrive = $systemDrive }
    Write-Host 'PASS: missing disk space stops the run before the first download, counting downloads and installed apps per drive.'} finally { Remove-Item -LiteralPath $folder -Recurse -Force }
