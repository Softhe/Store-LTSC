# Changelog

Each release is a Git tag `v<version>` that matches `$StoreLtscVersion` in `install.ps1`. To run a specific release, use its tag in the address:

```powershell
irm https://raw.githubusercontent.com/Softhe/Store-LTSC/v1.0.0/install.ps1 | iex
```

## [Unreleased]

### Fixed

- Double-clicking `Install-Store.cmd`, or starting it with **Run as administrator**, now keeps its window open until you press Enter. Before, an administrator window closed as soon as the run ended, and so did the first window when you declined the UAC prompt, so the result and any error disappeared before you could read them. Started from a console, a script or a deployment tool, the launcher never waits.
- When Windows runs the UAC relaunch without administrator rights, for example for a standard user while UAC is turned off, the run now stops with exit code 1. Before, each new window asked for administrator rights again, so windows kept opening.
- `-Source Auto`, which `Install-Store.cmd` uses, installs a local folder only when it has the `store-packages.json` that `-DownloadOnly` creates. Before, any Microsoft Store package in the folder was enough, such as an older one left in Downloads by another guide. The run then installed that package without the script's hash and signature checks, and usually stopped with a missing-framework error or installed an incomplete set. The script now downloads the packages and says how to install the folder with `-Source Local`.
- The window the UAC prompt opens now checks the installer copy it runs. The copy is written to the user's `%TEMP%`, where another program running as that user could change it in the moment before the administrator window starts, and the changed script would then run with administrator rights. The command line now carries the copy's SHA-256, the window runs only text that matches it, and it stops with exit code 7 otherwise.
- The installer checks free disk space before downloading. Before, a full drive was found only when a download or install failed partway, after up to 500 MB had been downloaded. The run now stops with exit code 8 before the first download, names the drive and says how much space is needed.
- When a standard user starts the installer and an administrator types their password at the UAC prompt, the installer runs as the administrator. With the default options that works: provisioning installs the apps for every account, and the header now names both accounts. With `-NoProvision` the apps went to the administrator's account only, while the summary reported success. That combination now stops with exit code 7 before installing and says to run without `-NoProvision`.
- Running the installer from a mapped network drive, such as `Z:\Install-Store.cmd`, now works. Windows keeps drive mappings separately for normal and administrator windows, so the window the UAC prompt opened could not see `Z:` and stopped with a .NET error ("Cannot find drive"). The script now passes such paths on as their network path (`\\server\share\...`). A drive letter that is still missing, such as one made with `subst`, stops with exit code 7 and explains what to do.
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
