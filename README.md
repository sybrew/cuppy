# <img src=".github/assets/cuppy.gif" width="54" height="48" align="left" alt=""> Cuppy

Find out what’s keeping your monitor on. Cuppy puts an espresso cup in the Windows system tray. When a program or driver asks Windows to keep the display awake, the cup starts steaming. Double-click it to see who made the request. Cuppy leaves your power settings and the programs it reports alone.

## Install Cuppy on Windows

You’ll need x64 Windows build 14393 or later, Windows PowerShell 5.1 and an administrator account with User Account Control enabled. Cuppy reads English output from `powercfg`.

If you installed Cuppy from a source or portable ZIP, remove **Cuppy (portable setup)** from **Settings → Apps → Installed apps** before switching to the setup EXE or MSI. Your history stays in place.

1. Download **`Cuppy-1.0.1-windows-x64-setup.exe`** from [GitHub Releases](https://github.com/sybrew/cuppy/releases). Run it from the Windows account that will use Cuppy and approve the Windows prompt. If you prefer the ZIP, extract the entire archive and open `Cuppy.exe`.
2. When setup finishes, the cup is already in the tray and monitoring display requests. Cuppy starts at sign-in without opening a terminal. Only the reader runs elevated.
3. Double-click the cup near the clock to see any active display blockers. If you don’t see it, open the tray overflow. Use **Set up Cuppy** from Start to repair registration or enable a second account on an MSI installation.

To turn off automatic startup for both the tray and reader, go to **Settings → Apps → Startup** and switch **Cuppy** off. The change takes effect at your next sign-in. You can still open **Cuppy** from Start to run both for the current session.

[Installation, repair and local builds](docs/Windows.md)

## Read the cup

Once the reader is reporting, the cup shows one of three states.

| Tray icon | State | What it means |
| :---: | --- | --- |
| <img src=".github/assets/cup-cold.png" width="40" height="40" alt=""> | **Cold** · dark grey square | Windows reports no display request. At least 10 seconds have passed since the last mouse or keyboard input. |
| <img src=".github/assets/cup-warm.png" width="40" height="40" alt=""> | **Warm** · red square, one wisp | Recent input restarted the screen timer. The wisp lasts 10 seconds. |
| <img src=".github/assets/cup-steaming.gif" width="40" height="40" alt=""> | **Steaming** · red square, three moving wisps | A `DISPLAY` request is active. The cup keeps steaming even if you just moved the mouse. |

Hover over a steaming cup to see how long the display has been held awake. When the cup is warm or cold, the tip shows when the screensaver and monitor-off timers are due, if enabled.

## Find the program

Double-click the cup, or right-click it and choose **Open Cuppy**. Each entry is an active `DISPLAY` request. You can see the holder, the reason Windows gives and, for a process, its executable path. The tray also shows matching command lines it can read in your Windows session. Several processes can share the same executable, so a matching command line alone doesn’t identify which instance made the request. When the last request ends, the list clears.

![The Display blockers window shows a video player, the reason for its request, its path and its command line](.github/assets/power-requests.png)

For example, a video player can request that the display stay on during playback. An audio player can keep the computer awake with a `SYSTEM` request and still let the monitor turn off. A system-only request leaves the cup unchanged.

Some programs keep the display lit by repeatedly resetting the idle timer. Windows doesn’t list those resets in `powercfg /requests`, so Cuppy can’t identify their source. If the window says the reader is unavailable, open **Set up Cuppy** in the account that uses the tray.

## History and removal

Right-click the cup to see when the last steaming stretch ended. The live request list stays in memory. When a stretch starts or ends, Cuppy updates `%LOCALAPPDATA%\Cuppy\sessions.json`. It keeps up to 100 completed stretches with their times and the holders present at the start.

Close the window to return to the tray. To quit the tray, right-click the cup and choose **Exit**. The reader keeps running. Open **Cuppy** from Start to bring the tray back.

To remove Cuppy, use Windows **Settings → Apps → Installed apps**. Uninstall removes its registered tasks and installed files. Your session history stays in place. [Removal and switching between packages](docs/Windows.md#repair-upgrade-or-remove)

## License and support

Cuppy is free to use. Sybre Waaijer develops it under the [MIT License](LICENSE). The idea for the cup came from Tomas Franzén’s Caffeine for macOS. Cuppy has its own code and artwork.

Donations are optional. [Sponsor development](https://github.com/sponsors/sybrew)
