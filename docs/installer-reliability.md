# Installer reliability

## Installation and downloads

Start installation from an administrator window or use **Run as administrator** on the CMD launcher. The installer does not request elevation. A standard-user installation stops with exit code 1 before reading archives, downloading packages or modifying services. Download-only and limited diagnostics remain available without elevation.

Session 0 installations can register apps on LTSC 2021. On LTSC 2024, Windows denied registration over SSH in testing. If the first current-user registration in session 0 returns `0x80070005`, the installer stops further deployment. Packages already provisioned remain in place. Retry from an elevated desktop session. SYSTEM continues to provision only. When the winget alias returns Win32 error 1920 in session 0 after a retry, launch remains unverified and the installer reports a warning. Missing licenses and other launch errors still count as failures.

PowerShell 7 and 32-bit hosts on 64-bit Windows still hand off to native Windows PowerShell under the same account and privileges. The child verifies the snapshot's SHA-256 and runs the checked text. A changed snapshot stops the run with exit code 7.

December 2026 VM testing found intermittent Defender blocks during automatic elevation on Windows 10 LTSC 2021. That automatic elevation path has been removed. Keep protection enabled and review any new detection in Protection history.

Deployment logs include elapsed time for each Windows command, including failed calls. During interactive deployment, a step lasting 60 seconds displays a reminder once. The installer lets Windows finish the operation without imposing a timeout or initiating another deployment.

Before downloading, the script estimates space for the first-choice apps on the destination drive and, for installation, the system drive. It combines estimates on the same drive and adds a 200 MB margin. A same-size cached file initially counts as reusable. If verification fails, the script checks space for a full replacement alongside the original. It also checks each new framework and fallback download before transfer. Insufficient space returns exit code 8. Network folders are excluded from these estimates.

The online command runs parameter binding and implementation variables in child scopes. It reports its result through `$LASTEXITCODE` without deleting existing variables from the calling session.

Each default download folder has a unique name under the temporary directory. The script deletes that folder only when its path and ownership marker match the current run. `-KeepDownloads`, `-DownloadOnly`, and an explicit `-DownloadDir` preserve downloads. The log file records the selected folder. Download-only runs also print it at the end.

`-DownloadTimeoutSeconds` limits each package download attempt. The default is 1800 seconds, and the accepted range is 1 through 86400 seconds. The downloader stops a transfer that exceeds this limit, or that receives no data for 60 seconds. Metadata requests have separate timeouts. Retries mean the total run can take longer than one download deadline.

Catalog lookups, delivery service requests and the GitHub license lookup are retried after timeouts, connection failures, HTTP 408, HTTP 429 and server errors. A permanent HTTP client error, such as 404, fails at once instead of waiting for further attempts. Package downloads retry every error except a full disk, because each attempt asks the service for a fresh download address. When the GitHub API refuses the winget license lookup, for example after the 60 unauthenticated requests per hour that it allows per address, the script finds the license file on the release page instead.

Downloads use one unique temporary file per package. A retry in the same run resumes that file with an HTTP range request, also when the connection closed early. An early close can only be detected when the server reported the file size; otherwise the short file fails verification and the next attempt starts again. A full disk stops the run without further attempts. The script checks the service-provided hash and Microsoft signature before replacing the destination package, and discards a file that fails or cannot complete verification. The temporary file is removed when the package succeeds or the retries are exhausted. The transfer is read in small blocks, so Ctrl+C is answered promptly. An interrupted run still removes its own temporary download folder.

## Windows versions

The installer checks each candidate's TargetDeviceFamily against the target Windows version. If an app requires a newer build, the installer tries the next candidate and leaves verified files in custom download folders. If no compatible Store version is available, the download fails with exit code 8.

On 2026-11-17, the current packages declared these minimum builds: Microsoft Store 18362, Store Purchase App 18362, Xbox Identity Provider 16299, and App Installer 17763. All support LTSC 2021 (build 19044). LTSC 2019 (build 17763) is below the current Store's minimum. The service still offers Store 12107, which declares 16299.

On 2026-11-23 a test on Windows 10 Enterprise LTSC 2019, build 17763.316, ran the script with its build check lowered to 17763. The script fell back to Store 12107 and installed it, along with Xbox Identity Provider and App Installer. The run still failed in three ways:

- Microsoft no longer serves the Store on that build. Store 12107 opened with a message asking to upgrade to a supported Windows version, and its app pages showed an error saying the browser was too old. Installing a Store app through winget failed with `0x80070005`.
- Store Purchase App has no version for build 17763. The service offers only one version, and it declares 18362.
- DISM on build 17763 refuses to provision a framework on its own. Its log says the package "must be passed using the /dependencyPackagePath parameter". The frameworks registered for the current user, but new users would not get them.

winget's community source worked on that build. The script's minimum stays at build 19041.

App Installer bundles list a stub payload for each architecture before the real one, with a backslash in its path. The script ignores stub payloads and reads the real payload for the machine's architecture.

## Running again

An app is compared the same way as a framework. If the same or a newer version is already provisioned, or registered for the current user with status `Ok`, that step is skipped and the package is reported as already installed. A registered bundle app reports its payload version, so App Installer `2026.917.151.0` is recognised as registered version `1.29.380.0`. Xbox Identity Provider is the one exception to version ordering: its legacy `2017.x` line is older than `12.x` and is replaced. If a newer copy exists on the machine but the current user has none, the script registers that copy by family name.

## Console

In a console window, the step in progress is one line that is rewritten in place. Deployment cmdlets run on a second runspace so the script can show the elapsed time and any progress the cmdlet reports. The transient line is written straight to the console window, never through `Write-Host`, so a redirected PowerShell stream or a transcript only holds permanent lines. Before enabling it, the script checks that `Write-Host` reaches the window: `& .\install.ps1 *> run.log` redirects PowerShell's streams while the process output still looks like a console. When output is redirected, the cmdlets are called directly and each permanent line is written as one plain line. A relaunch from PowerShell 7 shares the console window when there is one. When output is redirected, the parent reads the child's output and passes each line on, so the caller's redirection captures it. In both cases the child receives a module path that suits Windows PowerShell. A Windows PowerShell process that inherited PowerShell 7's module path repairs it for the run and restores it afterwards.

If a requested companion app is unavailable or cannot be downloaded, the script records a partial failure. This applies to download-only runs and local installations as well. `-SkipWinget` intentionally excludes App Installer from the requested set.

## Offline package folders

Online downloads produce `store-packages.json` beside the packages. It records the downloading machine's architecture and build, the requested and missing app families, and each file's size and SHA-256 hash.

When this manifest is present, local installation validates its schema, filenames, target architecture, requested components, sizes, hashes, and Microsoft signatures. It installs only files listed in the manifest. A manifest that records a missing requested app is rejected. A missing winget package does not block a run that uses `-SkipWinget`. A folder downloaded with `-SkipWinget` does not list App Installer as requested, so it installs without winget and without repeating the option.

The JSON manifest detects corruption and incomplete transfers. Its hashes do not establish authenticity because users can edit the file. Microsoft signature validation establishes package authenticity. Keep the manifest with the downloaded packages when copying an offline folder.

Legacy folders without a JSON manifest remain supported. They do not receive the downloader's independent hash and Microsoft-signer verification. Windows still performs its deployment validation. The script reads identities and dependencies from package contents, including renamed files and bundle payloads.

Local selection skips packages with an unsupported architecture or Windows version before choosing the newest usable app. Equal versions prefer the native architecture. Bundles use their highest-ranked compatible architecture payload for dependency and Windows-version checks.

Frameworks install in dependency order. Preflight checks each app's full dependency chain against supplied and installed packages. A missing dependency or cycle in the Store chain stops deployment. A broken companion chain skips that companion and returns a partial failure. Only selected local files are unblocked, after dependency validation. The installer checks the final registration and provisioning versions independently. Under SYSTEM, missing or outdated Store provisioning returns exit code 6.

Relative paths resolve against the current PowerShell location before changing engines. `-Source Local` without `-WorkDir` uses that location. A drive mapped in a standard session may be unavailable to the administrator. Use a UNC path or a local folder accessible from the administrator session. Unavailable drives return exit code 7.

## Framework selection

The Store service offers frameworks for every version of each app. The same LTSC 2024 run downloaded and installed 22 frameworks, including `Microsoft.UI.Xaml.2.4` and `Microsoft.NET.Native` 1.3 and 1.7, without checking whether the selected apps used them.

Online mode reads dependencies from the selected apps and their frameworks. It tries matching framework versions in descending order, checking target compatibility and identity before accepting each file. A download-only run reports an incomplete set if no compatible framework meets the minimum version. Existing verified files remain in a custom download folder even if another version is selected. The manifest lists only selected files. Invalid offline manifests return exit code 4 before deployment.

## Newer frameworks and post-install verification

The Store service can offer a framework older than one already on the system. On a 2026-10-29 LTSC 2024 test (build 26100.9457), it offered `Microsoft.UI.Xaml.2.8` 8.2501.31001.0 while 8.2511.26001.0 was installed. Provisioning failed with `Element not found`, and current-user registration returned `0x80073D06`. Store and its companions still worked, but the run exited with code 5.

The installer now checks for the same framework name, publisher, and architecture at the same or a newer version. If one is provisioned, it skips provisioning. If one is registered for the current user, it skips registration. If provisioning fails while a newer copy is installed for any user, the installer records a warning instead of a failure.

Verification checks every attempted app, including failed deployments and healthy copies already present. Registration and provisioning have separate counts because either can succeed independently. When registration fails, the installer checks that app immediately without waiting for registration. It counts a failed step once and reports independent failures separately. Apps left unattempted after a session 0 denial are reported separately. Intentionally excluded apps do not enter either count. SYSTEM checks provisioning only. When provisioning, it checks that every app, each manifest dependency, and the dependencies of installed frameworks are provisioned at the required version and architecture. A framework copy registered for the current user is reused only when its status is `Ok`. A dependency that new users would lack is a partial failure. A Store that is not registered after installation is a Store failure. The summary lists each failure by name.

## Exit codes

Code 9 means AppX Deployment Service or State Repository Service is disabled or missing, or Windows applies its new start type only after a restart. The run stops after the Windows check, before it downloads or installs anything. Existing exit codes remain in use. Code 4 also covers invalid or incompatible package metadata and missing dependencies. Code 5 means a requested app or deployment step failed, or verification could not confirm a companion app or a new-user dependency. It also covers an incomplete download-only set. It also covers a Store that is registered for the user but could not be provisioned for new users. Code 6 also covers a Store that is not registered after installation. Code 7 covers invalid settings and other fatal errors. Code 8 covers online lookup, transfer, and verification failures for Microsoft Store and the frameworks it needs.

## Validation

Run the isolated regression suite on Windows:

```powershell
powershell.exe -NoProfile -NonInteractive -File .\tests\Run-Tests.ps1
pwsh.exe -NoProfile -NonInteractive -File .\tests\Run-Tests.ps1
```

The tests use the installer's actual functions and main orchestration with fixture packages and mocked deployment calls. They cover caller scope, relaunch snapshots and arguments, relative path resolution, the command launcher's `-Source` default, cleanup ownership, package selection, dependencies, superseded frameworks, post-install verification, offline manifests, incomplete requested sets, and cancellation of a stalled loopback HTTP transfer. They also cover the Windows readiness checks and `-FixServices`, localized deployment error codes, which HTTP errors are retried, the winget run check, diagnostics redaction and invalid option combinations. GitHub Actions runs the suite under both PowerShell engines.

### Daily live check

The regression tests mock Microsoft's delivery service. The [live catalog check](../.github/workflows/live-catalog.yml) runs the real `-DownloadOnly` every day for LTSC 2021 x64 (build 19044), LTSC 2024 x64 and LTSC 2024 ARM64 (build 26100). It uses `-TargetBuild` and `-TargetArch`, because the runner itself is Windows Server. Each job checks that all four apps and the winget license arrived, and lists the packages in the job summary. A failed scheduled run opens an issue named "Live catalog check is failing", or adds a comment to it if it is already open. GitHub turns off scheduled workflows in a repository with no activity for 60 days. If that happens, turn the workflow back on from the Actions tab.

### Releases

A release is a tag `v<version>` that matches `$StoreLtscVersion` in `install.ps1`. Before tagging:

1. Set `$StoreLtscVersion` in `install.ps1`.
2. Add a `## [<version>] - <date>` section to `CHANGELOG.md`. The release workflow rejects a section marked `Unreleased`.
3. Merge to `main`, then tag and push: `git tag v<version> && git push origin v<version>`.

The [release workflow](../.github/workflows/release.yml) runs the tests under both engines, checks the tag against the script version, and publishes `install.ps1`, `Install-Store.cmd` and `SHA256SUMS.txt`. The release notes include the pinned one-line command. It publishes from Linux, so the files keep the repository's line endings and their hashes match the files served from `raw.githubusercontent.com/Softhe/Store-LTSC/<tag>/`.

These tests do not install packages or exercise UAC. They do not prove that Microsoft's live delivery service offers an installable package set for a particular LTSC image. Before release, test online and offline installation on disposable LTSC 2021 and LTSC 2024 systems, including SYSTEM provisioning and a new user's first sign-in. Check that Microsoft Store opens, winget runs, and the expected packages register for the intended users.
