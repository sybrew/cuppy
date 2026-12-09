# Install and maintain Cuppy on Windows

Cuppy 1.0.0 runs on x64 Windows build 14393 or later with Windows PowerShell 5.1. The reader expects English output from `powercfg /requests`.

## Choose a package

| Download | How to use it |
| --- | --- |
| **Setup EXE** | Run it and approve the Windows prompt. Setup installs the files, starts the tray and reader, and waits for the tray to receive its first valid display reading. |
| **MSI** | Opening the MSI interactively also enables monitoring for the installing account. Silent and passive deployments install the files and Start shortcuts. An administrator can then use **Set up Cuppy** in their own session. |
| **Portable ZIP** | Extract the whole ZIP and open `Cuppy.exe`. Setup copies the runtime to a protected folder in Program Files for your account and starts monitoring. You can then remove the extracted files. |

The source checkout works like the ZIP. Registration needs an interactive administrator account with User Account Control enabled. The setup EXE uses one elevation approval for the installation and registration. Setup rejects elevation with another account’s credentials. A standard-user deployment is currently unsupported.

The Windows downloads are unsigned. To check the setup EXE, run the following command in its download folder and compare the full hash with the setup EXE entry in the release’s `SHA256SUMS.txt`. You can check the MSI or ZIP the same way using its filename.

```powershell
Get-FileHash -Algorithm SHA256 .\Cuppy-1.0.0-windows-x64-setup.exe
```

## Verify the installation

Double-click the cup in the notification area to open Cuppy. If the reader can reach Windows and no display request is active, the window says so. A reader error has a separate message. To compare the list with Windows, open an elevated Windows PowerShell window and run `powercfg /requests`. Look under **DISPLAY**. Requests under **SYSTEM** alone should leave the page empty.

Closing the window keeps the tray running. Right-click the cup and choose **Exit** to stop the tray for this session. The separate reader continues until sign-out or uninstall. Open **Cuppy** from Start to restart the tray.

The blocker window opens at 1280 × 640 at 100% scaling. It scales for the display and fits inside its working area. You can resize it, close it and reopen it from the tray at the same size during that session.

## If setup fails

If the files installed but the cup is missing or the reader is unavailable, open **Set up Cuppy** from Start. Approve the prompt with the same account. If setup asks for a restart, restart Windows before trying the repair.

If Windows Installer cannot install the files, the setup EXE offers to open the diagnostic log when one is available. Look for the action that failed before rollback began. The action name and Windows Installer error number are usually enough for an initial problem report. Review the log for account names and local paths before sharing it.

## Repair, upgrade or remove

- **EXE or MSI** — Run the setup EXE to upgrade and start monitoring immediately. Windows Installer can repair installed files. **Set up Cuppy** repairs sign-in tasks or enables monitoring for another administrator account. Use **Installed apps → Cuppy → Uninstall** to remove the package and its registered tasks across accounts.
- **Portable or source** — Open `Cuppy.exe` from the extracted version to refresh the protected copy and sign-in tasks. Use **Installed apps → Cuppy (portable setup) → Uninstall** before switching to the MSI or EXE. This removes the copy installed for your account.

Session history stays in `%LOCALAPPDATA%\Caffeinated\sessions.json`. Delete that file after uninstall if you want to discard the recorded holder paths and times. The setup EXE also caches its MSI in `%LOCALAPPDATA%\Cuppy\InstallerCache` for repair. If you launched the EXE already elevated, it uses `%ProgramFiles%\Cuppy Installer Cache`. You can delete the cache after uninstalling.

## Build the Windows downloads

The source checkout includes editor settings and a coding guide in `docs/Coding-style.md`. Run `powershell.exe -NoProfile -File .\tests\Test-CuppyStyle.ps1` to check file formatting and Windows PowerShell syntax.

Build on Windows x64 with Python 3, Windows PowerShell 5.1 and the Windows .NET Framework compiler. To make a test build from the repository root, choose a fresh output directory.

```powershell
python build/release.py --output dist/test-build
```

The release version is pinned in `VERSION`. To verify a release, download its setup EXE, MSI, portable ZIP and `SHA256SUMS.txt` from GitHub Releases into the same folder. From the corresponding source version, run `python build/release.py --verify dist/1.0.0`, substituting that folder. The builder checks an existing default output directory without overwriting it.

The source checkout includes the windowless launcher so users can open it directly. After changing `VERSION`, the launcher source or its icon, regenerate it with `powershell.exe -NoProfile -File .\build\Build-CuppyLauncher.ps1`. The release builder verifies the MSI payload against the ZIP and checks that the EXE embeds the same MSI offered separately.

The app and installer share one cup drawing. If you change it, run `powershell.exe -NoProfile -File .\build\New-CuppyIcon.ps1 -Readme` before building. This also regenerates both 256×256 README GIFs. The header displays at 48×48 with 6 pixels of extra space on the right. The tray-state table displays its own animation at 40×40. Updating the README artwork requires Python with Pillow.

For a manual sign-in test, use a disposable Windows desktop with UAC enabled. Run the setup EXE, confirm the cup is in the tray when setup finishes, then sign out and back in. Double-click the cup and compare its list with **DISPLAY** in `powercfg /requests`. Quit the tray and reopen it from Start. Uninstall and verify that the two Cuppy tasks and the Start entries disappear. Repeat with the portable ZIP to check that removing it leaves your original extracted folder alone.

## Prepare a GitHub release

Run **Build Windows packages** manually to test a build and download its workflow artifact. The Windows runner compiles the launcher, tests the app and exercises MSI installation, upgrade, repair and removal. Manual runs leave GitHub Releases unchanged.

Pushing a numeric version tag such as `v1.0.0` or `1.0.0` runs the same checks. The tag must match `VERSION`. A separate job verifies the three tested downloads against the workflow’s `SHA256SUMS.txt` and attaches all four files to a draft with generated notes. Review the notes and attachments in GitHub Releases before publishing. Reruns leave an existing draft or published release unchanged.
