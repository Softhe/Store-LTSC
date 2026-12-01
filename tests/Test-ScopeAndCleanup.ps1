#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$installerText = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\install.ps1') -Raw
$tokens = $null; $parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($installerText, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
function Assert-True($Value, $Message) { if (-not $Value) { throw $Message } }

# This combination exits before OS, elevation, logging, networking, or package operations.
& {
    $WorkDir = 'original work directory'; $Source = 'original source'; $kv = 'original loop value'
    $DownloadOnly = 'original switch'; $StoreLtscInvocation = 'original invocation'
    & ([scriptblock]::Create($installerText)) -DownloadOnly -Source Local -SkipWinget:$false -DownloadTimeoutSeconds 17
    Assert-True ($LASTEXITCODE -eq 7) 'Scriptblock options did not reach the preflight guard.'
    Assert-True ($WorkDir -eq 'original work directory' -and $Source -eq 'original source' -and $kv -eq 'original loop value') 'Caller variables changed.'
    Assert-True ($DownloadOnly -eq 'original switch' -and $StoreLtscInvocation -eq 'original invocation') 'Caller parameter or wrapper variables changed.'
    Assert-True (-not (Get-Command Invoke-StoreLtsc -ErrorAction SilentlyContinue)) 'Entry function leaked into caller scope.'
    # A quoted folder ending in a backslash ("D:\Store Pkgs\") reaches the script with a quote and the options after
    # it. Reject it with a hint instead of running without those options.
    $quoteOutput = & ([scriptblock]::Create($installerText)) -WorkDir 'D:\Store Pkgs" -DownloadOnly' -SkipWinget 6>&1 | Out-String
    Assert-True ($LASTEXITCODE -eq 7 -and $quoteOutput -match 'quotation mark' -and $quoteOutput -match 'leave out the last backslash') "A value with a quotation mark must stop with exit 7 and a hint, got $LASTEXITCODE`: $quoteOutput"
    $splat = @{ DownloadOnly = $true; Source = 'Local'; WorkDir = ''; SkipWinget = $false }
    & ([scriptblock]::Create($installerText)) @splat
    Assert-True ($LASTEXITCODE -eq 7) 'Hashtable forwarding lost an empty string or boolean argument.'
}

# Substitute only the module invocation with a harmless result to exercise the actual iex wrapper.
$moduleCommand = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'New-Module' }, $true) | Select-Object -First 1
$safeSource = $installerText.Remove($moduleCommand.Extent.StartOffset, $moduleCommand.Extent.EndOffset - $moduleCommand.Extent.StartOffset).Insert($moduleCommand.Extent.StartOffset, '5')
& {
    $WorkDir = 'retained'; $Source = 'retained'; $kv = 'retained'
    Invoke-Expression $safeSource
    Assert-True ($LASTEXITCODE -eq 5) 'Invoke-Expression did not publish the exit code.'
    Assert-True ($WorkDir -eq 'retained' -and $Source -eq 'retained' -and $kv -eq 'retained') 'Invoke-Expression changed caller variables.'
}

# Load the actual functions without running the installer.
foreach ($name in @('Complete-Run', 'Invoke-Relaunch', 'ConvertTo-UncPath', 'Get-NetworkDriveRoot', 'Get-WindowsPowerShellModulePath','Remove-OwnedDownloadDir', 'Restore-Network', 'Restore-Console', 'Clear-LiveLine', 'Format-Duration')) {
    $definition = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | Where-Object Name -eq $name | Select-Object -First 1
    Invoke-Expression $definition.Extent.Text
}
function Write-Log { param($Message, $Level) }
function Write-Host { }   # the summary Complete-Run prints is not under test here
$script:CleanupToken = [guid]::NewGuid().ToString('N')
$script:CleanupDir = Join-Path ([IO.Path]::GetTempPath()) ('StoreInstall-Packages-' + $script:CleanupToken)
$null = New-Item -ItemType Directory -Path $script:CleanupDir
try {
    Set-Content -LiteralPath (Join-Path $script:CleanupDir '.store-ltsc-owner') -Value 'someone-else'
    $null = Complete-Run 8
    Assert-True (Test-Path -LiteralPath $script:CleanupDir) 'Cleanup removed a directory owned by another run.'
    Set-Content -LiteralPath (Join-Path $script:CleanupDir '.store-ltsc-owner') -Value $script:CleanupToken
    $null = Complete-Run 0
    Assert-True (-not (Test-Path -LiteralPath $script:CleanupDir)) 'Cleanup did not remove the owned temporary directory.'
} finally {
    if (Test-Path -LiteralPath $script:CleanupDir) { Remove-Item -LiteralPath $script:CleanupDir -Recurse -Force }
}

$script:ScriptText = $installerText
$script:ScriptPath = 'C:\directory with spaces\install.ps1'
$script:BoundParams = @{ Source = 'Local'; WorkDir = 'C:\offline packages' }
$WorkDir = $script:BoundParams.WorkDir
# Mock only process creation. Capture and inspect the real snapshot before its cleanup.
function Start-Process {
    param($FilePath, $ArgumentList, $Verb, [switch]$Wait, [switch]$PassThru, [switch]$NoNewWindow)
    # Only the UAC launch is mocked; the same-console relaunch starts the real child process.
    if (-not $Verb) { return (Microsoft.PowerShell.Management\Start-Process @PSBoundParameters) }
    $bootstrap = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String(($ArgumentList -split ' ')[-1]))
    Assert-True ($bootstrap -match "ReadAllText\('([^']+install\.ps1)'\)") 'Missing relaunch script path.'
    $snapshotPath = $Matches[1]
    Assert-True ((Get-Content -LiteralPath $snapshotPath -Raw) -ceq $installerText) 'Relaunch changed the executing revision.'
    Assert-True ($bootstrap -match '\$hash -ne ''[0-9a-f]{64}''' -and $bootstrap -match '& \(\[scriptblock\]::Create\(\$text\)\) @parameters') 'The elevated window must check the copy and run the checked text, not the file.'
    if ($script:TamperSnapshot) {
        # A program running as the user rewrites the copy before the elevated window starts: it must not run.
        Add-Content -LiteralPath $snapshotPath -Value "`nSet-Content -LiteralPath '$($script:TamperMarker)' -Value ran"
        $winPs = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $script:TamperOutput = & $winPs -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand (($ArgumentList -split ' ')[-1]) 2>&1 | Out-String
        $script:TamperExit = $LASTEXITCODE
    }
    Assert-True ($bootstrap -match "FromBase64String\('([^']+)'\)") 'Missing serialized parameters.'
    $parameters = [Management.Automation.PSSerializer]::Deserialize([Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($Matches[1])))
    $script:CapturedParameters = $parameters
    $script:CapturedSnapshot = $snapshotPath
    [pscustomobject]@{ ExitCode = 5 }
}
$result = Invoke-Relaunch -Elevate
Assert-True ($result -eq 5) 'Relaunch lost the child exit code.'
Assert-True ($script:CapturedParameters.WorkDir -eq 'C:\offline packages') 'Relaunch lost a path containing spaces.'
Assert-True ($script:CapturedParameters.LaunchedBy -eq "$env:USERDOMAIN\$env:USERNAME" -and $script:CapturedParameters.ElevatedRelaunch) 'The UAC relaunch must tell the elevated window which account started it.'
Assert-True (-not (Test-Path -LiteralPath $script:CapturedSnapshot)) 'Relaunch snapshot was not cleaned up.'
$script:TamperMarker = Join-Path ([IO.Path]::GetTempPath()) ('store-ltsc-tamper-' + [guid]::NewGuid().ToString('N'))
$script:TamperSnapshot = $true
try { $null = Invoke-Relaunch -Elevate } finally { $script:TamperSnapshot = $false }
Assert-True ($script:TamperExit -eq 7 -and $script:TamperOutput -match 'was changed before it started' -and -not (Test-Path -LiteralPath $script:TamperMarker)) "A changed relaunch copy must not run, got exit $script:TamperExit`: $script:TamperOutput"

# The elevated child starts in System32, so it must receive the already-resolved paths, not the typed relative ones.
$script:BoundParams = @{ Source = 'Local'; WorkDir = '.\pkgs'; LogDir = 'logs'; DownloadDir = 'downloads' }
$WorkDir = 'C:\resolved\pkgs'; $LogDir = 'C:\resolved\logs'; $DownloadDir = 'C:\resolved\downloads'
$null = Invoke-Relaunch -Elevate
Assert-True ($script:CapturedParameters.WorkDir -eq 'C:\resolved\pkgs' -and $script:CapturedParameters.LogDir -eq 'C:\resolved\logs' -and $script:CapturedParameters.DownloadDir -eq 'C:\resolved\downloads') 'Relaunch forwarded unresolved relative paths.'
$script:BoundParams = @{ Source = 'Local' }
$null = Invoke-Relaunch -Elevate
Assert-True ($script:CapturedParameters.WorkDir -eq 'C:\resolved\pkgs' -and -not $script:CapturedParameters.ContainsKey('DownloadDir')) 'Relaunch must forward the resolved WorkDir without inventing unbound options.'

# The UAC window cannot see drives mapped in the normal window: paths on them must reach it as \\server\share paths.
$systemLetter = $env:SystemDrive.Substring(0, 1)
Assert-True ($null -eq (Get-NetworkDriveRoot $systemLetter)) 'The system drive must not count as a network drive.'
Assert-True ((ConvertTo-UncPath "$($env:SystemDrive)\pkgs") -eq "$($env:SystemDrive)\pkgs") 'A local path must not change.'
function Get-NetworkDriveRoot { param([string] $Letter) if ($Letter -eq 'Z') { '\\server\share' } }
Assert-True ((ConvertTo-UncPath 'Z:\') -eq '\\server\share\') 'A mapped drive root must become the share root.'
Assert-True ((ConvertTo-UncPath '\\server\share\pkgs') -eq '\\server\share\pkgs') 'A UNC path must not change.'
$script:BoundParams = @{ Source = 'Local'; WorkDir = 'Z:\pkgs'; LogDir = 'Z:\pkgs\Logs'; DownloadDir = 'C:\dl' }
$WorkDir = 'Z:\pkgs'; $LogDir = 'Z:\pkgs\Logs'; $DownloadDir = 'C:\dl'
$null = Invoke-Relaunch -Elevate
Assert-True ($script:CapturedParameters.WorkDir -eq '\\server\share\pkgs' -and $script:CapturedParameters.LogDir -eq '\\server\share\pkgs\Logs' -and $script:CapturedParameters.DownloadDir -eq 'C:\dl') "Mapped-drive paths must reach the elevated window as network paths, got $($script:CapturedParameters.WorkDir) / $($script:CapturedParameters.LogDir) / $($script:CapturedParameters.DownloadDir)."
$LogDir = ''; $DownloadDir = ''

# irm | iex has no WorkDir, so the relaunch gives the log a %TEMP% folder. -CollectLogs must not get one: there
# -LogDir is where the zip goes, and the zip belongs on the desktop unless the user chose a folder.
$script:BoundParams = @{}; $WorkDir = ''; $LogDir = ''
$null = Invoke-Relaunch -Elevate
Assert-True ($script:CapturedParameters.LogDir -like '*StoreInstall-Logs') 'An install relaunched without a WorkDir must log to the temporary folder.'
$CollectLogs = $true; $script:BoundParams = @{ CollectLogs = $true }
try { $null = Invoke-Relaunch -Elevate } finally { $CollectLogs = $false }
Assert-True (-not $script:CapturedParameters.ContainsKey('LogDir') -and $script:CapturedParameters.CollectLogs) '-CollectLogs must be relaunched without a default LogDir, so its zip goes to the desktop.'

# Exercise the native process boundary too. The invalid combination exits before any
# OS, admin, network, log, or package operation in the real Windows PowerShell child.
$script:BoundParams = @{ Source = 'Local'; DownloadOnly = $true; WorkDir = ''; SkipWinget = $false; ErrorAction = 'Stop' }
$WorkDir = ''
$result = Invoke-Relaunch
Assert-True ($result -eq 7) 'Real child relaunch lost serialized parameters or its exit code.'

# powershell.exe -File (the launcher's call) passes "-Switch:$false" as "-Switch" and the text "$false": it must still parse.
$installer = Join-Path $PSScriptRoot '..\install.ps1'
$winPs = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$out = & $winPs -NoProfile -NonInteractive -File $installer -DownloadOnly:`$false -Source Local -WorkDir 'C:\store-ltsc-missing-folder' 2>&1 | Out-String
# Parsed as false, the run goes on to the elevation check (not elevated: exit 1) or the folder check (exit 7).
Assert-True ($out -notmatch 'Expected a named parameter' -and (($LASTEXITCODE -eq 7 -and $out -match 'WorkDir not found') -or ($LASTEXITCODE -eq 1 -and $out -match 'as Administrator'))) "-DownloadOnly:`$false through -File must parse as false, got: $out"
# A drive letter this window doesn't have (a mapping made in another window): a plain FAIL, not a .NET exception.
$freeLetter = [char[]]'QRSTUVWXYJKLMNOP' | Where-Object { -not (Test-Path -LiteralPath "$($_):\") } | Select-Object -First 1
$out = & $winPs -NoProfile -NonInteractive -File $installer -Source Local -WorkDir "$($freeLetter):\pkgs" 2>&1 | Out-String
Assert-True ($LASTEXITCODE -eq 7 -and $out -match "Drive $($freeLetter): is not available" -and $out -notmatch 'FATAL') "A missing drive must give a plain FAIL with exit 7, got $LASTEXITCODE`: $out"
$out = & $winPs -NoProfile -NonInteractive -File $installer -DownloadOnly:`$true -Source Local 2>&1 | Out-String
Assert-True ($LASTEXITCODE -eq 7 -and $out -match 'cannot be combined') "-DownloadOnly:`$true through -File must parse as true, got: $out"
# -PauseAtEnd must never wait where no one can press Enter: -NonInteractive (CI, the launcher in a console) or redirected input.
$job = Start-Job -ScriptBlock { param($ps, $file) $null = & $ps -NoProfile -NonInteractive -File $file -PauseAtEnd -DownloadOnly -Source Local; $LASTEXITCODE } -ArgumentList $winPs, $installer
$finished = Wait-Job $job -Timeout 60
$pauseCode = if ($finished) { Receive-Job $job } else { 'timed out' }
Remove-Job $job -Force
Assert-True ($pauseCode -eq 7) "-PauseAtEnd under -NonInteractive must exit without waiting, got: $pauseCode"
Remove-Item Function:\Write-Host
Write-Host 'PASS: scope isolation, argument forwarding, owned cleanup, and revision-preserving relaunch.'
