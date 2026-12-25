# Changelog

Each release is a Git tag `v<version>` that matches `$StoreLtscVersion` in `install.ps1`. To run a specific release, use its tag in the address:

```powershell
irm https://raw.githubusercontent.com/Softhe/Store-LTSC/v1.1.3/install.ps1 | iex
```

## [Unreleased]

### Fixed

- An incomplete download no longer tells you to download again because of a framework that failed to download but was replaced by an older version, when the only missing package is one that Microsoft does not offer.

## [1.1.3] - 2026-12-25

### Fixed

- If a framework that only a companion app needs is missing because it cannot be downloaded or read, Microsoft Store is still installed and the run ends with exit code 5. Before, the whole run stopped with exit code 8. An unreadable framework is replaced by an older one when Microsoft offers it, and then nothing is missing. A full disk still stops the run with exit code 8.
- Scripts that pass on their own switch, as in `-SkipWinget:$SkipWinget` or `@PSBoundParameters`, work. Before, the run stopped with exit code 7.
- A folder downloaded with `-SkipWinget` can be installed without repeating the option. Before, the installer rejected it with exit code 4, also when you used the command that the download printed.
- If Microsoft Store is registered for you but could not be added for new users, the run ends with exit code 5 and says that the Store is installed. Before, it ended with exit code 6 and said that the Store could not be installed. When the script runs as SYSTEM, this is still exit code 6. If you automate installs, check for exit code 5 as well.
- `-Source Local` with a folder that has no packages ends with exit code 4 and names the folder. Before, it ended with exit code 7 and "Stopped by an error".
- When you give a prepared folder without `-Source Local`, the script still downloads, but now says how to install the folder instead. The built-in help showed the wrong command for this.
- An incomplete download no longer tells you to download again when Microsoft does not offer the missing package.
- If an older Microsoft Store is open during the install, the run no longer ends with exit code 6 when Windows finishes the update itself a few seconds later.
- The installer no longer closes other open apps that share a framework with the Store, such as Windows Terminal. It still closes an app that it replaces, such as an open Microsoft Store.
- `-CollectLogs` uses the same proxy sign-in as a download, reports a proxy that refuses it as a failure, and also checks the server that the packages come from.
- `-CollectLogs` also removes names in paths written with forward slashes, email addresses, other accounts' Entra ID names and file server names.

### Added

- With `-NoProvision`, the summary warns you when another user is signed in to the desktop, because only the administrator account that runs the script gets the apps.

## [1.1.2] - 2026-12-23

### Fixed

- Online downloads work on PCs whose regional format does not separate the time with colons, such as Finnish. Before, every request to Microsoft's delivery service failed with HTTP 500 and the run ended with exit code 8.
- `Install-Store.cmd` accepts an `&` in a quoted folder, such as `-WorkDir "D:\R&D" -Source Local`. Before, the folder and every option after it were lost, and the run stopped with exit code 7.
- When a connection closes early, the next attempt in the same run resumes the download where it stopped, if the server reported the file size. Before, the partial file was discarded and the download started again.
- If a companion app cannot be downloaded, Microsoft Store is still installed and the run ends with exit code 5. Before, the whole run stopped with exit code 8. A full disk still stops the run. If you automate installs, check for exit code 5 as well.
- In a PowerShell session that is not in FullLanguage mode, the script now stops with exit code 3 and a clear message. Before, it failed with a PowerShell error and did not set that exit code.
- `-CollectLogs` also removes the SIDs of Microsoft Entra ID accounts, and removes user and computer names whatever the regional format. With the Turkish format, names that differed only in upper and lower case could stay in the zip.
- If the downloaded package of a companion app cannot be read, the installer downloads an older version of that app instead. An unreadable package in an offline folder still stops the run with exit code 4.
- An incomplete `-DownloadOnly` run now tells you to run the download again. Before, it suggested an offline install, which the installer then rejected.
- A run of just under a minute is no longer reported as "60s".

## [1.1.1] - 2026-12-15

### Fixed

- Installs without a desktop session, such as over SSH or from a task set to run whether the user is signed in or not, no longer fail every package. If Windows denies the first user registration with `0x80070005`, the installer stops there and tells you to run it again from an elevated desktop session. A later desktop run completes the install. Windows versions that allow this registration, such as LTSC 2021, install as before.
- When winget cannot be started without a desktop session (Win32 error 1920), the installer now warns instead of failing, and the final summary reminds you to run `winget --version` after signing in.
- The final summary now counts failed apps. A run where one of four apps registered reports "1 of 4" instead of "1 of 1", and apps that were never attempted are listed separately.

### Changed

- An offline folder prepared for a different Windows build now produces a warning. Each package is still checked against the current Windows version.
- The installer continues as soon as a Windows deployment step finishes, instead of waiting for the next progress refresh.

## [1.1.0] - 2026-12-13

### Changed

- Installation now requires an administrator window. Right-click `Install-Store.cmd` and choose **Run as administrator**. A standard-user launch exits with code 1 without prompting for elevation. Download-only and limited diagnostics remain available without administrator rights.
- The installer reports license reuse, logs deployment durations and displays a reminder when an interactive deployment takes more than a minute.

### Fixed

- Explorer launches keep the window open until you press Enter. Console and deployment-tool launches do not wait.
- A missing option value can no longer consume a switch such as `-DownloadOnly`. Duplicate mode switches also stop the run with exit code 7.
- `-Source Auto`, which `Install-Store.cmd` uses, installs a local folder only when it has the `store-packages.json` that `-DownloadOnly` creates. Before, any Microsoft Store package in the folder was enough, such as an older one left in Downloads by another guide. The run then installed that package without the script's hash and signature checks, and usually stopped with a missing-framework error or installed an incomplete set. The script now downloads the packages and says how to install the folder with `-Source Local`.
- Switching PowerShell engines preserves the current privileges and verifies the script snapshot before execution.
- The installer checks disk space before downloading and again before transferring replacement files, fallback versions and frameworks. Verified cached files for other Windows targets are retained.
- Verification checks package identity and version. Missing Store provisioning under SYSTEM returns exit code 6.
- A missing drive returns exit code 7. Use a network share path if a mapped drive is unavailable in the administrator window.
- Companion apps with broken dependency chains or cycles no longer block a valid Store installation. The downloader tries older compatible frameworks when necessary.
- Invalid offline manifests return exit code 4. Only selected local packages are unblocked after dependency validation.
- A quoted folder that ends in a backslash, such as `-WorkDir "D:\Store Pkgs\"` passed to `Install-Store.cmd`, now stops with exit code 7 and explains how to type it. Windows reads `\"` as a literal quote, so the script received the path with a quote and every option after it, and those options were lost.
- An option value the script rejects, such as `-Source Bogus`, `-DownloadTimeoutSeconds 0` or `-TargetBuild 100000`, now ends the run with exit code 7. Before, the script printed an error, installed nothing and ended with exit code 0, so deployment tools reported success. Through `irm | iex` it left `$LASTEXITCODE` unchanged.
- A license file is used only when its content is a signed license for the package. Before, a file named `<PackageFamilyName>.xml` or `<Name>_*.xml` was used on its name alone, so a truncated or unrelated file made provisioning fail and hid a valid license in the same folder. The script now logs such a file as ignored.
- With both Xbox Identity Provider versions in a local folder, the script picks 12.x instead of the legacy 2017.x, which has the higher version number but is older.

## [1.0.0] - 2026-11-24

The first tagged release. It contains everything the script did before releases existed, plus the changes below.

### Added

- The script checks Windows before it installs anything. It reports disabled services the Store needs (Windows Update, Microsoft Store Install Service, Client License Service, Windows License Manager, Delivery Optimization, Web Account Manager, AppX Deployment Service and State Repository Service) and Group Policies that turn off the Store or block its downloads. A disabled AppX Deployment Service or State Repository Service stops the run with the new exit code 9, because app installation cannot work without them.
- `-FixServices` sets disabled services the Store needs back to Manual. Windows refuses to let administrators change AppX Deployment Service, Client License Service and Delivery Optimization while it runs, so the script changes their registry setting, which Windows applies at the next restart. If AppX Deployment Service is among them, the run stops with exit code 9 and asks you to restart Windows and run the installer again.
- If the registry already says Manual but Windows still treats AppX Deployment Service or State Repository Service as disabled, because nobody restarted after the change, the run stops with exit code 9 instead of failing halfway through the install.
- The online download compares the PC's clock with Microsoft's. When the clock is 5 or more minutes off, the summary asks you to fix it.
- Verification waits up to 20 seconds for an app that Windows is still finishing, for example while it adds a language pack, before it reports the app as not registered.
- After installing, the script runs `winget --version` as the current user to confirm that winget really starts.
- `-CollectLogs` saves a diagnostics zip for bug reports, with user, computer and domain names removed.
- `-TargetBuild` and `-TargetArch` let `-DownloadOnly` prepare an offline folder for another Windows build or architecture.
- The banner, the log and `-Help` show the script version.
- When the GitHub API refuses the winget license lookup, for example because of its hourly limit, the script reads the winget release page instead.
- A daily GitHub Actions job downloads the package set for LTSC 2021 x64, LTSC 2024 x64 and LTSC 2024 ARM64 from Microsoft and opens an issue when that fails.
- A bug report form asks for the Windows build, the exit code and the diagnostics zip.

### Changed

- The script decides whether a deployment error is harmless from its error code. It no longer depends on the English error text, and it asks Windows for the installed version instead of reading it from the message.
- Metadata requests are no longer retried after a permanent HTTP client error, such as 404. Timeouts, connection failures and server errors are still retried, and package downloads still retry every error.
- An install now has five numbered steps instead of four. Checking Windows is the first.
