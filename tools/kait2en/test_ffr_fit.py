"""Exercise the real launcher with isolated Faugus and Gamescope stand-ins."""

import json
import os
import runpy
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).with_name("ffr-fit.py").resolve()


class FitTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="ffr fit ")
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.data = self.home / ".local/share"
        self.app = self.data / "applications/punktfunk-ffr-fit.desktop"
        self.bin = self.home / ".local/bin/punktfunk-ffr-fit"
        self.db = self.data / "faugus-launcher/games.json"
        self.db.parent.mkdir(parents=True)
        self.profile = {"gameid": "final-fantasy-resonance",
                        "path": "/games/FINAL FANTASY RESONANCE/FFRS.exe",
                        "wayland": True, "launch_arguments": "/home/test/.local/bin/artitux"}
        self.db.write_text(json.dumps([self.profile]))
        self.env = dict(HOME=str(self.home), PATH=f"{self.home}:/usr/bin:/bin",
                        WAYLAND_DISPLAY="wayland-0", DISPLAY=":0", PROTON_ENABLE_WAYLAND="1")
        self.stub("gamescope", """
import sys, os, json
from pathlib import Path
if '--help' in sys.argv:
    print('--backend --scaler --fullscreen --expose-wayland')
    print('    wayland => use Wayland backend')
    sys.exit()
Path.home().joinpath('outer').write_text(json.dumps(sys.argv[1:sys.argv.index('--')]))
if 'BROKEN' not in os.environ:
    os.environ.pop("WAYLAND_DISPLAY", None)
    os.environ["DISPLAY"] = ":3"
    os.environ["GAMESCOPE_WAYLAND_DISPLAY"] = "gamescope-0"
args = sys.argv[sys.argv.index('--')+1:]
os.execv(args[0],args)
""")
        self.stub("faugus-launcher", """
import os, json, sys
from pathlib import Path
Path.home().joinpath('inner').write_text(json.dumps(
    [sys.argv[1:], os.environ['DISPLAY'], os.environ.get('PROTON_ENABLE_WAYLAND')]))
print('unrelated-launcher-data')
sys.exit(int(os.getenv('EXIT', '0')))
""")

    def stub(self, name, source):
        path = self.home / name
        path.write_text("#!/usr/bin/python3\n" + source)
        path.chmod(0o700)

    def call(self, *args, script=SCRIPT, code=0):
        result = subprocess.run([sys.executable, str(script), *args], env=self.env,
                                capture_output=True, text=True, timeout=14)
        self.assertEqual(result.returncode, code, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def test_install_and_start(self):
        saved = self.db.read_bytes()
        self.call("--check")
        self.assertFalse(self.app.exists())
        self.call("--install")
        self.call("--install")
        self.assertIn(f'Exec="{self.bin}"', self.app.read_text())
        if shutil.which("desktop-file-validate"):
            subprocess.run(["desktop-file-validate", self.app], check=True)
        self.call(script=self.bin)
        outer = json.loads((self.home / "outer").read_text())
        self.assertEqual(outer, ["--backend", "sdl", "-f", "-w", "1920", "-h", "1080",
                                 "-S", "fit", "-F", "linear"])
        self.assertEqual(json.loads((self.home / "inner").read_text()),
                         [["--game", self.profile["gameid"]], ":3", None])
        self.assertNotIn("unrelated-launcher-data", self.call("--report"))
        self.call("--remove", script=self.bin)
        self.assertFalse(self.app.exists())
        self.assertFalse(self.bin.exists())
        self.assertEqual(saved, self.db.read_bytes())

    def test_seamless_install_and_launch(self):
        self.mock_gnome()
        self.stub("xrandr", """
import os
assert os.environ["DISPLAY"] == ":3"
print("Screen 0: minimum 1 x 1, current 2560 x 1440, maximum 8192 x 8192")
""")
        self.stub("xprop", "raise SystemExit('Unexpected mode write')")
        self.stub("punktfunk-host", "raise SystemExit('Host control is not required')")
        original = self.db.read_bytes()
        self.call("--install")
        self.call("--install-seamless")
        self.call("--install-seamless")
        self.assertIn("Name=FFR (Seamless)", self.app.read_text())
        self.assertIn(f'Exec="{self.bin}" --seamless', self.app.read_text())
        if shutil.which("desktop-file-validate"):
            subprocess.run(["desktop-file-validate", self.app], check=True)
        for local, size in [(False, ["1920", "1080"]), (True, ["2560", "1440"])]:
            if local:
                (self.home / "panel").touch()
            result = self.call("--seamless", script=self.bin)
            self.assertIn("private XWayland initial mode 2560x1440", result)
            self.assertIn("no live display requests", result)
            self.assertNotIn("Connect one phone", result)
            self.assertEqual(json.loads((self.home / "outer").read_text()),
                             ["--backend", "wayland", "-f", "-w", "2560", "-h", "1440",
                              "-W", size[0], "-H", size[1], "-r", "60", "-S", "fit", "-F", "linear"])
        self.call("--remove", script=self.bin)
        self.assertFalse(self.bin.exists())
        self.assertFalse(self.app.exists())
        self.assertEqual(original, self.db.read_bytes())

    def test_seamless_output_selection(self):
        choose = runpy.run_path(str(SCRIPT))["seamless_output"]
        self.assertEqual(choose("Meta-0 1920x1080 @1x"), "1920x1080")
        for layout in ("Meta-0 2560x1440 @1x", "eDP-1 3072x1920 @2x",
                       "Meta-0 1920x1080 @2x", "Meta-0 1920x1080 @1x, DP-1 1920x1080 @1x", ""):
            self.assertEqual(choose(layout), "2560x1440")

    def test_seamless_requires_native_backend(self):
        self.stub("gamescope", "print('--backend --scaler --fullscreen')")
        self.assertIn("native Gamescope Wayland backend", self.call("--install-seamless", code=1))
        self.assertFalse(self.app.exists())

    def test_seamless_install_respects_lock(self):
        import fcntl
        root = self.home / ".local/state/punktfunk-kait2en/ffr-fit"
        root.mkdir(parents=True)
        with (root / "lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertIn("Close the running Fit launcher", self.call("--install-seamless", code=1))
        self.assertFalse(self.app.exists())

    def test_physical_and_virtual(self):
        outputs = runpy.run_path(str(SCRIPT))["active_outputs"]
        retina = ("eDP-1", "APP", "Color LCD", "private")
        phone = ("Meta-0", "Meta", "", "")
        monitors = [(spec, [("m", w, h, 60., 1., [], {"is-current": True})], {})
                    for spec, w, h in [(retina, 3072, 1920), (phone, 1920, 1080)]]
        self.assertEqual(outputs(monitors, [(0, 0, 1., 0, True, [phone], {})]),
                         "Meta-0 1920x1080 @1x")
        self.assertEqual(outputs(monitors[:1], [(0, 0, 2., 0, True, [retina], {})]),
                         "eDP-1 3072x1920 @2x")

    def test_mutter_reply(self):
        try:
            from gi.repository import GLib, Gio
        except ImportError:
            self.skipTest("PyGObject unavailable")
        reader = runpy.run_path(str(SCRIPT))["monitor_reader"]
        spec = ("eDP-1", "APP", "LCD", "serial")
        modes = [("id", 3072, 1920, 60., 1., [], {"is-current": GLib.Variant("b", True)})]
        reply = GLib.Variant("(ua((ssss)a(siiddada{sv})a{sv})a(iiduba(ssss)a{sv})a{sv})",
                             (1, [(spec, modes, {})], [(0, 0, 2., 0, True, [spec], {})], {}))
        with patch.object(Gio, "bus_get_sync") as bus:
            bus.return_value.call_sync.return_value = reply
            read = reader()
            self.assertEqual(read(), "eDP-1 3072x1920 @2x")
            bus.return_value.call_sync.side_effect = OSError()
            self.assertEqual(read(), "")

    def test_private_report(self):
        self.call()
        self.assertIn("launcher currently active: no", self.call("--report"))
        self.assertEqual((self.home / ".local/state/punktfunk-kait2en/ffr-fit/latest.log").stat().st_mode & 0o777, 0o600)

    def test_host_faugus(self):
        package = self.home / "faugus"
        package.mkdir()
        (package / "__init__.py").touch()
        (package / "runner.py").write_text("""
import json, os, shlex
from pathlib import Path
UMU_RUN = str(Path.home() / "umu-run")
def load_game_from_json(key):
    return json.loads((Path.home() / ".local/share/faugus-launcher/games.json").read_text())[0]
def build_launch_command(game):
    assert not game["wayland"]
    return shlex.join(["artitux", UMU_RUN, game["path"], "--test-mode"])
class FaugusRun:
    def __init__(self, command, *args, **kwargs):
        self.cmd = shlex.split(command)
    def run(self):
        assert os.environ["WAYLAND_DISPLAY"] == "wayland-0"
        os.execvp(self.cmd[0], self.cmd)
""")
        self.stub("artitux", """
import os, sys
assert os.environ["DISPLAY"] == ":0"
os.environ["ARTITUX_TEST"] = "yes"
os.execv(sys.argv[1], sys.argv[1:])
""")
        self.stub("umu-run", """
import os, sys, json
from pathlib import Path
assert os.environ["ARTITUX_TEST"] == "yes"
assert os.environ["DISPLAY"] == ":3"
assert "WAYLAND_DISPLAY" not in os.environ
assert "PROTON_ENABLE_WAYLAND" not in os.environ
Path.home().joinpath('args').write_text(json.dumps(sys.argv[1:]))
print("ntsync: up and running.")
""")
        original = self.db.read_bytes()
        self.call()
        self.assertEqual(self.db.read_bytes(), original)
        self.assertEqual(json.loads((self.home / "args").read_text()), [self.profile["path"], "--test-mode"])
        self.assertIn("Wine sync initialized", self.call("--report"))
        self.stub("xrandr", "print('Screen 0: minimum 1 x 1, current 2560 x 1440, maximum 8192 x 8192')")
        self.call("--seamless")
        self.assertEqual(self.db.read_bytes(), original)
        self.assertEqual(json.loads((self.home / "args").read_text()), [self.profile["path"], "--test-mode"])

    def test_no_session(self):
        self.env.pop("WAYLAND_DISPLAY")
        self.assertIn("GNOME Wayland", self.call("--install", code=1))

    def test_wrong_wayland_socket(self):
        self.env["BROKEN"] = "1"
        self.call(code=1)
        self.assertFalse((self.home / "inner").exists())
        self.assertIn("isolated XWayland", self.call("--report"))

    def test_no_nesting(self):
        self.env["GAMESCOPE_WAYLAND_DISPLAY"] = "gamescope-0"
        self.assertIn("Already inside", self.call(code=1))

    def test_exit_code(self):
        self.env["EXIT"] = "17"
        self.call(code=17)
        self.assertIn("exit 17", self.call("--report"))

    def test_existing_gamescope(self):
        self.profile["launch_arguments"] = "gamescope -f --"
        self.db.write_text(json.dumps([self.profile]))
        self.assertIn("already launches", self.call(code=1))

    def test_missing_and_ambiguous(self):
        self.db.write_text("[]")
        self.assertIn("No FFRS", self.call(code=1))
        self.db.write_text(json.dumps([self.profile, self.profile]))
        self.assertIn("Multiple", self.call(code=1))

    def test_unrelated_file(self):
        self.app.parent.mkdir(parents=True)
        self.app.write_text("unrelated")
        self.call("--install", code=1)
        self.call("--install-seamless", code=1)
        self.call("--remove", code=1)
        self.assertEqual(self.app.read_text(), "unrelated")

    def test_literal_profile_id(self):
        self.profile["gameid"] = "ffr $(touch flag)"
        self.db.write_text(json.dumps([self.profile]))
        self.call()
        self.assertEqual(json.loads((self.home / "inner").read_text())[0][1], self.profile["gameid"])

    def test_filtered_report(self):
        diagnostics = runpy.run_path(str(SCRIPT))["diagnostics"]
        got = []
        diagnostics(["SECRET=failed to create window", "Traceback (most recent call last):",
                     "ModuleNotFoundError: No module named app", "INFO: Running 'Proton-GE'"], got.append)
        self.assertEqual(got, ["FFR fit: Python traceback", "ModuleNotFoundError: No module named app",
                              "FFR fit: Proton runner reached"])

    def test_prior_lock(self):
        import fcntl
        root = self.home / ".local/state/punktfunk-kait2en/ffr-fit"
        root.mkdir(parents=True)
        with (root / "lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertIn("currently active: yes", self.call("--install"))
            self.assertIn("already running", self.call(code=1))
            self.assertFalse((self.home / "outer").exists())

    def mock_gnome(self):
        self.env["PYTHONPATH"] = str(self.home)
        package = self.home / "gi"
        package.mkdir()
        (package / "__init__.py").touch()
        (package / "repository.py").write_text("""
from pathlib import Path
class Gio:
    class BusType:
        SESSION = 0
    class DBusCallFlags:
        NONE = 0
    @staticmethod
    def bus_get_sync(*args): return Gio()
    def call_sync(self,*args): return self
    def unpack(self):
        panel = (Path.home() / 'panel').exists()
        conn, w, h, scale = ('eDP-1',3072,1920,2.) if panel else ('Meta-0',1920,1080,1.)
        spec = (conn,'a','b','c')
        modes = [('id',w,h,60.,1.,[],{'is-current':True})]
        return (0,[(spec,modes,{})],[(0,0,scale,0,True,[spec],{})],{})
""")

    def test_wayland_test(self):
        self.mock_gnome()
        self.stub("punktfunk-host", "print('sessions  1')")
        self.stub("faugus-launcher", """
import os, sys, time
from pathlib import Path
assert sys.argv[1:] == ['--game', 'final-fantasy-resonance']
assert os.environ['WAYLAND_DISPLAY'] == 'wayland-0'
assert os.environ['PROTON_ENABLE_WAYLAND'] == '1'
assert os.environ['WINE_DISABLE_VULKAN_FULLSCREEN_HACK'] == '1'
assert os.environ['WINEDEBUG'] == '-all,trace+system'
print('PRIVATE_DATA=never-print')
print('ProtonFixes[1234] INFO: Running protonfixes on "GE-Proton11-19", build at 2026')
print('00aa:trace:system:add_modes current 1920x1080 32bits 60Hz, host_modes_count 1, host_modes ABC')
Path.home().joinpath("panel").touch()
print('00aa:trace:system:add_modes current 3072x1920 32bits 60Hz, host_modes_count 1, host_modes DEF')
time.sleep(1.6)
""")
        saved = self.db.read_bytes()
        (self.home / 'gamescope').unlink()
        result = self.call("--wayland-test")
        for item in ("GNOME eDP-1 3072x1920 @2x", "GNOME Meta-0 1920x1080 @1x",
                     "Wine host mode 3072x1920", "Wine host mode 1920x1080", "Runner GE-Proton11-19"):
            self.assertIn(item, result)
        self.assertNotIn("PRIVATE_DATA", result)
        self.assertFalse(self.bin.exists())
        self.assertFalse(self.app.exists())
        self.assertEqual(self.db.read_bytes(), saved)
        self.assertFalse((self.home / "outer").exists())
        log = self.home / ".local/state/punktfunk-kait2en/ffr-fit/wayland.log"
        self.assertNotIn("PRIVATE_DATA", log.read_text())
        self.assertEqual(log.stat().st_mode & 0o777, 0o600)

    def test_display_filter(self):
        f = runpy.run_path(str(SCRIPT))["streaming"]
        panel = "eDP-1 3072x1920 @2x"
        meta = "Meta-1 2560x1440 @1x"
        for layout, count in [(panel, 1), (panel + ", " + meta, 1), (meta, 2),
                              (meta, 0), ("Meta-0 1920x1080 @2x", 1)]:
            with patch.dict(f.__globals__, query=lambda *a: f"sessions  {count}"), \
                    patch("time.monotonic", side_effect=[0, 1, 2, 4]), patch("time.sleep"):
                with self.assertRaises(ValueError):
                    f(lambda: layout, "host", 3)
        with patch.dict(f.__globals__, query=lambda *a: "sessions  1\nmode      2560x1440 @ 60"), patch("time.sleep"):
            self.assertEqual(f(lambda: meta, "host"), meta)

    def test_read_only_override(self):
        f = runpy.run_path(str(SCRIPT))["wine_status"]
        (self.home / "maps").write_text("winewayland.drv")
        for value, expected in [(b"1", "disabled"), (b"0", "enabled"), (b"unrelated", "unknown")]:
            (self.home / "environ").write_bytes(b"private=redacted\0WINE_DISABLE_VULKAN_FULLSCREEN_HACK=" + value + b"\0")
            self.assertEqual(f(self.home), "winewayland.drv, Vulkan fullscreen override " + expected)

    def test_fit_test(self):
        self.mock_gnome()
        self.stub("punktfunk-host", "print('sessions  1')")
        self.stub("xrandr", """
import os
assert os.environ["DISPLAY"] == ":3"
print("Screen 0: minimum 1 x 1, current 1920 x 1080, maximum 8192 x 8192")
""")
        # Even if Gamescope exposes its Wayland socket, Wine uses its private X server.
        game = self.home / "gamescope"
        game.write_text(game.read_text().replace(
            'os.environ.pop("WAYLAND_DISPLAY", None)',
            'os.environ["WAYLAND_DISPLAY"] = "gamescope-0"'))
        self.stub("faugus-launcher", """
import os, sys, time
from pathlib import Path
assert sys.argv[1:] == ['--game', 'final-fantasy-resonance']
assert os.environ['DISPLAY'] == ':3'
assert 'WAYLAND_DISPLAY' not in os.environ
assert 'PROTON_ENABLE_WAYLAND' not in os.environ
assert os.environ['WINEDEBUG'] == '-all,trace+loaddll'
print('PRIVATE_DATA=never-print')
print('0024:trace:loaddll:build_module Loaded winex11.drv')
Path.home().joinpath("panel").touch()
time.sleep(1.7)
""")
        saved = self.db.read_bytes()
        result = self.call("--fit-test")
        self.assertIn("inner display 1920x1080", result)
        self.assertIn("GNOME eDP-1 3072x1920 @2x", result)
        self.assertIn("Wine loaded winex11.drv", result)
        self.assertNotIn("PRIVATE_DATA", result)
        self.assertFalse(self.app.exists())
        self.assertFalse(self.bin.exists())
        self.assertEqual(saved, self.db.read_bytes())
        self.assertEqual(json.loads((self.home / "outer").read_text()),
                         ["--backend", "wayland", "-f", "-w", "1920", "-h", "1080",
                          "-W", "1920", "-H", "1080", "-r", "60", "-S", "fit", "-F", "linear"])
        self.assertIn("private XWayland initial mode 1920x1080", result)

    def test_fit_1440(self):
        self.mock_gnome()
        fixture = self.home / "gi/repository.py"
        fixture.write_text(fixture.read_text().replace("1920,1080,1.", "2560,1440,1."))
        self.stub("punktfunk-host", "print('sessions  1')")
        self.stub("xprop", """
import os, sys
from pathlib import Path
assert os.environ["DISPLAY"] == ":3"
if "-set" in sys.argv:
    assert sys.argv[-1] == "0, 2560, 1440, 1"
    Path.home().joinpath("mode-requested").touch()
else:
    print("GAMESCOPE_XWAYLAND_SERVER_ID(CARDINAL) = 0")
""")
        self.stub("xrandr", """
import os
from pathlib import Path
assert os.environ["DISPLAY"] == ":3"
size = "2560 x 1440" if Path.home().joinpath("mode-requested").exists() else "1280 x 720"
print("Screen 0: minimum 1 x 1, current " + size + ", maximum 8192 x 8192")
""")
        result = self.call("--fit-test")
        self.assertIn("GNOME Meta-0 2560x1440 @1x", result)
        self.assertEqual(json.loads((self.home / "outer").read_text())[3:13],
                         ["-w", "2560", "-h", "1440", "-W", "2560", "-H", "1440", "-r", "60"])
        self.assertIn("private XWayland initial mode 1280x720", result)
        self.assertIn("private XWayland mode before game 2560x1440", result)

    def test_fit_sdl_fallback(self):
        self.mock_gnome()
        self.stub("punktfunk-host", "print('sessions  1')")
        game = self.home / "gamescope"
        game.write_text(game.read_text().replace("    print('    wayland => use Wayland backend')", ""))
        self.stub("xrandr", "raise SystemExit(1)")
        result = self.call("--fit-test")
        self.assertIn("Gamescope sdl backend", result)
        self.assertIn("private XWayland mode unverified", result)
        self.assertEqual(json.loads((self.home / "outer").read_text())[:2], ["--backend", "sdl"])

    def test_nested_mode_observation(self):
        func = runpy.run_path(str(SCRIPT))["monitor_game_mode"]
        class Game:
            def __init__(self):
                self.done = False
            def poll(self):
                return 0 if self.done else None
            def wait(self, timeout):
                self.done = True
                raise subprocess.TimeoutExpired("game", timeout)
        messages = []
        with patch.dict(func.__globals__, current_game_mode=lambda: (1280, 720), stage=messages.append):
            func(Game(), (1920, 1080))
        self.assertEqual(messages, ["private XWayland mode changed 1280x720"])

    def test_adaptive_targets(self):
        target = runpy.run_path(str(SCRIPT))["adaptive_target"]
        self.assertEqual(target("eDP-1 3072x1920 @2x", 0), (2560, 1440))
        self.assertEqual(target("Meta-0 1920x1080 @1x", 1), (1920, 1080))
        self.assertEqual(target("Meta-1 2560x1440 @1x", 1), (2560, 1440))
        for layout, count in [
            ("eDP-1 3072x1920 @2x", 1),
            ("eDP-1 3072x1920 @1x", 0),
            ("Meta-0 1920x1080 @1x", 0),
            ("Meta-0 1920x1080 @1x", 2),
            ("Meta-0 1920x1080 @2x", 1),
            ("eDP-1 3072x1920 @2x, DP-1 1920x1080 @1x", 0),
            ("", 0),
        ]:
            self.assertIsNone(target(layout, count))

    def test_flex_1080_output_1440_game(self):
        self.mock_gnome()
        self.stub("punktfunk-host", "print('sessions  1')")
        self.stub("xrandr", """
from pathlib import Path
import os
assert os.environ["DISPLAY"] == ":3"
size = "1920 x 1080" if (Path.home() / "panel").exists() else "2560 x 1440"
print("Screen 0: minimum 1 x 1, current " + size + ", maximum 8192 x 8192")
""")
        self.stub("xprop", "raise SystemExit('Unexpected mode write')")
        self.stub("faugus-launcher", """
from pathlib import Path
import os, time
assert os.environ["DISPLAY"] == ":3"
assert "PROTON_ENABLE_WAYLAND" not in os.environ
assert os.environ["WINEDEBUG"] == "-all,trace+loaddll,trace+system"
Path.home().joinpath("panel").touch()
time.sleep(2.3)
""")
        saved = self.db.read_bytes()
        result = self.call("--flex-test")
        self.assertIn("private XWayland initial mode 2560x1440", result)
        self.assertIn("private XWayland mode changed 1920x1080", result)
        self.assertIn("flexible mode: leave resolution changes to the game", result)
        self.assertNotIn("adaptive private display", result)
        self.assertEqual(json.loads((self.home / "outer").read_text()),
                         ["--backend", "wayland", "-f", "-w", "2560", "-h", "1440",
                          "-W", "1920", "-H", "1080", "-r", "60", "-S", "fit", "-F", "linear"])
        self.assertEqual(saved, self.db.read_bytes())
        self.assertFalse(self.app.exists())

    def test_hybrid_waits_for_local_handoff(self):
        f = runpy.run_path(str(SCRIPT))["hybrid_mode"]
        from unittest.mock import Mock
        remote = "Meta-0 1920x1080 @1x"
        local = "eDP-1 3072x1920 @2x"
        layouts = [remote, remote, remote, local, local, remote, remote,
                   local, local, local]
        game = Mock()
        game.poll.side_effect = [None] * len(layouts) + [0]
        current = Mock(side_effect=[(2560, 1440), (2560, 1440), (1920, 1080)])
        setter = Mock(return_value=True)
        messages = []
        with patch.dict(f.__globals__, monitor_reader=lambda: Mock(side_effect=layouts),
                        query=Mock(side_effect=["sessions  1"] * 3 + ["sessions  0"] * 2
                                               + ["sessions  1"] * 2 + ["sessions  0"] * 3),
                        current_game_mode=current, set_mode=setter, stage=messages.append):
            f(game, (2560, 1440))
        self.assertEqual([call.args[0] for call in setter.call_args_list], [(1920, 1080), (2560, 1440)])
        self.assertEqual(messages, ["hybrid private display 2560x1440 confirmed",
                                    "hybrid private display 1920x1080 confirmed",
                                    "hybrid private display 2560x1440 confirmed"])

    def test_hybrid_ignores_unsettled_states(self):
        f = runpy.run_path(str(SCRIPT))["hybrid_mode"]
        from unittest.mock import Mock
        local = "eDP-1 3072x1920 @2x"
        remote = "Meta-0 1920x1080 @1x"
        layouts = [local, local, local + ", " + remote, remote, remote, local, local]
        game = Mock()
        game.poll.side_effect = [None] * len(layouts) + [0]
        setter = Mock(return_value=True)
        messages = []
        with patch.dict(f.__globals__, monitor_reader=lambda: Mock(side_effect=layouts),
                        query=Mock(side_effect=["sessions  1"] * 3 + ["sessions  1"] * 2 + ["sessions  0"] * 2),
                        current_game_mode=lambda: (1920, 1080), set_mode=setter, stage=messages.append):
            f(game, (2560, 1440))
        setter.assert_called_once_with((2560, 1440))
        self.assertEqual(messages, ["hybrid private display 2560x1440 confirmed"])

    def test_hybrid_launch_preserves_first_stream(self):
        self.mock_gnome()
        self.stub("punktfunk-host", "print('sessions  1')")
        self.stub("xrandr", "print('Screen 0: minimum 1 x 1, current 2560 x 1440, maximum 8192 x 8192')")
        self.stub("xprop", "raise SystemExit('Unexpected mode write')")
        self.stub("faugus-launcher", "import time; time.sleep(2.5)")
        result = self.call("--hybrid-test")
        self.assertIn("private XWayland initial mode 2560x1440", result)
        self.assertIn("hybrid mode: preserve the initial 1440p mode until the first local handoff", result)
        self.assertNotIn("hybrid private display", result)
        self.assertEqual(json.loads((self.home / "outer").read_text()),
                         ["--backend", "wayland", "-f", "-w", "2560", "-h", "1440",
                          "-W", "1920", "-H", "1080", "-r", "60", "-S", "fit", "-F", "linear"])

    def test_adaptive_handoff(self):
        self.mock_gnome()
        self.stub("punktfunk-host", """
from pathlib import Path
print("sessions ", 0 if (Path.home() / "panel").exists() else 1)
""")
        self.stub("xprop", """
import os, sys
from pathlib import Path
assert os.environ["DISPLAY"] == ":3"
assert os.environ["PF_FFR_PRIVATE_X"] == ":3"
if "-set" not in sys.argv:
    print("GAMESCOPE_XWAYLAND_SERVER_ID(CARDINAL) = 0")
else:
    with (Path.home() / "modes").open("a") as log:
        print(sys.argv[-1], file=log)
""")
        self.stub("xrandr", """
from pathlib import Path
log = Path.home() / "modes"
mode = log.read_text().splitlines()[-1].split(", ") if log.exists() else ["0","1920","1080","1"]
print(f"Screen 0: minimum 1 x 1, current {mode[1]} x {mode[2]}, maximum 8192 x 8192")
""")
        self.stub("faugus-launcher", """
from pathlib import Path
import time
panel, modes = (Path.home() / name for name in ("panel", "modes"))
panel.touch()
for i in range(160):
    if modes.exists():
        steps = len(modes.read_text().splitlines())
        if steps == 1:
            panel.unlink(missing_ok=True)
        elif steps == 2:
            panel.touch()
        elif steps >= 3:
            time.sleep(.4)
            break
    time.sleep(.05)
""")
        saved = self.db.read_bytes()
        result = self.call("--adaptive-test")
        self.assertIn("adaptive display tracking started", result)
        self.assertEqual((self.home / "modes").read_text().splitlines(),
                         ["0, 2560, 1440, 1", "0, 1920, 1080, 1", "0, 2560, 1440, 1"])
        self.assertEqual(result.count("adaptive private display 2560x1440 confirmed"), 2)
        self.assertIn("adaptive private display 1920x1080 confirmed", result)
        self.assertEqual(saved, self.db.read_bytes())
        self.assertFalse(self.app.exists())

    def test_adaptive_failure_keeps_game(self):
        func = runpy.run_path(str(SCRIPT))["adaptive_mode"]
        from unittest.mock import Mock
        game = Mock()
        game.poll.return_value = None
        setter = Mock(return_value=False)
        messages = []
        with patch.dict(func.__globals__, query=lambda *a: "sessions  0",
                        monitor_reader=lambda: lambda: "eDP-1 3072x1920 @2x",
                        set_mode=setter, stage=messages.append):
            func(game, (1920, 1080))
        setter.assert_called_once_with((2560, 1440))
        game.terminate.assert_not_called()
        self.assertIn("further switching stopped, game left running", messages)

    def test_x11_query_fallback(self):
        f = runpy.run_path(str(SCRIPT))
        calls = []
        def missing_tools(*args):
            calls.append(args)
            if args[0] in ("xrandr", "xprop"):
                raise FileNotFoundError()
            return "2560x1440" if args[-1] == "--x11-screen-size" else ""
        with patch.dict(f["set_mode"].__globals__, query=missing_tools), patch("time.sleep"):
            self.assertTrue(f["set_mode"]((2560, 1440)))
        self.assertEqual(calls[1][-2:], ("--x11-set-mode", "2560x1440"))
        self.assertEqual(calls[-1][-1], "--x11-screen-size")

    def test_game_process(self):
        f = runpy.run_path(str(SCRIPT))["game_process"]
        comm = self.home / "comm"
        command = self.home / "cmdline"
        comm.write_text("GameThread")
        command.write_bytes(b"wine64\0Z:\\games\\FFRS-Win64-Shipping.exe\0")
        self.assertTrue(f(self.home))
        command.write_bytes(b"wine64\0Z:\\games\\other.exe\0")
        self.assertFalse(f(self.home))
        comm.write_text("FFRS-Win64-Shi")
        self.assertTrue(f(self.home))

    def test_reject_combined_modes(self):
        self.call("--wayland-test", "--native", code=2)
        self.call("--fit-test", "--native", code=2)

    def test_native_handoff(self):
        self.mock_gnome()
        self.stub("xprop", """
import sys, os
from pathlib import Path
assert os.environ["DISPLAY"] == ":3"
if '-set' not in sys.argv:
    print("GAMESCOPE_XWAYLAND_SERVER_ID(CARDINAL) = 0")
else:
    with (Path.home() / 'modes').open('a') as log:
        print(sys.argv[-1], file=log)
""")
        self.stub("xrandr", """
from pathlib import Path
mode = (Path.home() / 'modes').read_text().splitlines()[-1].split(', ')
print(f'Screen 0: minimum 1 x 1, current {mode[1]} x {mode[2]}, maximum 8192 x 8192')
""")
        self.stub("faugus-launcher", """
from pathlib import Path
import time
p = Path.home() / 'panel'
p.touch()
for i in range(100):
    log = Path.home() / 'modes'
    if log.exists():
        p.unlink(missing_ok=True)
        if len(log.read_text().splitlines()) == 2:
            time.sleep(.45)
            break
    time.sleep(.08)
""")
        self.call("--install", "--native")
        self.assertIn('" --native', self.app.read_text())
        self.call("--native", script=self.bin)
        self.assertEqual((self.home / "modes").read_text().splitlines(),
                         ["0, 3072, 1920, 1", "0, 1920, 1080, 1"])
        report = self.call("--report")
        self.assertIn("3072x1920 confirmed", report)
        self.assertIn("1920x1080 confirmed", report)

    def test_protect_outer_display(self):
        func = runpy.run_path(str(SCRIPT))["set_mode"]
        calls = []
        with patch.dict(func.__globals__, query=lambda *a: calls.append(a) or "no such atom"):
            with self.assertRaises(ValueError):
                func((3072, 1920))
        self.assertEqual(calls, [("xprop", "-root", "GAMESCOPE_XWAYLAND_SERVER_ID")])

    def test_ignore_dock(self):
        target = runpy.run_path(str(SCRIPT))["target_mode"]
        for layout in ("", "eDP-1 3072x1920 @2x, DP-1 1920x1080 @1x", "Meta-0 800x600 @1x"):
            self.assertIsNone(target(layout))

    def test_old_gamescope(self):
        self.stub("gamescope", "print('--backend --fullscreen')")
        self.assertIn("--scaler", self.call("--install", code=1))
        self.assertFalse(self.app.exists())


if __name__ == "__main__":
    unittest.main()
