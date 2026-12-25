# Project status

Last updated: 2026-12-25. Update this file at each milestone so a new session can pick up from here.

## Current release

**v1.1.2**, published 2026-12-23 from `main` at `19afbca` (PR #16 and the release PR #17).
Assets: `install.ps1`, `Install-Store.cmd` and `SHA256SUMS.txt`. The downloaded assets match `SHA256SUMS.txt` and the raw files at the `v1.1.2` tag.

It fixes the bugs from the [2026-12-23 audit](docs/analysis/AUDIT-2026-12-23.md) and three problems found while reviewing PR #16. The full list is in [CHANGELOG.md](CHANGELOG.md). In short:

- Online downloads work with regional formats such as Finnish.
- `Install-Store.cmd` accepts an `&` in a quoted folder.
- A companion app that cannot be downloaded no longer stops the Store install. The run ends with exit code 5 instead of 8.
- A full disk stops the run with exit code 8.

## Verified

| Evidence | Result |
|---|---|
| Unit tests (`tests/Run-Tests.ps1`) | Pass on Windows PowerShell 5.1 and PowerShell 7, locally and in CI. |
| LTSC 2024 VM (build 26100) | 8 of 8 scenarios passed, including recovery after a partial SSH failure, and a SYSTEM install followed by user sign-in. |
| LTSC 2021 VM (build 19044) | Session 0 install works. The winget 1920 warning, the offline build warning and the rejection of a tampered package (exit 4) all behave as expected. |
| Release workflow | Run 49572206401 passed (tests on both engines, then publish). |
| 1.1.2 on LTSC 2021 and LTSC 2024 VMs | Pass (2026-12-23), run on the first commit of PR #16 (`a51a5cf`). Later commits changed download error handling and messages, and are covered by unit tests only. The audit lists the results and what they did not cover. |
| Published v1.1.2 | Downloaded from the release, hashes matched. `-DownloadOnly` for build 19044 under a Finnish regional format ended with exit code 0. The published file has not been installed in a VM. |
| Release workflow for v1.1.2 | Run 51396617186 passed. |
| Published v1.1.1 on a clean LTSC 2021 VM | Pass (2026-12-16). Downloaded from the release, hash matched `SHA256SUMS.txt`, exit code 0, all 10 packages installed and provisioned. The only warning was the expected session 0 winget one. Run over SSH while other VMs shared the host, so its 184 s is not comparable with the timings below. Not covered: winget and the Store window from a signed-in desktop. |

## Decisions

- **No parallel downloads or concurrent installs.** We tried them to speed up installs. On a quiet LTSC 2024 host they made a full install slower: 95.9 s against an 86.0 s baseline. Only the deployment wake-up change was kept.
- **Windows provisioning takes most of the install time**, about 53 s of about 86 s on a quiet host. App Installer provisioning alone is about 22 s and grows with the bundle size. We found no safe way to shorten it, so the 50% speed-up target was not reached for online installs.
- **The offline flow is the fast path for several PCs.** Running `-DownloadOnly` once and then `-Source Local` on each PC took 54.6 s against 103.3 s online on LTSC 2021 (one run each). The README points this out.
- **LTSC 2024 needs a desktop session or SYSTEM.** In session 0 on build 26100, per-user registration fails with 0x80070005. A SYSTEM run only provisions the apps, and Windows registers them for each user at sign-in.

## Pending

- **Unreleased fixes from the [2026-12-25 audit](docs/analysis/AUDIT-2026-12-25.md)** are on the branch `t3/full-code-audit`: not pushed, no pull request, no version bump. Unit tests pass on both PowerShell engines, on the build PC and (5.1) in both VMs. The install scenarios passed on LTSC 2021 and LTSC 2024 VMs. The final code (`8580a92`) was then run on both VMs from a state without the Store: `Install-Store.cmd` installed everything online with exit code 0, winget searches, and the Store opens. Not tested: ARM64 and x86, Entra ID accounts, and a proxy on another machine.
- **Exit code change to mention in the release:** a Store that is registered but could not be added for new users now gives 5 instead of 6.
- **For the owner to decide:** branch protection for `main`, a license, closing the live-check issue automatically, and PSScriptAnalyzer in CI.

## Where things are

- Release process and tests still needed before a release: [docs/installer-reliability.md](docs/installer-reliability.md).
- A pushed `v*` tag runs the release workflow (`.github/workflows/release.yml`). It requires `$StoreLtscVersion` to match the tag and a `## [x.y.z]` section in CHANGELOG.md whose heading doesn't say `Unreleased`. It doesn't check for a date, so add the date to the heading yourself, as in `## [1.1.1] - 2026-12-15`.
