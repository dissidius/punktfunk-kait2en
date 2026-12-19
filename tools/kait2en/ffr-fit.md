# FFR fullscreen handoff test

## Recommended daily launcher

The flexible test passed manual 1080p/1440p selection and repeated
streaming handoffs on KaiT2en. The hybrid test caused distorted
fullscreen rendering after live private-display changes. Keep the
private Gamescope display at 2560×1440 for the daily launcher.

Close FFR and run
`/usr/bin/python3 tools/kait2en/ffr-fit.py --install-seamless`. This
installs **FFR (Seamless)** in the GNOME app menu, replacing the
previous project-owned Fit shortcut if present. The original Faugus
profile, Artitux launch arguments, Wine prefix and saves are unchanged.
No root privileges, host upgrade or system service changes are needed.

Launch the shortcut directly from GNOME, either locally or after
connecting to the desktop from a phone. There is no wait for a stream.
The launcher chooses the initial 1080p or 1440p output from a single
matching virtual display. All other layouts use 1440p as the initial
output. The private XWayland display starts at 1440p and no resolution
requests are made after game launch. FFR retains control of rendering
resolution; Gamescope fits the image to the active display.

The daily shortcut uses the native Wayland backend (no SDL fallback)
and disables verbose Wine system tracing. The streamed flexible path
has been verified on KaiT2en; direct local startup and installation
have been exercised with simulated tools and require one real smoke
test. If a new version of Faugus or Gamescope breaks the launcher,
the original Faugus profile remains usable.

Launch directly with `~/.local/bin/punktfunk-ffr-fit --seamless` or view
diagnostics using `~/.local/bin/punktfunk-ffr-fit --report`. Remove only
the generated shortcut and executable with
`~/.local/bin/punktfunk-ffr-fit --remove`; logs remain available.

## Fixed-resolution handoff test

Close FFR. Run `/usr/bin/python3 tools/kait2en/ffr-fit.py --fit-test` from
the physical GNOME desktop, then connect a single phone in Only screen
mode at 1080p or 1440p, 1×. The script launches Faugus automatically after
the display settles. Faugus retains the original game, prefix, runner and
Artitux arguments. Gamescope uses its native Wayland backend if advertised
in its help output, with SDL as a fallback. The test specifies both the
private and initial output dimensions at 60 Hz. It checks the private
XWayland mode before launch using xrandr if available. If the initial mode
differs, it requests the streaming mode once through the private Gamescope
server. Subsequent mode changes are logged without modifying them.

Quit streaming in a menu with the game still open. The goal is to fill the
width of the Retina panel while preserving the 16:9 picture, using
Gamescope's fit scaler. The game may select a lower rendering mode.
Check the resolution shown in the game's settings, observe flicker both
during and after streaming, then reconnect once if playback is smooth.
Confirm local and remote
input. Quit the game normally. The local report is
`~/.local/state/punktfunk-kait2en/ffr-fit/latest.log`.
No launcher installation, host settings changes or Faugus profile edits
are needed. The test uses the existing prefix and game saves.

## Adaptive private-display test

After confirming that FFR works at 1080p Fit, close the game and run
`/usr/bin/python3 tools/kait2en/ffr-fit.py --adaptive-test`. Connect a single
phone at 1920×1080, Only screen, 1×. Keep the game's initial fullscreen
resolution at 1920×1080. The test uses the same Gamescope backend as Fit.
It requests a different private XWayland mode only after two consecutive
readings of the GNOME layout and Punktfunk session count agree:

- No active sessions, sole eDP-1 at 3072×1920 and 2×: 2560×1440.
- One active session, sole Meta output at 1080p or 1440p and 1×: its mode.
- Other layouts or session counts: no request.

The local target uses FFR's observed maximum 16:9 mode. Gamescope fits the
picture to the Retina screen without stretching it. The host resolution is
not changed. The X11 query and mode request have a libX11 fallback if the
corresponding command-line tools are unavailable. Requests require the
private Gamescope server; an unconfirmed change stops further switching.

Quit the first stream, check picture, in-game resolution and local input,
then reconnect at 1080p without closing FFR. Quit that stream and check
again. Leave game settings unchanged during this test. Exit FFR normally
and send `latest.log`. A confirmed mode indicates only the private X server's
dimensions, not whether FFR has resized its render surface. Wine display
tracing is enabled for this run and may affect performance.

## Independent game and stream resolution test

The adaptive test changed the private display size successfully on KaiT2en,
but FFR did not offer 1440p after a 1080p launch. Use
`/usr/bin/python3 tools/kait2en/ffr-fit.py --flex-test` to advertise
2560×1440 before starting Wine while using the phone's requested size as
Gamescope's initial output. The private mode is checked at startup. Later
mode changes are observed without overriding the game. The host and the
existing adaptive test are unchanged.

Start with FFR closed and its saved fullscreen game resolution at 1080p.
Connect a single phone in Only screen mode at 1920×1080, 1×. Check whether
both 1080p and 1440p are selectable in FFR. Try switching to 1440p, back to
1080p, and then quit the stream. Check both modes again on the Mac and
reconnect once. Exit the game normally and send `latest.log`.

This test does not automatically change the game's render resolution.
When FFR renders at 1440p, Gamescope can downscale the picture for the
1080p output, which may require more GPU work. If the game still removes
1440p from its options, report when that happens. The experiment does
not prove that the game itself refreshes its mode list dynamically.

## Hybrid handoff test

On KaiT2en the independent display test exposed both 1080p and 1440p in
FFR and preserved the game across disconnects. To test whether that full
mode list survives automatic private-display changes, run
`/usr/bin/python3 tools/kait2en/ffr-fit.py --hybrid-test` with the game
closed and its saved fullscreen resolution at 1080p.

The first stream uses the flexible 1440p private display, independent
of the phone output. After the first stable local handoff the test
requests 1440p locally and the phone resolution on subsequent streams.
It checks the actual private mode once per settled layout, leaving
in-game selections alone between handoffs. If a request cannot be
confirmed, further switching stops and the game is left running.

Connect at 1080p. Confirm both game resolutions are offered. Quit
streaming, reconnect at 1080p, then quit again. After each handoff, check
whether FFR still offers both resolutions and whether it updates its
selected game resolution without a manual change. Test local and remote
input, then quit FFR. The report remains in `latest.log`.

This is a separate experiment, not a replacement for the verified
flexible mode. A private display mode change alone does not prove that
FFR changed the game's rendering resolution.

## One-run Wine Wayland test

From the GNOME desktop, close FFR and run
`/usr/bin/python3 tools/kait2en/ffr-fit.py --wayland-test`. Within three
minutes connect one phone to the desktop in Only screen mode at 1× and
1080p or 1440p. The script launches the existing Faugus profile once after
the virtual output settles. Keep Artitux in that profile. No installation,
Gamescope or display configuration changes are involved.

The test sets `WINE_DISABLE_VULKAN_FULLSCREEN_HACK=1` to compare compositor
scaling with GE-Proton's Vulkan scaler. It requests native Wayland, enables
Wine system tracing for this run, and saves a filtered summary in
`$XDG_STATE_HOME/punktfunk-kait2en/ffr-fit/wayland.log` (default state
directory `~/.local/state`). Keep the terminal open until the game closes.
This is a functional test. Tracing can affect performance.

Quit streaming from an in-game menu. Look for full width with thin bars
above and below on the Retina panel. Check pointer position and local input.
A Wine host mode line means Wine reported the host size. It does not show
the game's rendered dimensions. Missing trace lines are inconclusive.
Launching normally restores the profile's usual environment.

## Separate Gamescope shortcut

Version 2 runs Gamescope as a fullscreen window on GNOME Wayland. FFR sees
a private XWayland display that survives removal of the streaming monitor.
The regular Faugus shortcut keeps its Wine Wayland setting.

## Installation

Use the native Faugus package with one profile targeting `FFRS.exe`. Leave
Artitux in the launch arguments. Leave Gamescope out of those arguments.
The Fit shortcut uses Faugus on GNOME and inserts Gamescope just before
UMU in a temporary command. On systems without the Faugus Python interface
the packaged `--game` launcher runs inside Gamescope instead.

Run from the repository root on the Fedora desktop. Each command replaces
only the separate Fit shortcut and launcher.

- `/usr/bin/python3 tools/kait2en/ffr-fit.py --install --native` installs **FFR (Retina Auto)**.
- `/usr/bin/python3 tools/kait2en/ffr-fit.py --install` installs **FFR (1080p Fit)**.

Retina Auto needs PyGObject, xprop and xrandr. It requests a private screen
of 3072×1920 when eDP-1 is the sole active output at that resolution. It
requests 1920×1080 with a single 1080p Meta output. Two consecutive readings
must agree. Other layouts are ignored. It never sets the host resolution.
An unavailable or unconfirmed switch stops further requests for that run.

## Test

1. Close FFR and any previous Fit instance. Start a single **Only screen**
   desktop stream at 1920×1080, 1×. Open the new shortcut.
2. Use Borderless Windowed and save progress. At a menu, quit the stream.
   Wait five seconds and try the trackpad and keyboard on the Mac.
3. Check the game image and pointer alignment. Reconnect without restarting
   the game and check the picture again.
4. Run `~/.local/bin/punktfunk-ffr-fit --report` before launching again.
   If startup stalls, run the same command while the launcher is active.

A confirmed size is the private X server's response. The game may retain
its previous render size or add bars. Fixed 1080p Fit preserves the aspect
ratio, targeting a 3072×1728 picture on this panel with 96 pixels above
and below. These are targets, not measurements.

## Diagnostics and removal

The filtered report is in the user state directory under
`punktfunk-kait2en/ffr-fit/latest.log`. The process summary can include other
games. A missing FFRS.exe driver line leaves the driver unverified.

If startup fails, close the test window and use your normal Faugus shortcut.
The game still uses its usual prefix and saves. Run
`~/.local/bin/punktfunk-ffr-fit --remove` to remove the extra shortcut and
executable. The log remains available.

Run `/usr/bin/python3 tools/kait2en/test_ffr_fit.py` for the simulated tests.
They exercise launch and resolution switching without a GPU.
