#!/usr/bin/env python3
"""Test an FFR desktop handoff under Wine Wayland or Gamescope."""

import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import threading
import time


def xdg(key, fallback):
    return Path(os.getenv(key) or Path.home() / fallback)


DATA = xdg("XDG_DATA_HOME", ".local/share")
CONFIG = xdg("XDG_CONFIG_HOME", ".config")
STATE = xdg("XDG_STATE_HOME", ".local/state") / "punktfunk-kait2en" / "ffr-fit"
APP = DATA / "applications/punktfunk-ffr-fit.desktop"
BIN = Path.home() / ".local/bin/punktfunk-ffr-fit"
MARK = "X-Punktfunk-FFR-Fit=true"
SELF = Path(__file__).resolve()


def game_id():
    for base in (DATA, CONFIG):
        db = base / "faugus-launcher/games.json"
        if not db.is_file():
            continue
        games = json.loads(db.read_text())
        if not isinstance(games, list):
            raise ValueError(f"Unrecognized Faugus database in {db}")
        matches = [g for g in games if isinstance(g, dict) and
                   Path(str(g.get("path", ""))).name.casefold() == "ffrs.exe"]
        if len(matches) > 1:
            raise ValueError("Multiple FFR profiles found. Keep one or use the original launcher.")
        if not matches:
            continue
        game = matches[0]
        key = game.get("gameid")
        if not isinstance(key, str) or not key.strip() or key.startswith("-"):
            raise ValueError("Invalid FFR profile ID")
        if any(Path(arg).name == "gamescope" for arg in shlex.split(game.get("launch_arguments") or "")):
            raise ValueError("This profile already launches Gamescope. Avoid nesting it twice.")
        return key
    raise ValueError("No FFRS.exe profile in the native Faugus games.json files")


def require(name):
    path = shutil.which(name)
    if not path:
        raise ValueError(f"Missing {name} on PATH")
    return path


def plan(require_wayland=False):
    if not os.getenv("WAYLAND_DISPLAY"):
        raise ValueError("Start this from the GNOME Wayland session")
    if os.getenv("GAMESCOPE_WAYLAND_DISPLAY") or os.getenv("WAYLAND_SOCKET"):
        raise ValueError("Already inside Gamescope or using an inherited Wayland socket")
    gamescope = require("gamescope")
    faugus = require("faugus-launcher")
    key = game_id()
    help_text = subprocess.run([gamescope, "--help"], stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, timeout=10, text=True).stdout
    for flag in ("--backend", "--scaler", "--fullscreen"):
        if flag not in help_text:
            raise ValueError(f"Installed Gamescope does not advertise {flag}")
    if require_wayland and not re.search(r"(?m)^\s*wayland\s*=>", help_text):
        raise ValueError("FFR Seamless requires the native Gamescope Wayland backend")
    return [sys.executable, str(SELF), "--profile", faugus, gamescope, key]


def stage(message):
    print(f"FFR fit: {message}", flush=True)


def profile(faugus, gamescope, key):
    # Faugus owns its splash and updater on GNOME. Wrap only the game command.
    directories = (Path(faugus).resolve().parent, Path("/usr/share/faugus-launcher"),
                   Path("/usr/lib/faugus-launcher"), Path("/usr/libexec/faugus-launcher"))
    for folder in directories:
        if (folder / "faugus/runner.py").is_file():
            sys.path.insert(0, str(folder))
            os.environ["PYTHONPATH"] = os.pathsep.join(filter(None, (str(folder), os.getenv("PYTHONPATH"))))
            break
    try:
        from faugus import runner
    except ImportError as exc:
        if getattr(exc, "name", None) not in ("faugus", "faugus.runner"):
            raise
        runner = None
    if not all(hasattr(runner, name) for name in
               ("load_game_from_json", "build_launch_command", "UMU_RUN", "FaugusRun")):
        stage("standalone Faugus package, using its --game entry point")
        scope(gamescope, [faugus, "--game", key])
        return

    game = runner.load_game_from_json(key)
    if not game or Path(game["path"]).name.casefold() != "ffrs.exe":
        raise ValueError("Faugus could not resolve the selected FFR profile")
    # This copy exists for one invocation. The usual shortcut keeps Wine Wayland.
    temp = dict(game, wayland=False)
    tokens = shlex.split(runner.build_launch_command(temp))
    if tokens.count(str(runner.UMU_RUN)) != 1:
        raise ValueError("Expected one UMU command in the FFR profile")
    index = tokens.index(str(runner.UMU_RUN))
    tokens[index:index] = [sys.executable, str(SELF), "--scope", gamescope]
    stage("Faugus profile loaded on GNOME, waiting for game command")
    run = runner.FaugusRun(shlex.join(tokens), None, game.get("pre_launch", ""),
                           game.get("post_launch", ""), key, title=game.get("title", ""),
                           exe=game["path"])
    run.run()


def scope(gamescope, command):
    if not command:
        raise ValueError("Missing game command")
    resolution = os.environ.get("PF_FFR_SIZE", "1920x1080")
    if resolution not in ("1920x1080", "2560x1440"):
        raise ValueError("Unsupported Fit resolution")
    inner = "2560x1440" if os.getenv("PF_FFR_FLEX") == "1" else resolution
    w, h = inner.split("x")
    out_w, out_h = resolution.split("x")
    testing = os.environ.get("PF_FFR_TEST") == "1"
    backend = "sdl"
    if testing:
        help_text = subprocess.run([gamescope, "--help"], stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, timeout=10, text=True).stdout
        if re.search(r"(?m)^\s*wayland\s*=>", help_text):
            backend = "wayland"
        elif os.getenv("PF_FFR_SEAMLESS") == "1":
            raise ValueError("FFR Seamless requires the native Gamescope Wayland backend")
        stage(f"Gamescope {backend} backend, output {resolution} at 60 Hz")
    stage(f"starting fullscreen Gamescope on Wayland, inner display {inner}")
    os.environ.update(SDL_VIDEODRIVER="wayland", PF_FFR_OUTER_X=os.getenv("DISPLAY", ""))
    argv = [gamescope, "--backend", backend, "-f", "-w", w, "-h", h]
    if testing:
        argv += ["-W", out_w, "-H", out_h, "-r", "60"]
    argv += ["-S", "fit", "-F", "linear", "--", sys.executable, str(SELF), "--inside", *command]
    os.execv(gamescope, argv)


def inside(command):
    # Refuse a fallback to the desktop X server, which loses the virtual CRTC.
    display = os.getenv("DISPLAY")
    outer = os.environ.pop("PF_FFR_OUTER_X", "")
    if (not os.getenv("GAMESCOPE_WAYLAND_DISPLAY") or not display or
            display.split(".")[0] == outer.split(".")[0]):
        raise ValueError("Gamescope did not provide an isolated XWayland display")
    # The game uses the stable private X server. GNOME remains on Wayland.
    os.environ.pop("WAYLAND_DISPLAY", None)
    os.environ["PF_FFR_PRIVATE_X"] = display
    for key in ("WAYLAND_SOCKET", "PROTON_ENABLE_WAYLAND", "PROTON_USE_WAYLAND",
                "WINE_GRAPHICS_DRIVER", "WAYLANDDRV_PRIMARY_MONITOR", "PROTON_WAYLAND_MONITOR"):
        os.environ.pop(key, None)
    os.environ.update(SDL_VIDEODRIVER="x11", GDK_BACKEND="x11", QT_QPA_PLATFORM="xcb")
    stage("isolated XWayland ready, starting " + Path(command[0]).name)
    if os.environ.pop("PF_FFR_TEST", "") == "1":
        flex = os.environ.pop("PF_FFR_FLEX", "") == "1"
        adaptive = os.environ.pop("PF_FFR_ADAPTIVE", "") == "1"
        size = (2560, 1440) if flex else tuple(map(int, os.environ["PF_FFR_SIZE"].split("x")))
        before = prepare_game_mode(size)
        if flex:
            stage("hybrid mode: preserve the initial 1440p mode until the first local handoff"
                  if adaptive else "flexible mode: leave resolution changes to the game")
            if before != size:
                stage("1440p launch mode unconfirmed; check the game's available resolutions")
        with subprocess.Popen(command) as game:
            if flex and adaptive:
                hybrid_mode(game, before)
            elif adaptive:
                adaptive_mode(game, before)
            else:
                monitor_game_mode(game, before)
            raise SystemExit(game.wait())
    if os.environ.pop("PF_FFR_RETINA", "") != "1":
        os.execv(command[0], command)
    with subprocess.Popen(command) as game:
        track_panel(game)
        raise SystemExit(game.wait())


STREAM = (1920, 1080)
RETINA = (3072, 1920)


def target_mode(layout):
    # Ignore incomplete, mixed and docked layouts during the transition.
    if re.fullmatch(r"Meta-[0-9]+ 1920x1080 @[0-9.]+x", layout):
        return STREAM
    if re.fullmatch(r"eDP-1 3072x1920 @[0-9.]+x", layout):
        return RETINA
    return None


def query(*argv):
    return subprocess.check_output(argv, env=dict(os.environ, LC_ALL="C"), timeout=3,
                                   stderr=subprocess.DEVNULL, text=True).strip()


def set_mode(size):
    # The property belongs to Gamescope server 0, never the GNOME display.
    prop = "GAMESCOPE_XWAYLAND_MODE_CONTROL"
    w, h = size
    try:
        server = query("xprop", "-root", "GAMESCOPE_XWAYLAND_SERVER_ID")
        if not re.fullmatch(r"GAMESCOPE_XWAYLAND_SERVER_ID\(CARDINAL\)\s*=\s*0", server):
            raise ValueError("unverified Gamescope display")
        query("xprop", "-root", "-f", prop, "32c", "-set", prop, f"0, {w}, {h}, 1")
    except FileNotFoundError:
        query(sys.executable, str(SELF), "--x11-set-mode", f"{w}x{h}")
    for _ in range(8):
        time.sleep(0.25)
        if current_game_mode() == size:
            return True
    return False


def x11_operation(size=None):
    # Isolate Xlib because it terminates on connection loss.
    import ctypes as c
    lib = c.CDLL("libX11.so.6")
    ptr, n, u, word = c.c_void_p, c.c_int, c.c_ulong, c.c_long

    def bind(name, result, *args):
        fn = getattr(lib, name)
        fn.restype = result
        fn.argtypes = list(args)
        return fn

    open_display = bind("XOpenDisplay", ptr, c.c_char_p)
    close_display = bind("XCloseDisplay", n, ptr)
    default_screen = bind("XDefaultScreen", n, ptr)
    root_window = bind("XRootWindow", u, ptr, n)
    width = bind("XDisplayWidth", n, ptr, n)
    height = bind("XDisplayHeight", n, ptr, n)
    display = open_display(None)
    if not display:
        raise ValueError("X11 screen unavailable")
    try:
        screen = default_screen(display)
        if size is None:
            return width(display, screen), height(display, screen)
        if not os.getenv("DISPLAY") or os.getenv("PF_FFR_PRIVATE_X") != os.getenv("DISPLAY"):
            raise ValueError("unverified private X11 connection")
        atom = bind("XInternAtom", u, ptr, c.c_char_p, n)
        free = bind("XFree", n, ptr)
        prop = bind("XGetWindowProperty", n, ptr, u, u, word, word, n, u,
                    c.POINTER(u), c.POINTER(n), c.POINTER(u), c.POINTER(u), c.POINTER(ptr))
        change = bind("XChangeProperty", n, ptr, u, u, u, n, n, ptr, n)
        sync = bind("XSync", n, ptr, n)
        root = root_window(display, screen)
        token = atom(display, b"GAMESCOPE_XWAYLAND_SERVER_ID", 1)
        control = atom(display, b"GAMESCOPE_XWAYLAND_MODE_CONTROL", 1)
        if not token or not control:
            raise ValueError("unverified Gamescope display")
        cardinal = 6
        kind, fmt, count, extra, data = u(), n(), u(), u(), ptr()
        try:
            code = prop(display, root, token, 0, 1, 0, cardinal, c.byref(kind),
                        c.byref(fmt), c.byref(count), c.byref(extra), c.byref(data))
            if (code or kind.value != cardinal or fmt.value != 32 or count.value != 1
                    or extra.value or not data.value or c.cast(data, c.POINTER(u))[0] != 0):
                raise ValueError("unverified Gamescope display")
        finally:
            if data.value:
                free(data)
        values = (u * 4)(0, *size, 1)
        change(display, root, control, cardinal, 32, 0, c.cast(values, ptr), 4)
        sync(display, 0)
    finally:
        close_display(display)


def current_game_mode():
    # DISPLAY belongs to the isolated Gamescope server here.
    try:
        result = query("xrandr", "--current")
        match = re.search(r"current (\d+) x (\d+)\b", result)
        if match:
            return tuple(map(int, match.groups()))
    except (OSError, subprocess.SubprocessError):
        pass
    try:
        result = query(sys.executable, str(SELF), "--x11-screen-size")
        match = re.fullmatch(r"(\d+)x(\d+)", result)
        return tuple(map(int, match.groups())) if match else None
    except (OSError, subprocess.SubprocessError):
        return None


def prepare_game_mode(size):
    observed = current_game_mode()
    if not observed:
        stage("private XWayland mode unverified (X11 query unavailable)")
        return None
    stage(f"private XWayland initial mode {observed[0]}x{observed[1]}")
    if observed != size:
        # Correct an unexpected startup mode before Wine enumerates displays.
        try:
            set_mode(size)
        except (ValueError, OSError, subprocess.SubprocessError):
            stage("private XWayland mode request unavailable")
        observed = current_game_mode()
        if observed:
            stage(f"private XWayland mode before game {observed[0]}x{observed[1]}")
    return observed


def monitor_game_mode(game, previous):
    # Observe game-driven mode changes without competing with fullscreen requests.
    if not previous:
        return
    while game.poll() is None:
        try:
            game.wait(timeout=2)
        except subprocess.TimeoutExpired:
            current = current_game_mode()
            if current and current != previous:
                stage(f"private XWayland mode changed {current[0]}x{current[1]}")
                previous = current


def adaptive_target(layout, sessions):
    # Start with a 16:9 resolution FFR offers on the physical display.
    if sessions == 0 and layout == "eDP-1 3072x1920 @2x":
        return (2560, 1440)
    match = re.fullmatch(r"Meta-[0-9]+ (1920x1080|2560x1440) @1x", layout)
    if match and sessions == 1:
        return tuple(map(int, match[1].split("x")))
    return None


def adaptive_mode(game, initial):
    if not initial:
        stage("adaptive switching unavailable, fixed fit remains active")
        return
    read = monitor_reader()
    previous, applied = None, initial
    stage("adaptive display tracking started")
    while game.poll() is None:
        try:
            sessions = query("punktfunk-host", "ctl", "sessions")
            match = re.search(r"(?m)^sessions\s+(\d+)\s*$", sessions)
            wanted = adaptive_target(read(), int(match[1])) if match else None
        except (OSError, subprocess.SubprocessError):
            wanted = None
        if wanted and wanted == previous and wanted != applied:
            try:
                ok = set_mode(wanted)
            except (OSError, ValueError, subprocess.SubprocessError):
                ok = False
            stage(f"adaptive private display {wanted[0]}x{wanted[1]} " + ("confirmed" if ok else "unconfirmed"))
            if not ok:
                stage("further switching stopped, game left running")
                return
            applied = wanted
        previous = wanted
        try:
            game.wait(timeout=1)
        except subprocess.TimeoutExpired:
            pass


def hybrid_mode(game, initial):
    # Establish the maximum mode before Wine and keep it for the first stream.
    # Thereafter act once per settled layout, even when both targets are 1440p.
    if initial != (2560, 1440):
        stage("hybrid switching unavailable, flexible fit remains active")
        return
    read = monitor_reader()
    previous = active = None
    local_seen = False
    while game.poll() is None:
        try:
            layout = read()
            match = re.search(r"(?m)^sessions\s+(\d+)\s*$", query("punktfunk-host", "ctl", "sessions"))
            count = int(match[1]) if match else -1
            wanted = adaptive_target(layout, count)
            state = (layout, count, wanted) if wanted else None
        except (OSError, subprocess.SubprocessError):
            state = None
        if state and state == previous and state != active:
            active = state
            layout, count, wanted = state
            local_seen = local_seen or count == 0
            if local_seen:
                observed = current_game_mode()
                try:
                    ok = observed == wanted or (observed is not None and set_mode(wanted))
                except (OSError, ValueError, subprocess.SubprocessError):
                    ok = False
                stage(f"hybrid private display {wanted[0]}x{wanted[1]} "
                      + ("confirmed" if ok else "unconfirmed"))
                if not ok:
                    stage("further switching stopped, game left running")
                    return
        previous = state
        try:
            game.wait(timeout=1)
        except subprocess.TimeoutExpired:
            pass


def track_panel(game):
    read = monitor_reader()
    previous, applied = None, STREAM
    stage("Retina tracking started")
    while game.poll() is None:
        wanted = target_mode(read())
        if wanted and wanted == previous and wanted != applied:
            try:
                ok = set_mode(wanted)
            except (ValueError, OSError, subprocess.SubprocessError) as exc:
                stage(f"mode switching unavailable ({type(exc).__name__}), game left running")
                return
            w, h = wanted
            stage(f"nested display {w}x{h} " + ("confirmed" if ok else "unconfirmed"))
            if not ok:
                return
            applied = wanted
        previous = wanted
        try:
            game.wait(timeout=1)
        except subprocess.TimeoutExpired:
            pass


def replace_file(path, data, mode):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        new = Path(tmp) / "new"
        new.write_bytes(data)
        new.chmod(mode)
        new.replace(path)


def owned():
    if APP.is_symlink() or (APP.exists() and MARK not in APP.read_text().splitlines()):
        raise ValueError(f"Unrelated file at {APP}")
    if BIN.is_symlink() or (BIN.exists() and b'X-Punktfunk-FFR-Fit=true' not in BIN.read_bytes()):
        raise ValueError(f"Unrelated file at {BIN}")


def install(native, seamless=False):
    owned()
    if not re.fullmatch(r"[/A-Za-z0-9._ -]+", str(BIN)):
        raise ValueError("Unsupported shortcut path. Run this file directly.")
    name = "Seamless" if seamless else "Retina Auto" if native else "1080p Fit"
    option = " --seamless" if seamless else " --native" if native else ""
    content = f"""[Desktop Entry]
Type=Application
Name=FFR ({name})
Comment=Start Final Fantasy Resonance via Faugus in fullscreen Gamescope
Exec="{BIN}"{option}
Icon=applications-games
Terminal=false
Categories=Game;
{MARK}
"""
    replace_file(BIN, SELF.read_bytes(), 0o700)
    replace_file(APP, content.encode(), 0o644)
    print(f"Installed FFR ({name}).")


def game_process(proc):
    # Wine can rename its threads or expose a truncated executable in comm.
    def match(value):
        name = re.split(rb"[/\\]", value)[-1].lower()
        return bool(re.fullmatch(rb"ffrs(?:[.]exe|-win(?:32|64)(?:-[a-z0-9-]+)?(?:[.]exe)?)", name))

    if match((proc / "comm").read_bytes().strip()):
        return True
    return any(match(arg) for arg in (proc / "cmdline").read_bytes().split(b"\0")[:2])


def driver(details=False):
    pending = ""
    for proc in Path("/proc").glob("[0-9]*"):
        try:
            if proc.stat().st_uid != os.getuid() or not game_process(proc):
                continue
            if not details:
                return "FFRS.exe"
            observed = wine_status(proc)
            if observed != "driver pending":
                return observed
            pending = observed
        except OSError:
            continue
    return pending


def active_outputs(monitors, logicals):
    sizes = {}
    for spec, modes, _ in monitors:
        for mode in modes:
            if mode[-1].get("is-current"):
                sizes[spec[0]] = f"{mode[1]}x{mode[2]}"
    return ", ".join(sorted(f"{spec[0]} {sizes.get(spec[0], '?')} @{logical[2]:g}x"
                            for logical in logicals for spec in logical[5]))


def monitor_reader():
    # Read the outer GNOME layout only. A missing desktop bus must not stop the game.
    try:
        from gi.repository import Gio
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    except Exception:
        return lambda: ""

    def read():
        try:
            state = bus.call_sync("org.gnome.Mutter.DisplayConfig",
                                  "/org/gnome/Mutter/DisplayConfig",
                                  "org.gnome.Mutter.DisplayConfig", "GetCurrentState",
                                  None, None, Gio.DBusCallFlags.NONE, 800, None).unpack()
            return active_outputs(state[1], state[2])
        except Exception:
            return ""

    return read


def diagnostics(pipe, write):
    # Faugus prints environment values and arguments. Select known diagnostic lines.
    loaded = set()
    game_messages = set()
    last_modes = {}
    for line in pipe:
        line = re.sub(r"\x1b\[[0-9;]*[a-zA-Z]", "", line).strip()
        if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", line):
            continue
        mode = re.search(r":system:add_modes\s+(current|Faking current mode to) (\d{3,5}x\d{3,5})\b", line)
        if mode:
            if last_modes.get(mode[1]) != mode[2]:
                last_modes[mode[1]] = mode[2]
                write(("Wine host mode " if mode[1] == "current" else "Wine cached mode ") + mode[2])
            continue
        if ":loaddll:" in line:
            found = re.search(r"(?i)\b(winewayland|winex11)[.]drv\b", line)
            if found and found[1].lower() not in loaded:
                loaded.add(found[1].lower())
                write("Wine loaded " + found[1].lower() + ".drv")
            continue
        if line.startswith("[gamescope]") and re.search(
                r"\b(warn|error|fatal)\b|same buffer|vk_error|swapchain|physical device", line, re.I):
            if len(game_messages) < 25 and line not in game_messages:
                game_messages.add(line)
                write(line[:240])
            continue
        if line.startswith("FFR fit:") or re.search(
                r"BadRRCrtc|wl_subcompositor|failed to initialize|failed to create.*(window|vulkan)|"
                r"unknown option|unrecognized option|failed to connect to wayland|"
                r"failed to open display|no capable devices|SDL_Init failed", line, re.I):
            write(line.strip()[:240])
        elif re.search(r"failed to start|unhandled exception|access violation|unable to open display|"
                       r"cannot open display|could not connect to display|couldn.t open display|"
                       r"failed to load driver|fatal.*error|segmentation fault", line, re.I):
            write(line[:180])
        elif line.startswith("Traceback (most recent call last)"):
            write("FFR fit: Python traceback")
        elif re.match(r"^[A-Za-z]+(Error|Exception):", line):
            write(line.strip()[:180])
        elif "Running 'Proton" in line:
            write("FFR fit: Proton runner reached")
        elif "err:vulkan" in line.lower() or "vk_error" in line.lower():
            write("FFR fit: Vulkan error")
        elif "nodrv_CreateWindow" in line or "could not load the x11" in line.lower():
            write("FFR fit: Wine display driver failed")
        elif "ntsync: up and running" in line or "fsync: up and running" in line:
            write("FFR fit: Wine sync initialized")


def seamless_output(layout):
    # Keep the game display at 1440p. Only choose the initial output size.
    match = re.fullmatch(r"Meta-[0-9]+ (1920x1080|2560x1440) @1x", layout)
    return match[1] if match else "2560x1440"


def launch(cmd, native, fit_test=False, adaptive=False, flex=False, seamless=False):
    STATE.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (STATE / "lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("FFR Fit is already running") from None
        if driver():
            raise ValueError("Close the running FFR game before starting this test")
        log = STATE / "latest.log"
        print(f"FFR fit: private log at {log}", flush=True)
        env = dict(os.environ, PYTHONUNBUFFERED="1", PF_FFR_RETINA=str(int(native)),
                   PF_FFR_SIZE="1920x1080", PF_FFR_TEST=str(int(fit_test)),
                   PF_FFR_ADAPTIVE=str(int(adaptive)), PF_FFR_FLEX=str(int(flex)),
                   PF_FFR_SEAMLESS=str(int(seamless)))
        read = monitor_reader()
        if fit_test:
            if native:
                raise ValueError("The Fit test keeps the inner resolution fixed")
            if seamless:
                layout = read()
                env["PF_FFR_SIZE"] = seamless_output(layout)
                env["WINEDEBUG"] = "-all,trace+loaddll"
            else:
                print("Connect one phone in Only screen mode at 1080p or 1440p, 1x.", flush=True)
                layout = streaming(read, require("punktfunk-host"))
                if driver():
                    raise ValueError("FFR was already launched during the wait")
                env["PF_FFR_SIZE"] = layout.split()[1]
                env["WINEDEBUG"] = "-all,trace+loaddll,trace+system" if adaptive or flex else "-all,trace+loaddll"
        else:
            layout = ""
        with open(log, "w", opener=lambda name, flags: os.open(name, flags | os.O_NOFOLLOW, 0o600)) as out:
            os.fchmod(out.fileno(), 0o600)
            guard = threading.Lock()
            start = time.monotonic()

            def write(line):
                with guard:
                    row = f"{time.monotonic() - start:6.1f}s {line}"
                    print(row, file=out, flush=True)
                    if fit_test:
                        print(row, flush=True)

            write(f"FFR fit: {env['PF_FFR_SIZE']}, fit, Wayland host, inner XWayland")
            if adaptive and not flex:
                write("FFR fit: adaptive phone mode, 2560x1440 local target")
            if flex:
                write("FFR fit: 2560x1440 initial game display, independent phone output")
            if seamless:
                write("FFR fit: Seamless launcher, game-controlled resolution, no live display requests")
            if layout:
                write("GNOME " + layout)
            with subprocess.Popen(cmd, env=env, stdout=subprocess.PIPE, text=True,
                                  errors="replace", stderr=subprocess.STDOUT) as child:
                reader = threading.Thread(target=diagnostics, args=(child.stdout, write), daemon=True)
                reader.start()
                last = ""
                while child.poll() is None:
                    current = driver(details=fit_test)
                    if current and current != last:
                        write(f"FFR fit: game modules {current}")
                        last = current
                    active = read()
                    if active and active != layout:
                        write(f"FFR fit: GNOME {active}")
                        layout = active
                    try:
                        child.wait(timeout=2 if last else 1)
                    except subprocess.TimeoutExpired:
                        pass
                reader.join(timeout=2)
                if fit_test and (not last or "driver pending" in last):
                    write("FFR fit: game process driver unverified")
                write(f"FFR fit: launcher exit {child.returncode}")
                return child.returncode


def show_status():
    lock = STATE / "lock"
    busy = False
    if lock.exists():
        with lock.open() as handle:
            try:
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                busy = True
    print("Fit launcher currently active:", "yes" if busy else "no")
    if not busy:
        return
    # Names only. Command lines and environments can contain private data.
    found = set()
    for proc in Path("/proc").glob("[0-9]*"):
        try:
            if proc.stat().st_uid != os.getuid():
                continue
            name = (proc / "comm").read_text(errors="replace").strip()
            if re.fullmatch(r"gamescope(?:-w)?|faugus[.a-z_-]*|FFRS[.]exe|umu-run|wine(server)?(64)?", name, re.I):
                found.add(name)
        except OSError:
            pass
    print("Matching processes for this user:", ", ".join(sorted(found)) or "none")
    print("FFRS driver currently visible:", driver(details=True) or "unknown")


def streaming(read, host, timeout=180):
    # Wait for a single, stable Only screen session with no active physical output.
    deadline = time.monotonic() + timeout
    previous = None
    while time.monotonic() < deadline:
        layout = read()
        if layout == previous and re.fullmatch(r"Meta-[0-9]+ (1920x1080|2560x1440) @1x", layout):
            try:
                sessions = query(host, "ctl", "sessions")
            except (OSError, subprocess.SubprocessError):
                sessions = ""
            if re.search(r"(?m)^sessions\s+1\s*$", sessions) and read() == layout:
                return layout
        previous = layout
        time.sleep(1)
    raise ValueError("No single Only screen stream at 1080p or 1440p and 1x within three minutes")


def wine_status(proc):
    modules = (proc / "maps").read_bytes().lower()
    names = [s for s in ("winewayland.drv", "winex11.drv") if s.encode() in modules]
    if not names:
        return "driver pending"
    status = ", ".join(names)
    # Report only the one boolean. Do not write environment values or command lines.
    try:
        entries = (proc / "environ").read_bytes().split(b"\0")
        flag = next((v for v in (b"0", b"1") if b"WINE_DISABLE_VULKAN_FULLSCREEN_HACK=" + v in entries), None)
    except OSError:
        flag = None
    state = {b"1": "disabled", b"0": "enabled"}.get(flag, "unknown")
    return f"{status}, Vulkan fullscreen override {state}"


def wine_display_events(pipe, write):
    last_mode = last_version = None
    for line in pipe:
        # Faugus can also print the command and environment. Emit only typed fields.
        if "host_modes_count" in line:
            found = re.search(r":system:add_modes\s+current (\d{3,5}x\d{3,5})\b.*host_modes_count", line)
            if found and found[1] != last_mode:
                last_mode = found[1]
                write("Wine host mode " + last_mode)
        elif "Running protonfixes on" in line:
            found = re.search(r'Running protonfixes on "(GE-Proton[\w.-]{1,40})"', line)
            if found and found[1] != last_version:
                last_version = found[1]
                write("Runner " + last_version)
        elif "Traceback (most recent call last)" in line:
            write("Launcher Python error")
        elif "BadRRCrtc" in line:
            write("X11 BadRRCrtc error")
        elif "VK_ERROR_DEVICE_LOST" in line:
            write("Vulkan device lost")


def wayland_test():
    if not os.getenv("WAYLAND_DISPLAY") or os.getenv("GAMESCOPE_WAYLAND_DISPLAY"):
        raise ValueError("Run this from GNOME Wayland outside Gamescope")
    faugus, host = require("faugus-launcher"), require("punktfunk-host")
    key = game_id()
    read = monitor_reader()
    if not read():
        raise ValueError("Cannot read the active GNOME displays")
    STATE.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (STATE / "lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("A Fit launcher or Wayland test is already active") from None
        if driver():
            raise ValueError("Close FFR before starting the Wayland test")
        print("Waiting up to 3 minutes for one 1080p or 1440p Only screen session at 1x.", flush=True)
        layout = streaming(read, host)
        if driver():
            raise ValueError("FFR was already launched during the wait")
        env = dict(os.environ, PROTON_ENABLE_WAYLAND="1", WINE_DISABLE_VULKAN_FULLSCREEN_HACK="1",
                   PYTHONUNBUFFERED="1", WINEDEBUG="-all,trace+system")
        path = STATE / "wayland.log"
        with open(path, "w", opener=lambda p, flags: os.open(p, flags | os.O_NOFOLLOW, 0o600)) as log:
            os.fchmod(log.fileno(), 0o600)
            start, guard = time.monotonic(), threading.Lock()

            def write(line):
                with guard:
                    row = f"{time.monotonic()-start:6.1f}s {line}"
                    print(row, file=log, flush=True)
                    print(row, flush=True)

            write("GNOME " + layout)
            write("Launching FFR via Faugus with GE Vulkan fullscreen scaling disabled for this run")
            with subprocess.Popen([faugus, "--game", key], env=env, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, text=True, errors="replace") as child:
                reader = threading.Thread(target=wine_display_events, args=(child.stdout, write), daemon=True)
                reader.start()
                last = ""
                while child.poll() is None:
                    status = driver(details=True)
                    if status and status != last:
                        write("FFR " + status)
                        last = status
                    active = read()
                    if active and active != layout:
                        layout = active
                        write("GNOME " + layout)
                    try:
                        child.wait(timeout=1)
                    except subprocess.TimeoutExpired:
                        pass
                reader.join(timeout=2)
                if not last or "driver pending" in last:
                    write("Could not verify the FFR driver")
                write(f"Faugus exit {child.returncode}")
                return child.returncode


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--native", action="store_true", help="follow the undocked Retina panel after disconnect")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--fit-test", action="store_true", help="run a fixed-resolution Gamescope test")
    mode.add_argument("--adaptive-test", action="store_true", help="follow the restored Retina panel")
    mode.add_argument("--flex-test", action="store_true", help="expose 1440p at launch regardless of stream size")
    mode.add_argument("--hybrid-test", action="store_true", help="expose 1440p at launch, adapt after the first handoff")
    mode.add_argument("--x11-screen-size", action="store_true", help=argparse.SUPPRESS)
    mode.add_argument("--x11-set-mode", choices=("1920x1080", "2560x1440", "3072x1920"), help=argparse.SUPPRESS)
    mode.add_argument("--wayland-test", action="store_true", help="run once through Faugus without Gamescope")
    mode.add_argument("--check", action="store_true", help="check dependencies and the profile")
    mode.add_argument("--install", action="store_true", help="add an independent GNOME launcher")
    mode.add_argument("--install-seamless", action="store_true", help="install the flexible FFR desktop shortcut")
    mode.add_argument("--seamless", action="store_true", help="launch FFR locally or on an existing stream")
    mode.add_argument("--remove", action="store_true", help="remove only this launcher and shortcut")
    mode.add_argument("--report", action="store_true", help="show the latest display diagnostics")
    mode.add_argument("--profile", nargs=3, help=argparse.SUPPRESS)
    mode.add_argument("--scope", nargs=argparse.REMAINDER, help=argparse.SUPPRESS)
    mode.add_argument("--inside", nargs=argparse.REMAINDER, help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.x11_screen_size:
        w, h = x11_operation()
        print(f"{w}x{h}")
        return 0
    if args.x11_set_mode:
        x11_operation(tuple(map(int, args.x11_set_mode.split("x"))))
        return 0
    if args.seamless or args.install_seamless:
        if args.native:
            parser.error("Seamless keeps the private display stable")
        cmd = plan(require_wayland=True)
        if args.seamless:
            return launch(cmd, False, fit_test=True, flex=True, seamless=True)
        STATE.mkdir(mode=0o700, parents=True, exist_ok=True)
        with (STATE / "lock").open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise ValueError("Close the running Fit launcher before installing Seamless") from None
            if driver():
                raise ValueError("Close FFR before installing Seamless")
            install(False, seamless=True)
        show_status()
        return 0
    if args.fit_test or args.adaptive_test or args.flex_test or args.hybrid_test:
        if args.native:
            parser.error("The new tests use their own display policy")
        return launch(plan(), False, fit_test=True, adaptive=args.adaptive_test or args.hybrid_test,
                      flex=args.flex_test or args.hybrid_test)
    if args.wayland_test:
        if args.native:
            parser.error("--native is a Gamescope option")
        return wayland_test()
    if args.profile:
        profile(*args.profile)
    elif args.scope is not None:
        if len(args.scope) < 2:
            parser.error("Missing Gamescope or game command")
        scope(args.scope[0], args.scope[1:])
    elif args.inside is not None:
        if not args.inside:
            parser.error("Missing game command")
        inside(args.inside)
    elif args.remove:
        owned()
        APP.unlink(missing_ok=True)
        BIN.unlink(missing_ok=True)
        print("Removed the FFR Fit launcher. Local log retained.")
    elif args.report:
        log = STATE / "latest.log"
        if log.is_file():
            print(log.read_text(), end="")
        show_status()
    else:
        cmd = plan()
        if args.native:
            require("xprop")
            require("xrandr")
            if not monitor_reader()():
                raise ValueError("Cannot read GNOME outputs. Retry after the desktop settles.")
        if args.check or args.install:
            print("FFR fit: Faugus profile found. Gamescope options available.")
            if args.install:
                install(args.native)
                show_status()
        else:
            return launch(cmd, args.native)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, subprocess.TimeoutExpired) as exc:
        sys.exit(f"FFR fit: {exc}")
