# FFR fullscreen handoff test

Run `/usr/bin/python3 tools/kait2en/ffr-fit.py --install` on the GNOME host.
The launcher uses the native Faugus installation, one profile targeting
`FFRS.exe`, and Gamescope with an SDL backend and a private XWayland display.
Version 2 launches Faugus on GNOME and wraps UMU in Gamescope. If the
Faugus Python interface is unavailable it starts the packaged launcher
inside Gamescope via `--game`.
Keep the Wayland driver enabled for FFR. Leave Gamescope out of the Faugus
launch arguments. Keep the existing Artitux command there.

## Test

1. Save progress and close FFR. Start a Punktfunk **Only screen** desktop
   stream at 1920×1080 and 1×.
2. Open **FFR (1080p Fit)** on that desktop. Leave FFR at 1920×1080 fullscreen.
3. At a menu, quit streaming. Wait for the panel to return and use local
   input. Check picture size and pointer alignment.
4. Reconnect once without restarting FFR. Check framing and input again.
5. Run `~/.local/bin/punktfunk-ffr-fit --report` before launching it again.

Gamescope gives the game a 1920×1080 display. The outer window follows
the desktop in fullscreen. On a 3072×1920 panel, a fitted 16:9 picture
should be 3072×1728 with 96 pixels above and below. The game can add
its own borders. These dimensions are targets, not measurements.

## Diagnostics and removal

The report shows the most recent run. GNOME output tracking needs PyGObject.
The module check reads the current user's FFRS.exe mappings when visible.
An absent module line leaves the driver unverified. The normal Faugus
shortcut keeps its Wayland setting. The Fit shortcut expects winex11.drv
on the private display. Run `--report` while a launch is stuck to see
the last recorded stage. The process summary can include other games.

After installing, test once from GNOME without streaming, then close FFR
before the streaming test. If another Fit instance still holds the lock,
close its Gamescope window before retrying.

If startup fails, use the original Faugus entry. The launcher leaves the host,
Faugus configuration and game files unchanged. Launching FFR still uses its
usual saves and prefix. Close the game and run
`~/.local/bin/punktfunk-ffr-fit --remove` to remove the shortcut and executable.
The filtered report remains in the user state directory under
`punktfunk-kait2en/ffr-fit/latest.log`.

## Automated checks

Run `python3 tools/kait2en/test_ffr_fit.py`. The tests use temporary profiles
and simulated Gamescope and Faugus commands. They do not test GPU presentation.
