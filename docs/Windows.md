# Install and maintain Cuppy on Windows

Cuppy 1.0.1 runs on x64 Windows build 14393 or later with Windows PowerShell 5.1. The reader expects English output from `powercfg /requests`.

## Choose a package

| Download | How to use it |
| --- | --- |
| **Setup EXE** | Run it and approve the Windows prompt. Setup installs the files, starts the tray and reader, and waits for the tray to receive its first valid display reading. |
| **MSI** | Opening the MSI interactively also enables monitoring for the installing account. Silent and passive deployments install the files and Start shortcuts. An administrator can then use **Set up Cuppy** in their own session. |
| **Portable ZIP** | Extract the whole ZIP and open `Cuppy.exe`. Setup copies the runtime to a protected folder in Program Files for your account and starts monitoring. You can then remove the extracted files. |

The source checkout works like the ZIP. Registration needs an interactive administrator account with User Account Control enabled. The setup EXE uses one elevation approval for the installation and registration. Setup rejects elevation with another account’s credentials. A standard-user deployment is currently unsupported.

The Windows downloads are unsigned. To check the setup EXE, run the following command in its download folder and compare the full hash with the setup EXE entry in the release’s `SHA256SUMS.txt`. You can check the MSI or ZIP the same way using its filename.

```powershell
Get-FileHash -Algorithm SHA256 .\Cuppy-1.0.1-windows-x64-setup.exe
```

## Control startup

Open **Settings → Apps → Startup** or **Task Manager → Startup apps**. The **Cuppy** switch controls both the tray and the display reader at your next sign-in. Turning it off leaves the current session running. You can open **Cuppy** from Start at any time without changing the switch.

Setup registers one command, `"…\Cuppy.exe" --startup`, under `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`. Windows decides whether to run it. The command starts two on-demand tasks for your account. The tray runs with normal permissions and the reader runs elevated. Neither task has a sign-in trigger. Running **Set up Cuppy** starts monitoring immediately and preserves your startup preference.

## Verify the installation

Double-click the cup in the notification area to open Cuppy. If the reader can reach Windows and no display request is active, the window says so. A reader error has a separate message. To compare the list with Windows, open an elevated Windows PowerShell window and run `powercfg /requests`. Look under **DISPLAY**. Requests under **SYSTEM** alone should leave the page empty.

The elevated reader sends display requests to the tray without collecting command lines. The tray looks up matching commands in your Windows session with your normal permissions. A process can hold a display request even if its command line is unavailable. Check command lines for private information before sharing a screenshot.

Closing the window keeps the tray running. Right-click the cup and choose **Exit** to stop the tray for this session. The separate reader continues until sign-out or uninstall. Open **Cuppy** from Start to restart the tray.

The blocker window opens at 1280 × 640 at 100% scaling. It scales for the display and fits inside its working area. You can resize it, close it and reopen it from the tray at the same size during that session.

## If setup fails

If the files installed but the cup is missing or the reader is unavailable, open **Set up Cuppy** from Start. Approve the prompt with the same account. If setup asks for a restart, restart Windows before trying the repair.

If Windows Installer cannot install the files, the setup EXE offers to open the diagnostic log when one is available. Look for the action that failed before rollback began. The action name and Windows Installer error number are usually enough for an initial problem report. Review the log for account names and local paths before sharing it.

## Repair, upgrade or remove

- **EXE or MSI** — Run the setup EXE to upgrade or replace a build of the same version and start monitoring. Windows Installer can repair installed files. Run **Set up Cuppy** in each additional administrator account to register or update its startup command and tasks. Use **Installed apps → Cuppy → Uninstall** to remove the package and its registered tasks across accounts. Uninstall removes the startup entry for loaded profiles. An account signed out during removal may retain an inactive entry.
- **Portable or source** — Open `Cuppy.exe` from the extracted version to refresh the protected copy and sign-in tasks. Use **Installed apps → Cuppy (portable setup) → Uninstall** before switching to the MSI or EXE. This removes the copy installed for your account.

Session history stays in `%LOCALAPPDATA%\Cuppy\sessions.json`. If an earlier build saved history in a different folder, exit Cuppy and copy its `sessions.json` into `%LOCALAPPDATA%\Cuppy` before starting the new build. Keep any existing file at the destination. After uninstalling, you can delete the file to discard the recorded holder paths and times.

Keep the original MSI filename when installing or repairing Cuppy. Windows Installer uses it to find the package during a same-version update. The setup EXE caches the same file in `%LOCALAPPDATA%\Cuppy\InstallerCache` for repair. If you launched the EXE already elevated, it uses `%ProgramFiles%\Cuppy Installer Cache`. You can delete the cache after uninstalling.

## Build the Windows downloads

The source checkout includes editor settings and a coding guide in `docs/Coding-style.md`. Run `powershell.exe -NoProfile -File .\tests\Test-CuppyStyle.ps1` to check file formatting and Windows PowerShell syntax.

Build on Windows x64 with Python 3, Windows PowerShell 5.1 and the Windows .NET Framework compiler. To make a test build from the repository root, choose a fresh output directory.

```powershell
python build/release.py --output dist/test-build
```

The release version is pinned in `VERSION`. To verify a release, download its setup EXE, MSI, portable ZIP and `SHA256SUMS.txt` from GitHub Releases into the same folder. From the corresponding source version, run `python build/release.py --verify dist/1.0.1`, substituting that folder. The builder checks an existing default output directory without overwriting it.

The source checkout includes the windowless launcher so users can open it directly. After changing `VERSION`, the launcher source or its icon, regenerate it with `powershell.exe -NoProfile -File .\build\Build-CuppyLauncher.ps1`. The release builder verifies the MSI payload against the ZIP and checks that the EXE embeds the same MSI offered separately.

The tray uses the full cup drawing. The window, installer and README retain their own margins around the same center. After changing the drawing, run `powershell.exe -NoProfile -File .\build\New-CuppyIcon.ps1 -Readme` and rebuild the launcher. The artwork script requires Python with Pillow for the README. The 288×256 header GIF displays at 54×48, including 6 pixels of transparent space on the right. The tray-state table displays a separate 256×256 animation at 40×40.

For a manual sign-in test, use a disposable Windows desktop with UAC enabled. Install Cuppy and confirm that the cup appears. Disable **Cuppy** in Startup apps and sign out and back in. Both account tasks should stay idle until you open Cuppy from Start. Re-enable startup and sign in again. Confirm that both tasks run, the tray appears and the blocker window stays closed. Double-click the cup and compare its list with **DISPLAY** in `powercfg /requests`. Uninstall and check that both tasks, the startup entry and the Start shortcuts disappear. Repeat with the portable ZIP and check that uninstall leaves the extracted folder alone.

## Prepare a GitHub release

Run **Build Windows packages** manually to test a build and download its workflow artifact. The Windows runner compiles the launcher, tests the app and exercises MSI installation, upgrade, repair and removal. Manual runs leave GitHub Releases unchanged.

After the manual run passes, push one tag, either `1.0.1` or `v1.0.1`, matching `VERSION` on that commit. Wait for the workflow to create the release draft. Creating a release yourself, even as a draft, prevents the workflow from attaching the downloads.

The tag run repeats the Windows tests, verifies the three downloads against `SHA256SUMS.txt` and confirms the tag still points to the tested commit. It attaches all four files to an unpublished draft with generated notes.

Review the draft before publishing. Confirm that the setup EXE, MSI, portable ZIP and checksum file all came from the same workflow run. Reruns leave existing drafts and published releases unchanged. If an upload failed partway through, use the artifact from that run to complete the draft.
