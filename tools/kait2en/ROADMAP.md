# KaiT2en Punktfunk development

Checkpoint: 2026-12-24. Target: Fedora 45, GNOME Wayland on the T2 Intel
MacBook Pro, Radeon Navi14 and Intel graphics, two Android clients.

## Workstreams

| ID | Scope | State |
| --- | --- | --- |
| PF-01 | Native Mutter Only screen, physical display power and recovery | Working undocked; docked single-client recovery logged on build 10, full docked regression pending |
| PF-02 | Multiple clients, either disconnect order, no physical wake while a client remains | User-validated undocked |
| PF-03 | Per-device and resolution scale, restore local HiDPI | 1x phone virtual displays and 2x 3072×1920 physical layout validated |
| PF-04 | Release retained GNOME RemoteDesktop input session after final stream | Build 10 opt-in: single-client EIS stop and indicator clearance confirmed; multi-client/reconnect checks pending |
| PF-04b | Virtual microphone lifecycle and local audio default restoration | Build 11: available local source restored in a single-client hardware test; missing-source fallback and multi-client regression pending |
| PF-05 | Encoder capability and GPU selection; Intel VAAPI HEVC stability | Build 17: Intel-first happy path hardware-validated; AMD native H.26x verified, physical failover untested; persistent activation confirmed; true HDR/4:4:4 not negotiated |
| PF-06 | Apple T2 Sidecar H.264/HEVC integration | B15 fixed QP floors 38–40 passed 600 pictures per codec at 1080p. B16 tests sustained output with queued keyframe requests. The intermittent USB detach remains open. |
| PF-07 | PyroWave tuning and reliability | Open: functional baseline, tuning and measurement pending |
| PF-08 | Fedora RPM packaging, update and rollback | Experimental CI artifacts and rollback available; final validation and distribution pending |

Native streaming and Internet connectivity work in the user's tests.
The FFR seamless launcher is a separate opt-in compatibility layer, not
a replacement for the host development plan.

## Known-good baseline

- Build 9: `c1f71760b6cb23396483073374fc243f61a33cda`.
- FFR stable flexible launcher: `bf4dbda20fc23b90882cd9ed4b287ddc1a100fb0`.
  Keep a fixed 2560×1440 private XWayland display, independent of the
  physical or streamed output. The game controls its render resolution.
  The user validated 1080p, 1440p and lower stream resolutions,
  both in-game resolution directions and repeated reconnects.
- Preserve the original signed RPMs and build 9 rollback. Do not
  change Faugus, Artitux, the Wine prefix or the display recovery code
  while validating PF-04.

## PF-04 acceptance

The opt-in host environment flag is
`PUNKTFUNK_MUTTER_CLOSE_IDLE_EIS=1`. The direct Mutter input injector
is closed only after the live-session registry remains empty for two
seconds. It opens lazily on the next live input. The EIS worker
releases held input, drains its Mutter axis calls and stops its own
RemoteDesktop session; it never closes another application's session.
The default host-lifetime injector policy stays in place without the
flag. Pinned gamescope and other compositor backends do not use it.

After a successful CI build, enable the flag with a user service
drop-in, restart the host with no sessions and verify:

1. Connect one phone and move the pointer/type; wait without input
   and confirm remote input still works.
2. Connect the second phone. Quit either one, then confirm the survivor
   can still control its desktop and the host screens remain dark.
3. Quit the last phone. Confirm local display recovery, no stuck
   inputs, and the GNOME remote-control indicator clears. Check the
   host log for the idle-close and session-stop messages.
4. Reconnect; confirm pointer, keyboard and scrolling work. Repeat
   both disconnect orders and try an abrupt loss of the connection.
5. Confirm local input and any unrelated GNOME screen sharing continue.

Remove the drop-in and restart to restore the previous idle policy.
A build with the flag off still explicitly stops its own Mutter
session on normal injector teardown.

## PF-04b: audio device restoration

Build 10 logs show `virtual mic ready (host-lifetime)` at startup.
The docked test received no remote mic frames. On final quit the host
restored a configured Bluetooth source, but GNOME still selected the
Punktfunk microphone. Capture both the configured and effective defaults
and available sources before and after streaming with a known local mic.
The next docked test restored the Mac DSP source and speaker after final
quit; the virtual mic was suspended. This isolates the missing-device fallback.

The opt-in `PUNKTFUNK_RESTORE_LOCAL_MIC=1` restore selects the saved
source if present, then the last local effective source if present,
then the highest-priority available non-Punktfunk source. It leaves
an intervening user selection alone. This can replace a missing or
unset configured preference with an explicit local source. If no local
source is available the previous preference is retained. The shared mic
endpoint stays registered for applications that bind it once.

Build 11 (`852a56338cc17832117a8ed2a9a075ae75bfcb6e`), CI run 50790800205:
794 display, 24 injector and 14 audio tests passed (14 display tests
ignored). Six Fedora 45 RPMs uploaded. Upgrade via
`tools/kait2en/upgrade-build11.sh`; keep the build 10 artifact for rollback.

The flag-off baseline was observed on build 10. Verify flag on with an available local mic,
missing Bluetooth source, two clients and both departure orders. Confirm
remote mic audio works and local capture resumes. Remove the flag to
restore the original policy.

Acceptance: the previous available local mic returns after final quit;
if it disappears, a real available source wins instead of the remote mic.
Preserve unrelated audio device changes and remaining remote sessions.
Retain the intentional stable mic endpoint until session-local lifetime
has been tested against games that bind a capture device only once.

## Fedora 45 baseline refresh (2026-12-21)

The user's unrestricted Fedora update and KaiT2en reinstall/update were followed by a reboot. Running kernel: 7.3.9-300.fc45.x86_64; fallback kernels 7.3.6 and 7.3.8 retained. KaiT2en checkout: `1cda9f9`; Mesa 26.3.2-2, GNOME/Mutter 51.2, Intel media driver 26.3.5, PipeWire 1.6.12, WirePlumber 0.5.19, Gamescope 3.16.31, Faugus 2.6.6. Build 11 RPMs remain installed and the host is active with zero sessions. The remote mic is suspended and a local USB mic is selected. Both GPU drivers are bound; the Intel render node resolves via PCI 00:02.0 and AMD via 03:00.0. The rebuilt KaiT2en AMD/i915/wireless modules, Apple T2 bridge and T2 Sidecar modules resolve to matching 7.3.9 vermagic. Sidecar `/dev/video7` and separate T2 HEVC `/dev/video0` enumerate; actual encoding is not yet validated. NetworkManager is now 1.58.1-4.fc45 and the custom `kai_*`/`rsdb_*` parameters did not appear in the post-upgrade inventory. Treat hotspot porting as a separate workstream, with parameter absence requiring confirmation against the loaded module. Perform display/audio/input/FFR regression before changing encoder selection.

Before the platform refresh, the user confirmed the Mac DSP mic became the default again after disconnect, with the remote mic remaining suspended, and Mutter EIS stopped. No post-refresh streaming behavior has been verified yet.

## PF-05 initial hardware evidence (2026-12-21)

The user reported the post-refresh regression worked. Build 11 logs show three H.264 1600x900@60 native sessions, repeated local microphone restore and idle Mutter RemoteDesktop stop. The Intel iHD VAAPI probe exposes H.264/HEVC encode (including Main10 HEVC), while the AMD stock Mesa radeonsi VAAPI probe exposes no encode entrypoints. Restore RPM Fusion's codec-enabled VAAPI driver alongside Fedora Mesa, then retest both GPU render nodes and run bounded codec smoke tests before changing resolver policy. Encoder enumeration alone does not establish health. The Apple `apple-ave` V4L2 device exposes HEVC with NV12/NM12/P010 inputs, while `t2-sidecar` exposes H.264/HEVC with NV12 input and VBR-only control. Both enumerate as memory-to-memory multiplanar encoders; keep the Apple AVE and Sidecar paths distinct and do not assume operational encoding from enumeration.

## PF-05 hardware smoke results (2026-12-21)

RPM Fusion mesa-va-drivers-freeworld 26.3.2-1.fc45 (x86_64 and i686)
installed alongside Fedora Mesa. AMD radeonsi now lists H.264 and HEVC
EncSlice (including Main10). Both GPU nodes passed 60-frame FFmpeg
1920x1080@60 NV12 10 Mbit/s tests: Intel H.264 4.03x, HEVC 1.81x,
AMD H.264 3.95x, HEVC 5.17x. Intel HEVC reported guessed driver feature
and block size defaults but completed all frames. These are isolated
encoder smoke results, not end-to-end stream performance or proof of
Punktfunk's native HEVC path.

PF-05 first code checkpoint: resolve live PCI render-node symlinks to
their DRM node, retain a missing explicit pin rather than falling back,
keep native VAAPI session resets on their original node, and log node,
vendor and low-power entrypoint. New Linux-only CLI runs the actual
native encoder with synthetic packed RGB and collects 60 nonempty AUs,
including an initial keyframe. Run each separately with an external
timeout, no active streams:
`timeout --kill-after=3s 20s punktfunk-host vaapi-selftest NODE h264|hevc|hevc10`
(use one profile per invocation). Does not start the host or alter its
settings. This is a diagnostic, not a runtime failover policy. Preserve
H.264, all capture policy and the existing automatic GPU choice until
native results and streaming regression are available.

## PF-05 Build 12 native result (2026-12-21)

Build 12 (7a4ee97f27cea94e7e3e5c18c579aa43a9980d36, CI run
50840737247) installed successfully; all five installed RPMs match,
the service is ready, and the Build 11 and original signed rollback
RPMs were verified. Native packed-RGB selftest at 1920x1080@60,
10 Mbit/s, 60 AUs: AMD H.264 685.49 ms, HEVC 530.95 ms,
HEVC Main10 557.42 ms; Intel H.264 489.50 ms (EncSliceLP).
Intel HEVC Main and Main10 both opened EncSlice at preset 7 and
failed collecting frame zero with vaMapBuffer(coded) internal
encoding error (24), after about 6.5–7 s, not a timeout. Node
canonicalization and driver/vendor selection are verified.
FFmpeg's previous NV12 tests passed on both devices; these do
not prove native HEVC works. AMD 10-bit output needs client
decode and live-stream regression, as do both AMD 8-bit codecs.
No claim of an Intel hardware or driver defect in isolation.

Next diagnostic: explicitly opt in to the Intel full HEVC preset
override (PUNKTFUNK_VAAPI_INTEL_HEVC_PRESET=default or a level
within the driver-reported range, e.g. 1). Unset preserves preset
7. Both codecs, AMD and Intel H.264 are otherwise unchanged.
Run only isolated selftests initially; compare the default and
explicit level 1 against Build 12. If they also fail, investigate
input conversion and native HEVC parameter buffers versus FFmpeg,
rather than repeatedly trying live Intel HEVC sessions. Keep
automatic routing unchanged until AMD live-stream validity is
established, then design codec-aware policy at the selection
boundary with matching capture and advertised capabilities.

## PF-05 Build 12 live streaming and Build 13 CI checkpoint (2026-12-21)

Current installed baseline is Build 12, not Build 13. Six sequential
Android 0.50.0-ci56370 test sessions completed and tore down their
Mutter virtual displays. Native 8-bit AMD VAAPI was selected on
PCI 03:00.0 (renderD129 at test time) for both H.264 and HEVC, with
1920x1080@60 and 2560x1440@60 modes requested at 20 Mbit/s.
First-packet bringup was 873 ms and 392 ms at 1080p, 416 ms and
497 ms at 1440p (H.264 then HEVC). Both 1440p streams escalated
pipelined encoder retrieval when cadence could not be maintained.
1080p HEVC showed 0.04–0.08% mean loss across its reporting windows;
the 1080p H.264 main window showed 0.75%. These are host log
observations, not measured end-to-end client display latency or
visual-quality confirmation. Live Main10 remains unverified.

PyroWave completed two further sessions (1440p60, 1080p60), both
capped to 60 Mbit/s despite a 20 Mbit/s client request. Mean loss
was 3.04% and 2.38%, respectively, with unrecovered frames and
UDP send-offload fallback; retain this for PF-07, not as proof
of an encoder defect. Repeated final-session idle EIS cleanup
and local microphone restoration were logged. Keep earlier
multi-client and docked acceptance tests open where not witnessed.

Build 13 commit a9accb0c5fd81a40ba13c2d5751509e2d796a729
(branch fix/mutter-headless-power, Actions run 50847278240) passed
host tests and Fedora RPM build; all six candidate RPMs were uploaded
in artifact 17460215846. It adds only the opt-in Intel full HEVC
preset diagnostic; default behavior remains unchanged. Install
using tools/kait2en/upgrade-build13.sh; verified Build 12 and signed
original rollback RPMs are required before the package transaction.
Run the same helper with --test after installation and with no
active streams. It checks PCI identity, runs AMD and Intel H.264
controls and AMD HEVC/Main10 controls, then compares Intel HEVC/Main10
with unset, default and level 1 presets, each in its own bounded
process. It changes no persistent encoder setting. Upload the
diagnostic results.log. To return to Build 12 use --rollback.
Build 13 is CI-validated only until the user reports installation and
hardware test results.

Project continuity convention: when Ardit asks "Where are we here?",
report this project's current checkpoint, installed build and commit,
all PF-01–PF-08 workstreams, evidence-backed status and the exact next
action. Keep the complete roadmap, including FFR as a separate
compatibility layer, rather than narrowing the project to one game.

## PF-05 Build 13 installed and hardware test result (2026-12-21 18:11 CET)

Build 13 a9accb0 is now the actual installed baseline, all five installed
RPMs match, host/web/scripting are active, native headless flag remains
enabled and the host reported zero sessions. Build 12 rollback and the
original signed rollback RPMs were verified before the transaction.
The startup log advertises H.264 and HEVC (AV1 unavailable); this
advertisement does not prove every GPU/codec pair is operational.

The physical 1920x1080@60 10 Mbit/s native test matrix produced four passes
(60/60 access units, success exit codes):
- AMD H.264 617.11 ms, 97.2 fps equivalent synthetic throughput.
- AMD HEVC Main 490.30 ms, 122.4 fps.
- AMD HEVC Main10 527.59 ms, 113.7 fps.
- Intel H.264 478.42 ms, 125.4 fps.

All six Intel full-entrypoint Main/Main10 HEVC variants failed collecting
frame zero with vaMapBuffer(coded) internal encoding error 24, with
quality Some(7), omitted (default), and Some(1) explicitly verified in
the logs. This rules out preset selection as the sole cause, not the
driver, packed headers, parameters or VPP/ingest. The four true passes
were incorrectly marked FAIL/UNCONFIRMED by the shell summary because
it matched "PF05 PASS" rather than "PF05: PASS"; the underlying logs
and exit codes are authoritative. Helper corrected in 125589e.

Next: keep Build 13 installed. Run tools/kait2en/pf05-vaapi-trace.sh
(619494d) with no active clients. It compares native packed-RGB
selftests (Intel main/main10, default preset) against FFmpeg synthetic
NV12/P010 hardware uploads, CBR, full entrypoint, same render PCI
device, using process-local libva parameter tracing and bounded runs.
Compare actual traces (including driver capability fallback, sequence,
picture, slice, packed headers, surface formats and rate control) before
changing native code. Do not enable known-failing Intel HEVC in runtime
GPU routing; AMD paths remain functional. No hardware/screen recording
or persistent environment change is needed.

User convention: all future local diagnostic collectors should close
and flush their logs, create a single .tar.gz (even on an interrupted
run where practical), and print the upload path. The Build 13 test
helper and trace collector implement this. The existing .tar.xz
attachment was reviewed successfully; no repeat of the preset matrix
is required.

## PF-05 Build 13 native/FFmpeg trace comparison, Build 14 queued (2026-12-21 21:57 CET)

The user's archived synthetic libva trace matrix completed as requested:
Intel iHD 26.3.5, libva 2.24.1, FFmpeg-free 9.0.3, same renderD128,
1920x1080@60, Main/Main10, VAEntrypointEncSlice and 10 Mbit/s CBR.
Both native tests failed at first coded-buffer retrieval after successful
vaRenderPicture, vaEndPicture and vaSyncBuffer. Both FFmpeg tests
encoded three frames successfully (132276 and 132890 encoded bytes).
This proves the device/driver has a working comparable HEVC CBR path,
not that native ingest and parameter buffers are identical.

First-frame trace facts (same differences for Main and Main10):
- Both allocate 1920x1088 encode contexts. Native sequence/SPS signals
  1920x1080 vs FFmpeg 1920x1088 with display crop. Both contain 2040 CTUs.
- Native BRC window 17 ms / HRD 166666 bits / fullness 124998 bits vs
  FFmpeg 1000 ms / 10000000 bits / fullness 7500000.
- Native driver-side GOP budgets 65535 vs FFmpeg 60.
- Other observed differences: packed-header mask 0x5 vs 0xd, AMP 0 vs 1,
  level 123 vs 120, CU QP delta depth 2 vs 0, RC flags and input
  VPP vs direct NV12/P010; no single root cause established yet.

Build 14 source 98c3fd4a94ff632f43c5ba8fb7383cbb4f15c773,
CI run 50897958674 (in progress when recorded). Scope strictly full
Intel HEVC; unset diagnostic preserves earlier behavior. Process-local
PUNKTFUNK_VAAPI_INTEL_HEVC_DIAG variants aligned, long-vbv, gop60
and combined test three independent differences. Build 14 helper
62868e7 verifies successful pinned CI/artifact SHA256 and rollback,
then --test runs four known-working controls and ten Intel HEVC
Main/Main10 variants (baseline plus four diagnostic modes, preset
default). It prints one tar.gz for upload. Do not change automatic
GPU routing, general capture, low-latency default, or FFR. Diagnose
remaining buffer/ingest differences only if these tests fail.
Build 13 remains actually installed until user confirms upgrade.

## PF-05 Build 14 hardware breakthrough (2026-12-21 22:28 CET)

Build 14 98c3fd4 installed successfully; Build 13 and original signed
rollback artifacts verified. Host readiness was zero sessions and all
three services active; native headless opt-in preserved. Build 14
14-case isolated test matrix: 8 passed, 6 failed as negative controls.
AMD native H.264, Main, Main10 and Intel H.264 pass (60 AUs each).
Intel Main and Main10:
- Baseline, long-vbv alone and gop60 alone each failed collecting frame 0,
  same internal encoding error 24 as Build 13.
- Aligned alone: Main 60 AUs / 687.27 ms; Main10 60 AUs / 799.94 ms.
- Combined also passed both, but unnecessary for 1080p: alignment alone
  preserves the original one-frame VBV and 65535 driver GOP budget.

The 16-aligned HEVC sequence/SPS geometry is the decisive factor in this
synthetic 1920x1080 test: 1920x1088 coded surface with crop back to the
requested 1920x1080 instead of the earlier 1080-row coded sequence.
This demonstrates native Intel HEVC encode output, not yet client
bitstream decode quality, edge correctness, real-game cadence, or
runtime reliability. Do not promote alignment globally or change
auto GPU routing until live validation. AMD and H.264 untouched.

Next: tools/kait2en/pf05-b14-intel-live.sh (85dbc5e). The script checks
both codecs with aligned + automatic preset, then applies the tested
preset (7 only if both pass with quality=Some(7), otherwise default)
and temporary runtime-only Intel PCI pin with aligned mode. Existing
GPU preference must be Auto/Intel, since manual AMD would override pin.
Run Android HEVC sessions at 1920x1080, 1600x900 and 2560x1440 @60,
20 Mbps requested; optionally Main10 if client offers it.
Check visual correctness including bottom edge, responsiveness, audio
and local headless restoration, and disconnect all clients. Final
cleanup removes the owned runtime drop-in, restarts the original host
and emits one .tar.gz. Keep Build 14 installed and retain Build 13
rollback. Do not change FFR or permanent GPU/host settings.

## PF-05 Build 14 live validation (2026-12-21)

User provided the archived host journal and Android screenshots for the
three requested resolutions. Build 14 remains installed. Automatic
preset synthetic selftests (aligned, quality Some(7)) passed 60 AUs
on Intel renderD128: Main 343.93 ms (~174.5 fps equivalent), Main10
383.80 ms (~156.3 fps equivalent). These are isolated throughput figures,
not livestream frame rates.

Actual host journal confirms four Intel full-entrypoint Main (8-bit)
native sessions, 1920x1080, 1600x900, 2560x1440 and repeated 1920x1080,
each negotiated 60 fps and used vendor 0x8086, renderD128, aligned
diagnostic, preset 7 and 1-frame VBV. All four link summaries show
zero loss windows/unrecovered packets/gaps and no socket drops over
27, 16, 13 and 17 seconds respectively. Mutter virtual displays were
torn down and local RawMic restored after all four. No ERROR entries;
seven early libei pointer-capability warnings were observed, so retain
PF-04 input reconnect regression checks. The management connection
refused briefly on restart; final readiness and original environment
were restored (RESTORED=yes EXIT=0). No permanent settings changed.

Android overlay (HEVC 8-bit Qualcomm low-latency hardware decoder):

| Resolution | Received fps | Host ms | Decode ms | Display ms | RTT ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1920x1080@60 | 24 | 6.1 | 6.9 | 2.8 | 10.8 |
| 1600x900@60 | 26 | 5.6 | 5.9 | 2.1 | 10.3 |
| 2560x1440@60 | 27 | 11.5 | 6.1 | 2.7 | 9.4 |

User saw no visual corruption; screenshot edges appear clean. Mostly
static desktop snapshots are not proof of sustained 60 fps, shipping
quality under gameplay, live Main10 or end-to-end latency.

## PF-05 Build 15 default alignment correction

Source 362e8d1796ec41a3fda38a1a7333dd20f610d891, CI run 50905771926 (in progress at
recording). Scope: Intel full HEVC EncSlice and guessed HEVC capabilities
(feature or block attribute unsupported), the tested iHD path. Use
existing aligned sequence and SPS crop automatically; Intel low-power,
Intel full drivers with reported capabilities, H.264, AMD, VBV, GOP
and automatic preset policy remain unchanged. Preserve the explicit
diagnostic flags for troubleshooting; unit-test the geometry decision.
Do not change automatic GPU routing yet.

Installer 633704eb15a46c585333f01dade10da8b0d91f9c verifies pinned source, CI run,
RPM artifact SHA256 and Build 14 rollback (artifact 17480233638, digest
40f754af3d1f078028ec6afa5199d93d8534eed7253208c4323039515b15cbc4).
Validator bb72ad3bed3e1a93ae452f2bef61f17452a6642f runs all six default native
encoder cases, checks 60 AUs and actual geometry policy, then starts
live Intel tests only if all pass. Runtime service pins Intel only;
both preset and geometry diagnostic environment variables are unset.
Capture continuous gameplay/motion, check screen edges, input/audio and
recovery. All results and host journal are emitted as one .tar.gz;
restore original service variables. Build 15 is not installed until
user confirms. Keep Build 14 rollback.

## PF-05 Build 15 hardware acceptance (2026-12-22)

Build 15 362e8d1 installed, pinned artifact 17484232693, SHA256
38d8309608b5195c81c06f501d4cd26888bd6bca6a6e8a7273568c54b44f7e81;
Build 14 rollback verified; all services ready. User delivered the
validator archive and additional diagnostics/logs. Six 1920x1080@60
native default cases passed 60 AUs, no diagnostic or preset override:

| GPU | H.264 elapsed | HEVC Main elapsed | HEVC Main10 elapsed |
| --- | ---: | ---: | ---: |
| AMD | 478.05 ms | 435.18 ms | 456.23 ms |
| Intel | 431.49 ms | 299.65 ms | 352.56 ms |

Both Intel HEVC profiles logged exact_size=false and guessed_capabilities=true,
automatic preset 7 and one-frame VBV. AMD Main/Main10 output was much
smaller than Intel on this synthetic striped input, so AU throughput alone
does not compare compression quality or real gameplay performance.

Ten distinct live sessions (deduplicated across exported logs) opened
native Intel VAAPI, including 1080p, 900p and 1440p at 60 fps requested.
Eight Main/8-bit, two Main10/10-bit SDR, all with the default alignment
policy and no error entries. The first 1080p session lasted 109 s and
one subsequent 30 s capture window produced 1780 frames (~59.3 fps);
900p had 1709 frames over ~30 s (~57 fps). These are capture measurements,
not client presentation FPS. Some network loss/recovery occurred,
especially at 1440p (6 loss windows, max 7.46%, 4 unrecovered), and
GSO was disabled adaptively; not evidence of encoder failure.
All ten virtual displays were torn down and local mic restored.
A stale EIS connection reopened at 900p; retain PF-04 regression.
Temporary Intel pin was removed (RESTORED=yes EXIT=0).
The user also attempted HDR10: at 12:45:53 client_wants_hdr=true,
host_wants_10bit=true, gpu_can_10bit=true but capture_supports_hdr=false,
display_hdr=false, session_hdr=false. Both live 10-bit sessions used
BT.709 [1,1,1] SDR, widening BGRx capture. The 12:41 HDR request fell
back to 8-bit with host_wants_10bit=false. True HDR capture and
metadata remain a separate follow-up, not a failure of Main10 encoding.

## PF-05 Phase 2: Intel-first hardware health selection (Build 17)

Opt-in startup policy PUNKTFUNK_KAIT2EN_GPU_HEALTH=1 for the AMD/Intel
two-render-GPU Auto path only. Read-only command
`punktfunk-host gpu-health` reports both candidates. Bounded isolated
native 60-AU probes for H.264, HEVC Main and Main10, no preset or
geometry diagnostic overrides. User decision 2026-12-22: prioritize
Intel whenever it passes H.264, HEVC Main and Main10; probe AMD at
startup only if Intel fails any profile. AMD is eligible only if all
three pass. If neither passes all three retain the ordinary platform
route with an explicit unconfirmed-health warning. The read-only CLI
tests both GPUs for diagnostic use. No timing-based ranking. Manual GPU or
render-node pin and non-Auto encoder, NVIDIA or other inventories are
not overridden. Startup selection is process-local; workers inherit
a derived pin for the healthy Intel-first choice. No live rerouting, no config
writes, no default-enable. Unit-test all 64 profile-health combinations.
This covers native H.26x health, not HDR capture, AV1/PyroWave,
decoder quality, realtime load or hotplug recovery.

Build 17 source 4ab2fb5547cbd2a6aa218edb623e7245a90b4c73, CI run 51051824632.
Installer 5255cb9183086aeebcef659369dfa4bfd9c130e7 upgrades directly from Build 15,
verifying the authenticated artifact, and retains Build 15 rollback.
Validator 89446f75302780e6ec82a00da58ff1945a989fa1 temporarily enables the native Intel-first
policy, verifies the journal decision and one live Auto HEVC session,
restores the original environment and archives all logs in one tar.gz.
Build 15 remains installed until user confirms successful Build 17 upgrade.

## Previous Build 17 validation plan (superseded by hardware acceptance below)

Build 16 (48a904b) was superseded before hardware installation because
the user explicitly requested Intel first, AMD only on Intel failure.
Validate the Build 17 opt-in policy with one live Auto HEVC session
and confirm no AMD probe on a healthy Intel startup. Keep AMD fallback
verified by pure logic tests, Build 15 hardware selftests and optional
read-only GPU health reporting; no forced AMD unless investigating it.
Apple T2 Sidecar is the next separate hardware encoding workstream. Retain PF-04 and PF-04b
docked/multi-client/missing-source regression checks; no default
routing change yet. Track native HDR capture separately.
PF-06 needs a separate probe and integration plan for the Sidecar
device, including its supported formats and failure recovery. Tune
PyroWave only against a stable hardware-encoding baseline. Preserve
separate host, encoder, launcher and RPM checkpoints.

## PF-05 Build 17 hardware acceptance — 2026-12-22

Installed Build 17 4ab2fb5, kernel 7.3.9-300.fc45, all five RPMs and
services ready. CI 51051824632 successful, artifact 17545442003,
SHA256 c12bdb385e91bd0dded00ce3acb581c93e6cbb98334d94285f7fc9780a9dca95.
Archive PF05-B17-INTEL-FIRST-20261222-132458-NGoeRU.tar.gz:
Intel H.264 60 AUs / 477.04 ms, Main / 319.67 ms, Main10 / 351.51 ms.
intel_health=[true,true,true], amd_health=None,
selected=/dev/dri/renderD128, reason=intel-preferred-healthy.
Six live Auto Intel HEVC sessions: 2 Main, 2 Main10 SDR requests,
2 HDR-request Main10 SDR fallback. All six had zero loss windows,
unrecovered packets and gaps, clean virtual display teardown and
local mic restoration. Original environment restored; RESTORED=yes,
EXIT=0. This verifies the healthy Intel startup path, not a physically
induced Intel failure. AMD hardware availability was already verified
and fallback logic is covered in unit tests.

Additional exported logs (deduplicated with B17 archive): 28 native
HEVC sessions, Intel 18 (4 Main, 6 Main10 SDR, 8 HDR requests falling
back to Main10 SDR); AMD 10 (3 Main, 3 Main10 SDR, 4 HDR requests
falling back to Main10 SDR). All native hardware encoder opens
confirmed by vendor/render node; clean display teardown/mic restoration.
Some pre-B17 Intel sessions have network loss; no encoder failure
evidence. Bitrate/throughput on this mixed desktop workload is not
a controlled compression quality benchmark.

Host 4:4:4 was enabled for 25 of these sessions, but client_supports_444=false,
ingest_chain_supports_444=true and negotiated Yuv420. This is client
advertisement, not a conclusion about either phone's hardware.
All capture remained BGRx, BT.709 SDR; Main10 widened SDR input.
HDR requests had capture_supports_hdr=false, display_hdr=false,
session_hdr=false. True HDR and negotiated 4:4:4 remain open.
No claims of sustained gaming 60fps based on static screenshots.

Decision: permanently opt into Intel-first on this machine using
pf05-enable-intel-first.sh; it installs only an owned user-service
drop-in, leaves GPU/Encoder Auto (manual routing remains supported),
verifies startup decision, archives logs and has --disable. Keep
Build 15 rollback. Does not change the upstream default or force Intel
when unhealthy. The user must run the helper; persistent activation
not yet confirmed. No new RPM required. Continue PF-04/04b regression
and maintain all existing roadmap items.

## PF-06 Stage 1: Apple T2 Sidecar — next hardware investigation

Use prior Zenith branch feature/t2-sidecar findings rather than rerun
generic FFmpeg autodiscovery. Distinguish Apple T2 Sidecar (exact
t2-sidecar driver/card identity, dynamic video node) from separate
apple-ave-enc. Earlier work demonstrated H.264 with NV12 input and
documented re-enumeration/detachment, VBR and pacing concerns. Do not
assume prior HEVC FFmpeg output came from Sidecar.
New standalone pf06-sidecar-probe.sh and pf06-v4l2-sidecar.c:
explicit identity-checked V4L2 multiplanar M2M, MMAP queues, NV12
moving bars, 60 frames per case, H.264 then HEVC at 720p and 1080p,
bounded deadlines, independently decode and count 60 pictures with
expected dimensions/format, capture queue/drain behavior and kernel
messages, stop on first failed case or changed device, no resets or
host configuration changes. One .tar.gz includes synthetic streams
and diagnostic logs. Compile with strict warnings and negative test
against /dev/null; both shell scripts syntax-checked. Actual T2
hardware result pending. No production encoder integration yet.
Intel-first policy remains in effect; AMD only on startup Intel
health failure. Do not introduce Sidecar into automatic routing until
its stability and capture/encode interoperability are demonstrated.

## PF-05 persistent activation confirmed / PF-06 B1 hardware result (2026-12-22 13:50 CET)

User ran activation helper from 1618d49 on installed Build 17. Archive
PF05-INTEL-FIRST-PERSIST-20261222-134943-TwbR4g.tar.gz confirms
PUNKTFUNK_KAIT2EN_GPU_HEALTH=1 in the new process, selected Intel
renderD128, intel_health=[true,true,true], amd_health=None,
intel-preferred-healthy, PERSISTED=yes, EXIT=0. No further GPU policy
change. Physical Intel failure and runtime failover remain untested.

PF06-SIDECAR-PROBE-20261222-135007-6tUBXR.tar.gz: kernel 7.3.9;
t2-sidecar v0.03, srcversion 126C975CE87957D83360B91, explicitly
identified /dev/video3 with driver t2-sidecar and card Apple T2 Sidecar
Encoder (not apple-ave-enc /dev/video0). H.264/HEVC advertised, NV12 only,
VBR only, zero B frames, HEVC Main only; no Main10 or 4:4:4 claim.
720p H.264 accepted 60fps, 3428000 bit/s, GOP120; 4 raw/8 capture
buffers. Sent/reclaimed 60, only 25 packet timestamps, 301566 bytes,
1 key, LAST and clean session close, 528 ms loop. User-side Fedora
ffmpeg-free OpenH264 decoded eight pictures then failed; independent
FFmpeg decoder recovered 25 from the archived elementary stream.
This is incomplete, not proof of 60fps or clean visual quality.
Kernel explicitly logged no CAPTURE buffer queued, dropping frames
8–17 (ratelimited); no device detach observed. No further cases ran.

Reviewed upstream KaiT2en-Fedora checkout 1cda9f9dd576accd71a20a077f04daf7d9f30f8b:
t2-services/t2-ave/kernel/t2-sidecar/video.c: source consumption
returns independently of asynchronous encoded result, 16 pending
frame limit and ratelimited drop on overflow, CAPTURE QBUF flushes
pending output. B1 incorrectly used raw reclamation as permission to
keep feeding and delayed capture dequeue; this can overrun even when
the device is working. No kernel changes required for B2 exploration.

B2 standalone scripts pf06-sidecar-paced.sh and
pf06-v4l2-sidecar-paced.c: 120 synthetic frames per case, target 60
fps monotonic start-to-start no catch-up, one prequeued raw frame,
4 raw and 16 requested capture buffers, max four not-yet-correlated
input timestamps, capture dequeued before raw, copy each packet and
return capture buffer before file I/O/reporting, STOP only after raw
reclaim plus output match or bounded delayed-output timeout.
Require exact 120 unique input timestamp matches plus clean LAST,
and independent decode of 120 pictures at requested dimensions and
8-bit 4:2:0. Stop on incomplete native/decode result, detach or
identity change, do not reset hardware. If no software decoder is
installed, archive the stream for independent decode and label
pending (not pass). 720p then 1080p H.264, then HEVC; no host change,
no RPM build, preserve B1 for reproducibility. C strict compile,
negative device rejection, bash syntax validated; hardware B2 pending.
The test intentionally trades unrestricted throughput for bounded
latency; cadence and end-to-end real streaming remain to be measured.

## PF-06 B2 hardware result and B3 controlled rate-control matrix (2026-12-23)

PF06-SIDECAR-B2-PACED-20261223-004330-VXI5Bw.tar.gz:
720p60 H.264, 3,428,000 bit/s, GOP120, 4 raw/16 capture, max 4
unmatched input timestamps. 35 submitted/reclaimed, 31 packets and
31 matched, zero unknown/duplicate/error buffers. Missing indexes
26, 29, 31, 34; clean STOP/LAST, stalled after bounded progress wait.
Submit span 590.501 ms, measured 57.58 submissions/s, mean packet
20.174 ms, max 71.619 ms (probe timing, not network/player latency).
Fedora OpenH264 decoded all 31 outputs, independently decoded 31
without error in another FFmpeg build. 337344 encoded bytes. Native
test incomplete and stopped further cases. Kernel session open/close
only; no capture starvation logs, detach or encoder error status.
The identical missing indexes 26,29,31,34 appear in B1; all 12
common B1/B2 timestamp packets have exactly equal sizes. This is
strong evidence of deterministic behavior beyond B1 queue starvation,
not proof of a particular firmware mechanism.

Upstream KaiT2en-Fedora 1cda9f9 session.c sets RealTime=true,
AllowFrameReordering=false, ExpectedFrameRate and AverageBitRate.
video.c discards status-nonzero or zero-length frames (only nonzero
status emits a warning); an acknowledged input is not proof of output.
B2's 337344 bytes over nominal 35/60 s is ~4.63 Mbit/s, above 3.428
requested, suggesting bitrate/content-dependent frame dropping as
one testable hypothesis. Cannot yet distinguish firmware rate control,
silent empty replies or another internal path. No kernel patch yet.

B3 standalone controlled matrix: retain B2 four-credit cap and 16
capture buffers, prompt packet detachment, exact timestamp correlation
and clean STOP/LAST; increase to 180 synthetic frames. Verify FPS and
bitrate control readback. First run H.264 720p60 original heavy
pattern at 10 Mbit/s, then 20 only if clean missing-output persists.
Compare original baseline against 720p60 at 3.428 with simpler
moving-square content and 720p30 at 3.428 with original heavy input.
Probe H.264 1080p60 at 20 only after 720p60 heavy native pass. HEVC
720p60 at 10, 20 only if needed, then HEVC 1080p60 at 20 following
720p native pass. Controlled cases continue only after a verified
clean drain with missing outputs (native rc=3) or complete
native pass; all other I/O, timeout, unexpected identity, decode
failure on complete stream, or reported kernel transport/queue
errors stop the matrix. Missing-output cases are not passes; absent
software decoder is pending independent decode, not a pass. Archive
synthetic streams, full frame correlation logs, filtered kernel
journal and summary in one tar.gz. No driver/host changes or new
RPM needed. Compile warnings and negative device test plus shell
syntax validated; actual B3 hardware pending. Intel-first Build 17
remains the production baseline.

## PF-06 B3 hardware breakthrough — 2026-12-23 00:49 CET

PF06-SIDECAR-B3-RC-20261223-004835-RIcaKF.tar.gz on Build 17,
kernel 7.3.9 and Sidecar v0.03: all six cases submitted/reclaimed/matched
180/180, no duplicate/unknown timestamps, no ERROR buffers, clean LAST.
Four H.264 cases decoded locally. Fedora ffmpeg-free lacks a HEVC
software decoder; both HEVC files were independently decoded with
ffprobe count_frames plus ffmpeg -xerror software decode. All six
files independently confirmed exact 180 pictures, expected dimensions,
H.264 High / HEVC Main, yuv420p 8-bit. No reported color metadata.
Exactly 1080 submitted and decoded pictures total; all six Sidecar
sessions opened/closed without reported detach or capture starvation.
EXIT=2 solely indicated missing local HEVC decoder, now independently
resolved, not failed hardware.

| Codec | Resolution/fps requested | Bitrate (Mbit/s) | Pattern | Actual submit FPS | Mean packet ms | Max packet ms |
| --- | --- | ---: | --- | ---: | ---: | ---: |
| H.264 | 720p60 | 10 | heavy | 58.04 | 16.299 | 66.690 |
| H.264 | 720p60 | 3.428 | light | 58.29 | 14.359 | 64.627 |
| H.264 | 720p30 | 3.428 | heavy | 29.51 | 15.942 | 70.732 |
| H.264 | 1080p60 | 20 | heavy | 58.01 | 24.213 | 78.275 |
| HEVC | 720p60 | 10 | heavy | 57.80 | 19.952 | 77.344 |
| HEVC | 1080p60 | 20 | heavy | 57.79 | 26.176 | 85.572 |

B3 results strongly support bitrate/content/cadence pressure as a
deterministic frame-drop factor at B2's 720p60 heavy 3.428 Mbit/s case.
They do not identify the precise internal firmware mechanism. These
short synthetic encode latency samples include input preparation,
kernel/USB pipeline and capture dequeue; not client end-to-end or
strictly comparable to earlier VAAPI host/isolated-throughput metrics.
Approx 58 actual submissions/s, not a sustained 60fps guarantee.
Open issue: H.264/HEVC only SDR 8-bit 4:2:0; no Main10/HDR/444
capability claimed. No change to production Intel-first policy.

B4 standalone sustained/recovery test: 1200 frames per codec at
1920x1080, 60 fps target, 20 Mbit/s; alternate original heavy and
light patterns every five seconds. Preserve four-credit cap, 16
CAPTURE buffers, immediate packet copy/requeue, timestamp matching,
bounded drain and explicit Sidecar identity. Use ppoll microsecond
timeout near the no-catch-up submission deadline (rather than 1 ms
rounded poll); measure actual cadence, steady-state packet p50/p95/p99,
first-frame latency, max submit gap and >2-period gaps. Force keyframes
on input frames 173,503,833,1163 via V4L2 button immediately before
queueing; require exact matched output keyflags plus independent
decoded keyframe validation. Return rc4 for otherwise complete
clean stream with missing recovery keyflag, rc3 for clean missing
output; stop on I/O, detach, kernel-reported error or complete-stream
decode failure. Preserve full encoded streams, detailed logs and
summary in one .tar.gz, HEVC decoder absence remains independent
decode pending. Compile and negative-device test, shell syntax
verified; actual hardware pending. Keep Build 17 intact. Before
production integration validate sustained cadence, recovery and
reconnect, then add an explicit opt-in native Sidecar encoder with
SDR-only negotiation, bounded queue ownership and documented
fallback; do not add automatic GPU routing until user authorizes it.

## PF-06 B4 hardware and independent decode pass / B5 package transport (2026-12-23)

B4 archive PF06-SIDECAR-B4-SUSTAINED-20261223-005436-lzXLwY.tar.gz:
1080p60 at 20 Mbit/s, alternate heavy/light, 1200 frames each codec.
Both submitted/reclaimed/matched 1200/1200, zero missing, duplicates,
unknown timestamps or ERROR buffers, clean STOP/LAST and session close.
Independent software decode with ffmpeg -xerror plus ffprobe frame
metadata confirms all 2400 decoded pictures at 1920x1080 yuv420p,
H.264 High and HEVC Main. Both bitstreams contain keyframes at
0,120,173,293,413,503,623,743,833,953,1073,1163. All eight forced
keyframes present. Fedora OpenH264's frame metadata did not expose
key_frame/pict_type correctly; absent HEVC decoder was the other local
validation gap. B4 EXIT=2 is resolved by independent decode, not an
encoder failure.

| Codec | Actual submit FPS | Startup packet ms | Steady p50 ms | p95 ms | p99 ms | Max submit gap ms | Forced keyflags |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| H.264 | 59.71 | 80.372 | 21.330 | 25.594 | 26.683 | 29.617 | 4/4 |
| HEVC | 59.72 | 77.935 | 21.522 | 26.679 | 27.860 | 28.381 | 4/4 |

Neither case had a gap exceeding two 60fps periods. These are 20-second
synthetic tests, not live capture/transport latency, reconnect or thermal
validation. Sidecar remains experimental, 8-bit NV12 only. Intel-first
Build 17 remains the installed production policy; AMD startup fallback.

B5 adds an isolated native Linux x86_64 V4L2 UAPI bridge in pf-encode,
with exact Sidecar identity/format/control checks, four outstanding
outputs, MMAP queue ownership, detached packets, timestamp correlation,
force-keyframe button, explicit STOP/LAST, fail-closed error handling and
RAII cleanup. Rust self-test opens the discovered Sidecar directly;
180 heavy NV12 pictures per codec at 1080p60/20 Mbit/s, checks all
ordered timestamps and forced keyframe 73, creates a new elementary
stream. No resolver, codec advertisement, capture or service changes.
C bridge compiled with strict warnings; invalid device/argument tests
and collector bash syntax pass. Rust compile/unit tests and RPM build
pending Fedora CI; Mac hardware result pending. B5 collector creates
one tar.gz containing native logs, synthetic streams and kernel logs.
Next gate: package self-test then live Encoder integration with explicit
opt-in, bounded async pacing and correct fallback, followed by actual
streaming/reconnect/thermal/comparative power tests. No automatic
Sidecar selection or production priority change.

## PF-06 B5 package transport validated / B6 live integration (2026-12-23)

Build 18 5198aaa: Fedora CI success, exact RPM set installed and
Build 17/official rollback verified. Host ready after two transient
startup connection refusals, headless and Intel-first flags present.
PF06-SIDECAR-B5-NATIVE-20261223-013017-t32nnN.tar.gz: 180/180 matched
pictures on both H.264 and HEVC at 1920x1080@60, 20 Mbps, native exit 0.
Independent software decode (ffmpeg -xerror) passes for all 360
pictures; ffprobe frame metadata shows keyframes at 0 and 73 in each
stream. H.264 High and HEVC Main, yuv420p 8-bit; colour metadata not
established by the synthetic test. H.264 4429065 bytes / 3085.779 ms;
HEVC 3741164 bytes / 3081.530 ms. Both kernel sessions open and close
without reported detach or queue error. B5 complete, not yet live.

B6: optional host-only PUNKTFUNK_KAIT2EN_SIDECAR=1, Linux x86_64,
Auto preference only plus exact sysfs discovery; unrequested Auto
remains Intel-first with AMD startup fallback. Resolve Sidecar before
Welcome: H.264/HEVC only, no PyroWave/AV1, 8-bit studio BT.709 SDR,
4:2:0, CPU RGB capture, no encoder cursor overlay or GPU import.
Explicit other encoder preferences are honoured. The live adapter
uses bounded 4 unmatched hardware frames, max 8 owed/detached AUs,
monotonic distinct V4L2 tags irrespective of repeated source PTS,
RGB to NV12 2x2 box CSC, paced inputs, no in-place rate adjustment
unless unchanged, checked force-keyframe output, bounded drain and
reset; one live Sidecar session per host process. Actual backend
telemetry reports Apple T2 Sidecar. For now eligible modes are
720p60 >=10Mbps and 1080p60 >=20Mbps actual encoder bitrate, up to
the driver's 100Mbps control limit. Above the B3/B4 tested rates
requires live validation. The client wire budget includes FEC/audio,
so use 15Mbps and 30Mbps respectively in the client. Other modes,
busy device or open error fall back to selected native VAAPI on CPU
capture with the already-negotiated stream format. No in-session
transparent switch claimed. On an encode stall, existing host reset
ladder applies; no hardware reset. Colour and live cadence unproven.
Unit tests cover CSC, explicit mode gate, lease and resolver caps;
Fedora CI compile and hardware tests pending. B6 is a temporary live
experiment; no client UI settings and no change to normal selection.



## PF-06 B6 live result / B7 timing diagnostic (2026-12-23)

Build 19 ee6791d installed successfully. Archive
PF06-SIDECAR-B6-LIVE-20261223-125607-6ZtEKL.tar.gz:
Sidecar identified on /dev/video7 (docked), live H.264 1080p60 at
25.641 Mbps and HEVC 720p60 at 16.946 Mbps opened. H.264 reset 15
times, HEVC reset 7 times; every reset reported output order mismatch.
The first H.264 reset was after ~85 s. The final generation close
counters (561/561 and 1093/1093) hide earlier discarded work.
HEVC and H.264 1080p60 with 20 Mbps client setting resolved to
16.946 Mbps actual bitrate, below the 20 Mbps floor, so Intel VAAPI
opened instead. Both local audio defaults restored on all four
sessions; Intel-first flags restored. No reported Sidecar detach.
B6 is not a stability pass; the harness exit only proves codec opens.

B7 tests the variable-cadence hypothesis: use elapsed monotonic time
at each actual submit attempt instead of nominal frame-index time,
preserve strict FIFO matching against the oldest outstanding tag,
log both tags and queue depth on a gap, track cumulative submissions,
collections, abandoned work and resets across encoder generations.
Cap in-place resets at five per live encoder, even when normal
host watchdog accounting clears its consecutive-reset count.
Do not silently accept missing AUs or misassociate the host stamp FIFO.
The timestamp hypothesis is not proven; genuine rate-control drops
or firmware reorder may still need further driver/transport work.
Keep the validated bitrate floor; no automatic selection change.
B7 requires sustained 1080p60 actual Sidecar opens for both codecs,
zero resets/gaps, enough frames, and visual/client validation.


## PF-05 H.264 quality / PF-06 B7 bandwidth constraint (2026-12-23)

Build 20 f44b8d2 installed successfully. B7 archive
PF06-SIDECAR-B7-LIVE-20261223-141304-vSYz2l.tar.gz has zero actual
Sidecar opens: 20 Mbps wire budget yields 16.946 Mbps initial encoder
budget, below the 1080p60 Sidecar floor, so Intel VAAPI handles both
sessions. The B7 harness correctly reports FAIL for the missing
Sidecar validation and restores Intel-first flags. Do not infer an
encoder regression or a timestamp-fix pass. The user's current network
limit is intentional (20 Mbps); run B7 at 720p60 instead, without
lowering the validated 1080p floor or increasing the wire budget.
The post-test AMD comparison explicitly overrides GPU Auto; restore
GPU/Encoder Auto in UI before the next diagnostics.

Huawei P40 Pro screenshots matched to journal timestamps:
| Time | Encoder | Codec | Receive Mbps | Host ms | Decode ms |
| --- | --- | --- | ---: | ---: | ---: |
| 14:15:42 | Intel | H.264 | 17.7 | 13.0 | 191.4 |
| 14:15:54 | Intel | H.264 | 17.7 | 15.1 | 191.1 |
| 14:16:39 | Intel | HEVC | 17.7 | 12.5 | 40.0 |
| 14:24:34 | AMD | H.264 | 14.0 | 17.7 | 190.7 |
| 14:25:22 | AMD | HEVC | 13.6 | 17.2 | 40.3 |

All overlays show 0% lost/skipped. Intel H.264 exhibits blur/blocking
in ground and shadow detail; both HEVC and AMD H.264 appear cleaner.
User additionally reports similar Sidecar H.264 artifacts; the B7
screenshots do not establish Sidecar quality. Intel H.264 used
profile 7 entrypoint 8 (EncSliceLP); AMD H.264 entrypoint 6 (EncSlice).
Test Intel full EncSlice via existing PUNKTFUNK_VAAPI_LOW_POWER=0
temporary drop-in against confirmed low-power baseline at same
1080p60, 20 Mbps, same scene and client. This is an isolation test,
not proof of a driver bug or permanent change. Keep Intel first.
HiSilicon AVC decoder reports ~191 ms across both GPU encoders vs
~40 ms HEVC. Separate client latency issue; Honor comparison useful.
Do not interpret decoder timing as whole-stream input latency.
The tests do not require a new RPM, retain normal configuration,
and bundle logs in one tar.gz per diagnostic.


## PF-05 H.264 A/B outcome / PF-06 B7 720p outcome (2026-12-23)

Build 20 actual hardware validation:
PF05-INTEL-H264-AB-20261223-143743-DX83UY.tar.gz confirms both Intel
entrypoints, each tested with both Huawei P40 Pro and Honor Magic 6 Pro.
Both remain blurry/foggy. Honor screenshots at 47–51 received fps,
46–48 presented fps, 8.9–9.6% reported loss, 3.2–4.8 ms decoder
timing. Huawei at 60 fps reports about 189–193 ms H.264 decoding,
zero loss in gameplay; desktop samples 327–342 ms at 27–28 fps.
AMD H.264 also reports ~191 ms on Huawei but user sees clearer image.
Intel H.264 image quality is not isolated to LP or Huawei; loss may
compound Honor symptoms but cannot account for zero-loss Huawei blur.
A/B restored original flags. All four sessions opened at 16.946 Mbps
actual encoder budget, 1080p60, 8-bit YUV420, full-range SDR.

PF06-SIDECAR-B7-720P-20261223-155404-7ECpBT.tar.gz confirms nine
actual Sidecar 720p60 sessions at 16.946 Mbps: six H.264, three HEVC.
Ordered-AU counts by session: 2122, 0, 2472, 1963, 1019, 456, 5463,
3141, 1798. Sessions 1, 8, 9 had no resets; session 7 recovered once;
sessions 3–6 reached the five-reset lifetime cap and ended in error.
Session 2 had a kernel SideCar AVE detach and queue close error,
followed by device reappearance. Missing expected timestamps often
differ from returned tags by about one 60 Hz frame interval.
B7 preserves ordered accounting but does not cure output loss.
The host restored successfully; Intel healthy on all three checks,
AMD not probed, Intel selected despite AMD platform default.
No production Sidecar selection, no relaxed timestamp matching.
Next Sidecar investigation: isolate device-side queue credit, irregular
source cadence, bitrate and driver transport errors in a standalone
paced test instead of another blind live soak. Do not conflate
transport detachment with a codec quality problem.

Build 22 adds a diagnostic-only native VAAPI H.264 offline probe.
Build 21 was superseded before distribution to add explicit range.
Feed the same fixed-seed 120 packed BGRx frames to Intel LP/full
at 1 and 4 VBV frames, AMD full at 1; compare full-range and studio
controls. Budget 16.946 Mbps, 1080p60, 8-bit YUV420, explicit nodes;
independently decode exactly 120 pictures, check color range, record
per-picture PSNR/SSIM, coded sizes and actual average bitrate.
Optional FFmpeg VAAPI references use corresponding full-range inputs.
This is CPU RGB staging, not capture DMA-BUF/zero-copy, client decode,
network or gameplay; metrics compare within the same range. The
synthetic raw file is removed before archiving. No host configuration
changes, no new client test, no production VBV or GPU policy change.
Test harness syntax and software decoding/metrics in both ranges
validated locally; Fedora CI and hardware results still pending.


## Upstream synchronization — 2026-12-23

Preserve the pre-sync branch and Build 22; integrate upstream
`ff6cf4158d32a31897299322b5360177f2934ed3` on a separate branch.
Upstream now owns the Intel full-HEVC geometry/preset fix, H.264 CABAC
and 8x8 handling, Intel H.264 VBR (CBR stuffing workaround), plus
per-session GPU routing. Retire the old local HEVC diagnostic knobs in
the new code; historical pinned scripts remain usable on their builds.
Keep PF-01–04 display/input/audio fixes, PF-05 isolated diagnostics and
Intel-first startup health policy, PF-06 explicit experimental Sidecar.
The opt-in health policy chooses its validated node for each new
session; upstream capture handles cross-GPU CPU staging. Manual user
selection and non-KaiT2en hosts retain upstream behavior.
Do not promote Sidecar automatically or change the production VBV
default yet. Validate Fedora CI first, repeat the identical H.264
quality matrix (SPS range check when ffprobe omits metadata), then
A/B at 20 Mbps on both phones; regress headless, multi-client, HDR,
audio/mic and GPU fallback. No hardware acceptance claimed for sync.

### Build 23 CI acceptance

CI run `51379444146` succeeded for source
`7385c69ccb24e1794a30bfb612cd7cd6d14bdd61`.
Fedora 45 package `0.49.0-1.kait2en.23.g7385c69.fc45.x86_64`;
884 targeted tests passed, zero failed (14 ignored).
Artifact `17685219174` contains the RPM set.
The version-pinned upgrade helper verifies the new ZIP and Build 22
rollback ZIP against their recorded SHA256 digests before installing
local RPMs, preserves existing configuration, checks readiness and
packages the installer transcript as a tar.gz (no configuration files).
Next: install, run the upstream H.264 quality probe, then 20 Mbps live
A/B and regression validation. Sidecar remains explicit opt-in.

### Build 23 hardware acceptance — 2026-12-24

Installation transcript verifies both ZIPs and package manifests; five installed
RPMs upgraded, host ready, original signed RPMs and Build 22 rollback preserved.
Startup probes H.264, HEVC and HEVC Main10 all passed on Intel; AMD not probed.
The live export (00:27–00:44 local) records 11 negotiated/finished sessions:
2 H.264, 6 HEVC 8-bit, 3 PyroWave. All session GPU decisions selected Intel
renderD128; PyroWave workers also logged Intel UHD 630. No host ERROR lines.
31,293 units sent, zero recorded stream-side drops (not a client packet-loss
measurement). Six exclusive group departures were pre-blanked, repaired and
global power restored; five power-cycle events (four eDP-1, one eDP-1 + DP-10).
Five final idle transitions closed Mutter EIS, restored the local RawMic default
and restored the speaker sink. 7,058 input datagrams, zero reported invalid,
undecoded or dropped at ingress. Nine libei capability warnings and five portal
proxy-cache warnings occurred during input setup/topology changes; no user
reported functional impact. Mic datagram count zero: live microphone uplink
not validated by this export. User reports docked/undocked headless, scaling,
input/audio, H.264, HEVC and PyroWave working; no visible H.264 degradation.
All logged resolutions 1920x1080@60, scale 1.0; exhaustive fractional scaling,
live HDR/Main10/4:4:4 and actual AMD automatic failover remain follow-ups.
Most first packet bringups 0.4–1.4 s; one 3.632 s (display acquisition dominated).
PyroWave fixed 0.5 bpp resolved at the 60 Mbps cap despite client requesting
20 Mbps; 20 all-intra recovery requests were ignored as designed. Not a
verified 20 Mbps transport test. H.264/HEVC negotiated 20 Mbps, native 16.946 Mbps.

Seven native 120-frame offline quality cases passed. The optional FFmpeg Intel
reference passed; AMD reference decoded 120 pictures but Fedora trace_headers
failed after showing the expected full-range SPS. Independent decoding of all
18 archived B22/B23 streams reproduced the same 120 source pictures; source
SHA256 0aae97d23f80759fd51e04ae01dedd73f7f24656011b67f57345fce885e413fd.
Both FFmpeg reference bitstreams were byte-identical between builds. Fedora
FFmpeg 9's reported ~20 dB metrics are not comparable; independently recomputed
with FFmpeg 7.1.6, explicit 1/60 time base, frame-index timestamps, same source
and range. Figures below are objective synthetic metrics, not gameplay PSNR.

| Native case | B22 PSNR | B23 PSNR | B22 Mbps | B23 Mbps | B23 SSIM |
| --- | ---: | ---: | ---: | ---: | ---: |
| Intel LP VBV1 full | 33.552 | 40.518 | 16.928 | 13.814 | 0.968197 |
| Intel full VBV1 full | 33.216 | 36.626 | 16.947 | 4.398 | 0.955933 |
| Intel LP VBV4 full | 41.335 | 41.393 | 16.950 | 15.248 | 0.969724 |
| Intel full VBV4 full | 42.134 | 42.619 | 17.046 | 16.922 | 0.972193 |
| AMD full VBV1 full | 39.100 | 39.541 | 14.689 | 14.815 | 0.968156 |
| Intel LP VBV1 studio | 34.272 | 41.741 | 16.926 | 14.008 | 0.974521 |
| AMD full VBV1 studio | 40.202 | 40.655 | 14.644 | 14.671 | 0.973935 |

Intel default LP VBR quality +6.966 dB at 18.4% lower average bitrate; no
reason to force VBV4 or change Intel-first policy. Full VBR VBV1 undershot
the synthetic budget; investigate if it becomes a live quality problem.
Accept Build 23 as the current tested working baseline for this hardware
and coverage; retain rollback. Do not claim universal validation.
PF-06 Sidecar remains experimental; resume isolated driver/transport
investigation separately, not by changing stable GPU routing.


## PF-06 B8: isolated native transport matrix (2026-12-24)

Keep Build 23 as the installed, Intel-first production baseline. The
B7 720p logs show missing ordered AUs with a still-attached device and a
separate SideCar AVE detach. No evidence yet shows which queue or device
operation causes the missing picture. Do not relax timestamp matching.

B8 compiles the exact Build 23 native C bridge into a standalone probe.
At 720p60, 8-bit NV12, use the same 16.946 Mbps encoder budget as B7,
900 pictures per arm, mixed heavy/light input, automatic initial IDR
and forced keyframes at 173, 503 and 733. Compare fixed/irregular
submission cadence against nominal/elapsed tags (all with credit 4);
then compare credit 3, 10 Mbps and frame-period capture polling against
the jitter/elapsed reference. Repeat for both H.264 and HEVC. Variable
cadence intentionally reduces delivered FPS without catch-up bursts.

Collect both V4L2 queue traces with actual QBUF/DQBUF timestamps, raw
indices, capture flags, sequence, byte counts, return codes, and
per-frame acceptance/receipt measurements. At the first order gap stop
submitting and observe pending output for up to 500 ms. A later-arriving
missing tag is distinguished from a tag not returned during observation;
neither result qualifies as a pass. No automatic session reset.
Stop the matrix on device identity change, kernel transport fault,
native I/O/close error or external timeout. A clean gap/stall close can
continue to a different diagnostic arm. The driver is never reloaded.

Full native pass requires 900 exact ordered outputs, clean STOP/LAST,
all requested key flags and clean close. Local decode checks include
all pictures, geometry, pixel format and actual forced keyframes.
Without a software decoder, archive the elementary stream for independent
validation. The script records results, filtered kernel logs and traces
in a single tar.gz; it does not alter host service/configuration.

Local preparation: C warning-clean compile, shell syntax, built-in
pattern/timestamp checks, nonexistent-device failure, and shortened
mock ioctl cases for complete ordered output, missing output and delayed
reordering passed. Mock output is not hardware/bitstream evidence.
Actual hardware matrix pending. No new RPM or host setting changes.

## PF-06 B8 hardware evidence and B9 workload tests (2026-12-24)

Build 23, Fedora 45, kernel 7.3.9, t2-sidecar 0.03. The 14 B8 cases
returned 12,600/12,600 frames in order. Raw input, reclaim and capture
tags matched. No queue error, stall or detach was logged. All sessions
drained and closed. Independent FFmpeg 7.1.6 decoding yielded 900
1280×720 yuv420p pictures per stream. Direct inspection of Annex B
access units and independent decoder key flags agree on IDR indexes
0, 120, 173, 293, 413, 503, 623, 733, 853 in every case. All 42
forced requests succeeded. Fedora reported zero H.264 key flags across
seven streams and had no listed HEVC decoder. The updated verifier
uses capture boundaries and IDR slice types for recovery checks.
It reports independent decode separately when no decoder is available.

At 16.946 Mbps the six streams per codec were byte-identical within
each codec. Fixed cases delivered 57.91–57.96 submissions/s and averaged
about 3.46 Mbps H.264 or 2.90 Mbps HEVC. No arm exceeded three pending
outputs. With irregular cadence and elapsed timestamps, polling once
per frame raised observed median delivery time from 14.36 to 22.20 ms
for H.264 and from 16.97 to 25.20 ms for HEVC. This includes polling
delay. These tests leave live loss, device detachment, bitrate pressure
and the fourth outstanding output unresolved.

B9 runs five 600-frame tests per codec, still at 720p with 60 fps
configured. Precompute each frame before its deadline and avoid
catch-up bursts. Compare bars with banded texture motion, scene changes
and an independently moving patch. Compare the same detail input at
three vs four credits, at 16.946 vs 10 Mbps, and with ten bounded
capture dequeue holds. Each hold ends after four outstanding outputs
or 70 ms. Count all ten windows separately. This exercises application
queue occupancy, not a measurement of T2 hardware pipeline depth.
Keyframe requests occur at 73, 263 and 503. Keep the first-gap stop,
bounded observation, strict timestamp checks and clean-close checks.
Use the measured submission rate and encoded size when interpreting
results. A transport pass alone does not establish live readiness.

The revised validator passed all 14 archived cases and detected
altered IDRs for both codecs. Mock runs exercised ten full windows,
missing and reordered output, and incomplete window reporting.
Hardware testing of B9 remains pending. Keep Build 23 Intel-first
with AMD fallback. Sidecar stays opt-in.

## PF-06 B9 results and B10 driver diagnostic (2026-12-24)

On Build 23 with kernel 7.3.9, both 720p moving-bar controls delivered
and independently decoded 600/600 frames. All eight detail cases lost
pictures despite complete input buffer reclamation. No detach appeared
in the B9 kernel log. At 16.946 Mbps H.264 lost 150–152 at the first
cut. With four credits the next picture was 153. With three, the three
missing pictures consumed every credit. HEVC lost picture 1 and resumed
at 2. The HEVC gap preceded the first scheduled polling hold. At 10 Mbps
both codecs missed 1, 2 and 4 during the bounded observation.

Comparing decoded luma against regenerated detail frames confirmed
the H.264 jump to 153 and HEVC jump to 2. The opening pictures at
16.946 Mbps occupied 498,563 and 514,631 bytes respectively, about
14 average frame budgets each. These observations support checking
rate control. They do not locate the loss within the encoder path.

In the older Zenith B17 workload, 68 missing H.264 and 23 missing
HEVC outputs on the stock settings matched zero-byte, status-zero
callbacks by frame ID. The adaptive QP tests returned all 2,400 packets
per case. The workload and bitrates differed. B10 checks the B9 input
directly before considering any policy change.

### Running B10

Run `bash pf06-sidecar-b10.sh --build-only` for unprivileged preflight
or `bash pf06-sidecar-b10.sh --temporary-module` for the full test.
Keep the host running with all clients disconnected and the terminal
open. The full test requires sudo, matching kernel-devel, a signed stock
t2-sidecar module with srcversion `126C975CE87957D83360B91`, the local
DKMS signing identity and access to the kernel journal. The launcher
checks source digests. The helper builds a disposable copy of the pinned
KaiT2en driver, signs it locally and swaps only the idle Sidecar module.
It never forces an unload, installs a module or changes host settings.

Each codec runs the same B9 detail input at 720p60, four credits and
16.946 Mbps. The control omits MinAllowedFrameQP. Trials request
24, 30 and 38 for H.264 or 24, 30 and 35 for HEVC. Count validated
T2 replies before the video callback can discard empty payloads.
Compare status-zero empty IDs with the exact missing input indexes.
Incomplete or conflicting evidence stays inconclusive. A successful
property call alone cannot establish the actual slice QP.

Restore the original module before software decoding. The exit handler
also attempts recovery on errors and catchable interruptions. Verify
`RESTORED=yes` and a usable Sidecar node. If restoration fails or the
process is killed during the switch, reboot before using Sidecar.
The archive includes filtered logs, traces, streams and replies.tsv.
Local luma PSNR uses the same generated reference for each complete
decoded stream. Independently check streams without a local decoder.
The matrix includes control failures in its exit status. Inspect each
case separately. Preserve Intel-first routing, AMD fallback and the
20 Mbps network setting. B10 hardware results remain pending.

## PF-06 B10 results and B11 scene changes (2026-12-24)

On Build 23, kernel 7.3.9, the instrumented driver recorded 1,828 frame
replies for 1,828 submitted and reclaimed buffers. All 18 missing pictures
had a matching frame ID, status 0 and zero payload before the V4L2 callback.
All 1,810 nonempty captures decoded with FFmpeg 7.1.6. No queue error or
unexpected detach occurred. The stock driver returned on /dev/video3
and the host reported zero sessions. The test stops on the first gap,
so these counts cannot estimate the live loss rate.

| Codec | Minimum QP | First missing input indexes | Ordered prefix |
| --- | --- | --- | --- |
| H.264 | omitted | 150, 151, 152 | 150 |
| H.264 | 24 | 150, 151, 152 | 150 |
| H.264 | 30 | 150, 151 | 150 |
| H.264 | 38 | none | 600 |
| HEVC | omitted | 1 | 1 |
| HEVC | 24 | 150, 151, 152 | 150 |
| HEVC | 30 | 150, 151, 153 | 150 |
| HEVC | 35 | 450, 451, 453 | 450 |

Opening slice QP was 18 for both controls. It matched each requested
floor in the other six streams. Only H.264 at QP 38 completed the run,
at 59.59 submissions/s and 5.375 Mbps. IDRs appeared at 0, 73, 193,
263, 383 and 503. For frames 0–149, native FFmpeg H.264 luma PSNR
was 35.269 dB at QP 24 and 25.081 dB at QP 38. Avoid a permanent high
floor. The cause of the T2's empty replies remains under investigation.

On the same 600 captured access units, OpenH264 2.6.0 reproduced Fedora's
entire error table and 15.508 dB score. FFmpeg's native H.264 decoder
measured 25.008 dB using the same reference and comparison code. Per-frame
luma errors agreed only at each IDR and the following picture. Track
the decoder discrepancy separately from empty replies and Android quality.

### Running B11

Use `bash pf06-sidecar-b11.sh --temporary-module` with the B10 precautions
above. The launcher also supports `--build-only`. B11 reuses the B10
driver patch and Build 23 native bridge. No installed package or
routing changes. Keep Intel first and AMD as the fallback.

Compare QP 24 and 30 on both codecs. Both arms sample a 64×36 grid
of luma values from each prepared frame. A mean absolute change of
at least 40 marks a cut on this synthetic workload. The detector uses
the current and previous inputs only. The control observes cuts. The
other arm requests an IDR on that same input. Both retain the scheduled
requests at 73, 263 and 503. Reverse the order for the QP 30 pair.
Keep 720p60, 16.946 Mbps, four credits, poll timing, first-gap stop and
strict timestamp matching. Check the encoded NAL types at 150, 300 and
450 and record missing requests even in partial streams. Defer software
validation when the matching native FFmpeg decoder is unavailable.

The detector self-test found exactly the three cuts with no extra
triggers. Mock capture tests exercised both codecs, dropped frames
and direct IDR checks. The B10 report reproduced byte for byte.
B11 hardware testing and live validation remain pending.

## PF-06 B11 results and B12 sustained validation (2026-12-24)

B11 on Build 23 and kernel 7.3.9 reproduced the first cut failure in
all four observe controls. All 11 missing pictures in the eight
runs matched status-zero, zero-byte replies by frame ID. The native
bridge reclaimed all 2,703 inputs. Independent native FFmpeg decoding
returned 2,692 pictures, each matching its captured source index.
The stock module was restored. No unexpected detach appeared.

| Codec | QP floor | Observe ordered prefix | Cut-IDR ordered pictures | Cut-IDR luma PSNR |
| --- | --- | --- | --- | --- |
| H.264 | 24 | 150 | 600/600 | 34.257 dB |
| H.264 | 30 | 150 | 600/600 | 31.565 dB |
| HEVC | 24 | 150 | 286/600 | incomplete |
| HEVC | 30 | 150 | 600/600 | 30.142 dB |

The successful streams ran at 59.56, 59.60 and 59.54 submissions/s.
Their encoded rates were 16.613, 12.520 and 13.682 Mbps respectively.
Native decoding confirmed all requested IDRs at 0, 73, 150, 263, 300,
450 and 503, plus an automatic IDR at 420. No missing frames in those
three streams. HEVC QP 24 delivered the cut IDR but dropped frame 286
during motion. Cut requests alone do not guarantee reliable delivery.

At H.264 QP 24 the successful stream's luma PSNR is about 9.25 dB
higher than B10's complete QP 38 stream. The improvement is specific
to this reference sequence and native decoder. OpenH264 2.6.0 decoded the two complete H.264 streams to 14.852
and 15.106 dB respectively with the same luma reference. The
reference-picture discrepancy persists with cut IDRs. Android
rendering and the bitstream's long-term reference handling still
require separate checks.

### Running B12

Use the B12 launcher with `--temporary-module` and the B10 safety
precautions. The driver patch, bitrate budget and native bridge are
unchanged. Test the lowest floor that completed B11 for each codec:
H.264 QP 24 and HEVC QP 30. Each runs 1,800 detailed inputs at 720p60,
then each runs 1,800 detailed inputs generated at native 1080p60.
The same 64 by 36 luma samples cover each resolution. Require 11
detected scene cuts and nine other scheduled requests per complete run.
The 720p generator extends the original sequence without looping it.
At 1080p the generator increases the source pixel count and sample
spacing. Self-tests check both full sequences before the module switch.

Require exact queue timestamps, every payload, all 21 initial or
requested IDRs and a clean drain. Mark a complete run below 59 average
submissions/s as incomplete coverage. Record maximum AU size and the
maximum one-second encoded byte sum indexed by submission time. That
sum is not measured network throughput. Decode complete streams with
the appropriate native software decoder and compare generated luma.
Restore the stock module before software decoding. Archive streams
and per-frame traces in a single tar.gz. The working directory requires
at least 2 GiB free. Local mock V4L2 runs completed all four
1,800-picture cases and exercised native decoding, missing decoder,
dropped picture, missing IDR, detector coverage and slow-feed checks.
Hardware results remain pending.

Keep Build 23 as the production baseline, Intel first and AMD fallback.
Do not enable Sidecar by default until sustained and real-client tests
pass, including recovery from lost frames and unexpected detachment.

## PF-06 B12 results and B13 keyframe QP guard (2026-12-24)

The two 720p60 B12 streams completed every input with all required
IDRs and a clean drain. Independent native FFmpeg decoding returned
1,800 pictures for each stream, with no decoder errors and the
expected 1280x720 8-bit 4:2:0 format.

| Codec | Floor | Ordered output | Actual fps | Encoded Mbps | Luma PSNR |
| --- | --- | --- | --- | --- | --- |
| H.264 | 24 | 1800/1800 | 59.67 | 16.606 | 34.079 dB |
| HEVC | 30 | 1800/1800 | 59.65 | 13.679 | 30.032 dB |

The H.264 and HEVC p99 submit-to-capture latencies were 19.730 and
20.833 ms. The peak one-second encoded sums were 17.822 and 15.272
Mbps. These are isolated encoder measurements. They exclude client
decoding, display, live capture and network transport.

At 1080p60 both codecs lost pictures before the first scene cut.
H.264 at QP 24 emitted an 833,658-byte opening IDR and missed indexes
1 and 2. HEVC at QP 30 emitted a 563,915-byte opening IDR and missed
index 1. These are about 23.6 and 16 average frame budgets at
16.946 Mbps and 60 fps. Opening slice QPs matched the requested floors.
All three missing IDs matched empty, status-zero T2 replies. The
remaining seven 1080p pictures decoded. All 3,610 raw buffers were
reclaimed. No unexpected detach occurred. Stock module restoration
was verified. This implicates pressure around the opening picture.
The precise firmware rate-control behavior is not established.

### Running B13

Use the pinned B13 launcher with `--temporary-module`. It applies a
second diagnostic-only patch after the B10 patch. The original
module is not replaced on disk. Keep all clients disconnected.

Run six 600-input cases at native 1080p60 on the first ten seconds of
the B12 detail sequence, with four credits and 16.946 Mbps. For each
codec compare the B12 base floor, fixed QP 40, then the base floor
with a QP 40 guard for six inputs starting at frame zero or any
explicitly requested IDR. H.264 base is 24 and HEVC base is 30.
The fixed high floor is a diagnostic control. It is not a production
quality target.

Before each guard start or release, all three arms wait for previously
submitted capture output. The driver also waits for previous EncodeFrame
ACKs, applies the property on the ordered encoding worker, then submits
the next frame. The open property starts at the guard floor. Runtime
property failure latches an error before the next send. The log records
the base, initial floor, guard parameters and each change's input
index and return code. The report independently compares these with
the submitted IDs and queue boundaries. Expected coverage for a full
guard arm is 42 protected inputs and 13 acknowledged changes.
The normal scene detector and recovery requests remain unchanged.
A complete arm below 59 average submissions/s is incomplete coverage.
Independent bitstream inspection is still required to establish actual
slice QPs and image quality. Automatic IDRs not explicitly requested
are outside the guard.

The open and runtime QP values are sampled per session. The helper
checks the patch and resulting file digests, signs the disposable
module with the existing local key, restores stock before decoding,
and archives all traces as tar.gz. Local tests used extracted guard
logic, mock ACKs and delayed capture, including rejection of property
errors and undrained boundaries. Kernel compilation on the target
and actual Sidecar behavior remain pending.

Build 23 remains the production baseline. Intel first, AMD fallback.
Sidecar stays opt-in. 20 Mbps client setting is unchanged.

## PF-06 B13 results and B14 stepped QP guard (2026-12-24)

The B13 temporary module compiled on kernel 7.3.9 and restored stock
after testing. Native FFmpeg decoded all 1,368 nonempty captures
from the 1,374 submitted and reclaimed inputs. All six missing
frames were status-zero empty replies. No unexpected detach occurred.

| Codec | Policy | Ordered prefix | Opening bytes | Complete-run luma PSNR |
| --- | --- | --- | --- | --- |
| H.264 | QP 24 | 1/600 | 833658 | incomplete |
| H.264 | QP 40 | 600/600 | 99198 | 23.784 dB |
| H.264 | QP 24 with 40x6 | 79/600 | 99198 | incomplete |
| HEVC | QP 30 | 1/600 | 563915 | incomplete |
| HEVC | QP 40 | 600/600 | 105346 | 22.720 dB |
| HEVC | QP 30 with 40x6 | 79/600 | 105346 | incomplete |

Fixed QP 40 produced 8.461 Mbps H.264 at 59.34 fps and 10.034 Mbps
HEVC at 59.22 fps. The guarded streams opened with actual slice
QP 40. Both accepted the property transitions at input 6, 73 and
79. At input 6, both produced a picture at slice QP 36. The H.264
picture was 108,555 bytes and the HEVC picture was 131,171 bytes.
Both delivered the requested IDR at 73. Both failed exactly at 79,
when the high floor was released for the second time. Each reply was
status zero with no encoded payload despite successful property ACKs
and an empty capture pipeline at that boundary.

Compare the same ordered prefix (frames 0–78) to avoid crediting
the failed streams as complete. H.264 luma PSNR was 23.794 dB with
fixed QP 40 and 27.078 dB with the guard. HEVC measured 22.937 dB
and 25.498 dB respectively. These independent native-decoder results
support pursuing a lower floor. They do not validate Android quality.

### Running B14

Use the pinned B14 launcher with `--temporary-module`. It extends
the B13 temporary patch with an optional per-interval QP ramp. The
source digest checks, local signature, stock restoration and archive
procedure remain unchanged. All clients must stay disconnected.

For each codec, compare six hundred native 1080p60 detailed inputs
with (1) fixed QP 36, (2) base 36 and QP 40 for six inputs at startup
or a requested IDR, (3) the original B12 base with a four-QP reduction
after each six-input interval. H.264 descends 40, 36, 32, 28, 24;
HEVC descends 40, 36, 32, 30. The ramp starts on frame zero or a
requested IDR. It stops at the base floor. It changes no bitrate
property. The 16.946 Mbps budget and four credits stay unchanged.

Common queue barriers at potential changes keep previous output
drained in all arms. H.264 checks boundaries at ages 0, 6, 12, 18
and 24. HEVC checks ages 0, 6, 12 and 18. A complete ramp arm should
log 168 protected inputs and 34 changes for H.264, 126 and 27 for
HEVC. The report checks property ACKs, ramp configuration and
barriers against every submitted frame. The fixed moderate floor
tests startup independently of runtime property changes.

Do not classify a full stream below 59 average submissions/s as
complete pacing coverage. Common barriers add measurable overhead.
Even with incomplete pacing, independently decode any complete
stream and compare luma before selecting a candidate. The isolated
policy test verified the full ramp schedule, bounds and error latch.
Delayed mock capture exercised every barrier and both decoder paths,
including rejection of incorrect ramp settings and undrained queues.
Target kernel build and actual hardware results remain pending.

Build 23 stays installed. Intel remains preferred with AMD fallback.
Sidecar stays experimental, including at 720p. Keep the 20 Mbps client
setting unchanged.

## PF-06 B14 results and B15 floor bracket (2026-12-24)

B14 built and ran on kernel 7.3.9 (module srcversion
E42140120BA259A1EE972F3). Stock 126C975CE87957D83360B91 was restored.
Every one of the 561 submissions was reclaimed; 555 delivered an
encoded payload. Each of the six missing captures corresponds exactly
to a status-zero empty reply. No unexpected detach occurred during
the six sessions (the final detach accompanies deliberate restoration).
All property ACKs and capture-drained boundaries agree with the
requested settings. Replaying the original report gives identical
results.

| Codec | Floor policy | Ordered prefix | Opening bytes | Luma PSNR, first 75 pictures |
| --- | --- | --- | --- | --- |
| H.264 | Fixed 36 | 75/600 | 262167 | 27.057 dB |
| H.264 | 40x6 then 36 | 156/600 | 99198 | 26.349 dB |
| H.264 | 40x6 ramp to 24 | 79/600 | 99198 | 27.473 dB |
| HEVC | Fixed 36 | 75/600 | 273390 | 25.656 dB |
| HEVC | 40x6 then 36 | 79/600 | 105346 | 24.831 dB |
| HEVC | 40x6 ramp to 30 | 79/600 | 105346 | 25.894 dB |

The native FFmpeg comparison uses only the first 75 contiguous
pictures in each capture (all six decode without errors).
B13 fixed-40 references on that exact prefix scored 23.832 dB H.264
and 22.967 dB HEVC. These are synthetic luma measures, not phone
quality or full-stream validation.

The fixed-36 arms both miss input 75, two inputs after the first
requested IDR (73); the 40x6-to-36 H.264 arm misses input 156
following the scene-cut IDR (150); the corresponding HEVC arm
and both four-step ramps miss input 79 at the second guard release
(73 + 6). In the H.264 and HEVC ramp arms, capture 6 is still
108555 / 131171 bytes respectively, as in B13. Thus a gentler
floor reduction is not sufficient. The failure with a fixed floor
also shows that a runtime property update is not necessary for
the empty reply. Pressure after IDR, not just an enormous initial
IDR, remains a hypothesis. The exact internal firmware mechanism
is unknown.

### B15

Reuse the byte-identical B14 temporary driver patches and native
bridge. Do not introduce new kernel properties. Run ten 600-picture
1080p60 SDR 8-bit 4:2:0 arms at the same 16.946 Mbps encoder budget,
four credits, detailed content, cut detector and seven IDRs. For
each codec run fixed floors 40 (control), 39, 38 and 37, then base
36 with a 24-input floor-40 guard and no ramp. This brackets the
minimum stable fixed floor and tests whether an additional 18 frames
of guard time after an IDR allow a return to 36. A complete guarded
run must show 168 protected inputs and 13 successful property changes.
Use common capture-drained barriers only at the IDR and age 24
for both codecs and all arms. This removes unnecessary intermediate
barriers from B14; it is a deliberate pacing change, so the QP40
control is repeated.

Native mock transport and both report/decode paths passed all ten
arms, with average simulated submission rates above 59 fps.
The validator rejects shifted or failed ACKs, an incorrect ramp
setting and a capture still outstanding at release. B14 report
replay is unchanged. Actual hardware results remain pending.
A short successful arm is only a candidate for a longer, repeated
realistic workload, not a production encoder profile. If none
improves on fixed 40, investigate the post-IDR rate budget/pacing
rather than continuing arbitrary floor reductions. Keep all clients
disconnected, verify stock restoration and upload the complete tar.gz.

Production remains Build 23 with Intel first and AMD fallback.
Sidecar stays experimental. Keep the 20 Mbps client network setting.

## PF-06 B15 interrupted by a device detach (2026-12-24)

B15 compiled the exact B14 driver srcversion E42140120BA259A1EE972F3.
The first arm was H.264 fixed QP 40, the known complete B13 reference.
At 02:32:10.269 +0100, the floor configuration and session open
were acknowledged. At 02:32:10.393, the kernel reported frame 0
not taken (-ENODEV), followed by an unexpected Sidecar detach.
Inputs 1 and 2 returned the same error. The user-space probe
received no CAPTURE payload, poll and close returned -19, and the
guard stopped before running any further arm. The driver's close
summary reported zero replies, zero empty replies and zero
encoder-status errors. The driver was deliberately removed during
restoration; the original module returned, and the encoder attached
at 02:32:14.099. Stock srcversion 126C975CE87957D83360B91,
original device inventory and zero Punktfunk sessions were confirmed.

This is an interrupted transport experiment, not a new QP40
rate-control failure. No new bracket result can be inferred. B7
720p live testing previously logged the same frame 0–2 ENODEV
sequence and unexpected detach, followed by a new Apple 05ac:9312
USB enumeration through apple_t2_vhci_hcd. B15 used the same
temporary module that completed B14 sessions, so these data alone
do not implicate the guard or ramp. The underlying cause is unknown.

Before reboot, module switches or further Sidecar tests, collect
the broad kernel journal around 02:32:10 +0100 using
pf06-sidecar-detach-collect.sh. The old filtered collector omitted
unrelated USB-core/bridge/power messages that may explain the
detach. Capture the whole two-minute window, relevant previous-day
transport messages and current read-only sysfs topology/power/module
state. No hub reset, driver change, USB payload trace, reboot or
runtime power change is performed. The collector packs a tar.gz.
A local journal fixture verified archive creation and serial
redaction; the actual event journal remains to be collected.
Do not auto-retry the failed B15 arm. Inspect the broader evidence
before deciding whether a clean boot and single instrumented retry
are appropriate. Production Build 23 remains Intel first, AMD fallback.

## PF-06 detach evidence and traced B15 retry (2026-12-24)

The wider journal confirms USB-core disconnect of bus/port 9-11
at 02:32:10.390499 +0100, prior to frame 0 ENODEV at
02:32:10.393442. Only Sidecar disappears in the two-minute window.
The same internal VHCI port enumerates a new high-speed device
number 11 at 02:32:13.949461, with the same Apple 05ac:9312 ID and
bcdDevice 2.01, followed by the driver's attach. No host suspend,
other T2 device disconnect or controller reset is recorded in that
window. The earlier B7 failure at 15:55:38 on Dec 23 likewise
shows the USB disconnect before the three frame failures.
Other historical disconnects span different boots and should not
all be classified as encoder faults.

Recovered stock Sidecar is idle; the device reports 480 Mbit/s
USB speed, authorized=1, power/control=on, runtime_status=active,
runtime_suspended_time=0. These are post-event observations, not
a recording of the device's power state at the original failure.
They provide no basis for changing autosuspend, resetting the hub
or altering the T2 bridge blindly.

The KaiT2en-Fedora pinned source 1a4aa1c contains an existing
dynamic-debug callsite in
modules/apple-t2-bridge/drivers/usb/host/apple-t2-vhci.c:
bce_vhci_handle_system_event logs firmware port-change
messages, including the port, connected/disconnected label,
status and raw param2. bce_vhci_hub_control also logs selected
reset, suspend and resume requests. The running module is not
assumed to be byte-identical to this source: require matching
runtime debug callsites before using the trace.

Run pf06-sidecar-b15-traced.sh once while the restored stock
device is idle and stable. The wrapper checks ten seconds of idle
USB identity, verifies a pinned B15 launcher, enables only the
selected VHCI dynamic-debug print flags, then invokes the
unchanged B15 test with its existing module restoration and abort
on ENODEV. No bridge module is rebuilt, reloaded or reset.
Do not reboot first: this retains the currently recovered state
for one monitored retry. The wrapper restores its original print
flags, checks readback and creates one outer tar.gz containing
the B15 archive, full bounded kernel trace and selected debug
callsite snapshots. No automatic retry, no USB payload capture.
If the firmware callsite is missing, stop before testing.
The wrapper was syntax-checked and exercised with local mock
dynamic-debug, USB, journal and B15 success/failure fixtures.
Actual dynamic-debug availability and hardware results remain
pending. A completed B15 run narrows QP candidates, but does not
prove the intermittent detach is eliminated. If detachment
recurs, use the traced port event and any hub request to locate
the next diagnostic step instead of repeated encoding attempts.

Production remains Build 23, Intel preferred and AMD fallback.
T2 Sidecar stays experimental. Keep the 20 Mbps client setting.

## PF-06 traced B15 results and B16 queue comparison (2026-12-24)

The traced retry contains one ten-case run. The separate transport
archive is a byte-identical copy. All 4,207 inputs were reclaimed.
Each of the four missing pictures matched a status-zero, zero-byte
T2 reply. The driver and all seven selected trace sites returned to
their original state. USB port 11 kept device number 11. The two
driver detach/attach pairs align with the module switches. There was
no USB disconnect on this retry. The earlier detach is unresolved.

Native FFmpeg independently decoded all six complete 1920×1080
SDR 8-bit 4:2:0 streams, 600 pictures each. All six have IDRs at
0, 73, 150, 263, 300, 420, 450 and 503. The encoder added frame 420.
The rates below use submission time. Y-PSNR measures synthetic luma.

| QP floor | H.264 fps | Mbps | Y-PSNR dB | HEVC fps | Mbps | Y-PSNR dB |
| --- | --- | --- | --- | --- | --- | --- |
| 40 | 59.15 | 8.435 | 23.784 | 59.15 | 10.023 | 22.720 |
| 39 | 59.36 | 9.372 | 24.499 | 59.16 | 10.859 | 22.961 |
| 38 | 59.32 | 10.542 | 25.323 | 59.18 | 11.501 | 23.514 |

Both fixed-37 runs missed input 75, two pictures after IDR 73.
With a 24-picture floor of 40 followed by 36, H.264 missed input
421 after automatic IDR 420. HEVC missed input 24 when the first
guard ended. The timing alone cannot identify the firmware cause.
Floor 38 gave the highest luma score among complete runs on each
codec. Its submit-to-capture p95 was 22.505 ms for H.264 and
24.621 ms for HEVC. Phone quality and end-to-end latency remain open.

### B16

Run `pf06-sidecar-b16.sh --temporary-module` once with the host running
and all clients disconnected. The default option only checks the build.
B16 keeps the same temporary driver patches, Build 23 native bridge,
16.946 Mbps encoder budget, four credits and fixed minimum QP of 38.
Each codec runs 1,800 pictures per mode at a 60 fps target. The
comparison reverses the mode order for HEVC.

- Barrier mode waits for all pending captures before each keyframe
  request and 24 inputs later, including the opening interval.
- Queued mode removes those waits. Both modes still drain at the end.
  The trace counts requests made with earlier captures pending.
  Zero such requests in queued mode or a rate below 59 fps leaves
  coverage incomplete. Each full run must cover 11 detected cuts,
  nine scheduled requests and an opening IDR. Extra IDRs are reported.

The test checks USB identity, traces selected VHCI port events and
stops on a device fault without a reset or automatic retry. Check
`RESTORED=yes`, `TRACE_RESTORED=yes` and `USB_IDENTITY=unchanged`.
Share the single B16 transport tar.gz even on failure or pending
software decode. The archive includes the queue traces and streams.

Local simulated V4L2 runs exercised both modes and both codecs.
A simulated disconnect stopped the matrix and preserved the archive.
Hardware validation remains pending. Build 23 retains Intel first,
AMD fallback and experimental Sidecar. Keep the client at 20 Mbps.

## PF-06 B16 results and B17 isolated live candidate (2026-12-24)

B16 completed all 7,200 submissions and matched captures, no empty
replies, missing images, stalls or timestamp errors. Independent
FFmpeg 7.1.6 decoded all four streams and the bitstream IDR indexes
matched all requested recovery pictures. All 80 requested recovery
IDRs and 4 opening IDRs are present; 12 additional automatic IDRs
were observed. Stock, trace flags and USB identity were restored.
No USB-core disconnect was recorded. The intermittent detach remains
unresolved.

| Codec/mode | fps | Mbps | p50 ms | p95 ms | Luma PSNR dB |
| --- | --- | --- | --- | --- | --- |
| H.264 barrier | 59.44 | 10.586 | 21.046 | 22.691 | 25.325 |
| H.264 queued | 59.58 | 10.616 | 21.080 | 22.626 | 25.322 |
| HEVC queued | 59.59 | 11.576 | 21.817 | 24.600 | 23.468 |
| HEVC barrier | 59.27 | 11.512 | 21.736 | 24.617 | 23.467 |

QP 38 is a candidate for actual game capture. Queued requests worked
with earlier captures pending (12/20 H.264, 17/20 HEVC). Neither run
reached four outstanding captures. The synthetic data do not prove
real game quality or complete end-to-end throughput.

B17 permits exactly 1920x1080 at 60 Hz, 8-bit SDR 4:2:0 and
16.946 Mbps encoder budget, only when the dedicated
PUNKTFUNK_KAIT2EN_SIDECAR_QP38_TEST=1 flag is set and the temporary
module source version is E42140120BA259A1EE972F3. Existing explicit
Sidecar selection and all RGB, SDR and format restrictions remain.
The test launcher must verify the root-only floor=38, guard=0,
guard length=0 and ramp=0 parameters before and after sessions.
On an encoder reset request the test latches out further Sidecar
opens for that host process. The existing fallback stays available.
No permanent module installation, no change to normal Intel-first
selection and no lower-QP experimentation. The existing (non-B17)
eligibility envelope remains unchanged. Live validation is pending:
compare HEVC then H.264 at the same 20 Mbps client setting with
motion, detail and scene transitions. Restore stock and remove the
temporary host override even on failure.

### Running B17

Use Build 24 from CI run 51600935565 (host source commit
3bd61bf0362e07e6717b76bbe9b6728d5ed29df7). The installer verifies
the exact successful CI run, artifact provenance, SHA256 and
package release before installation. Build 23 rollback is retained.
Run `pf06-sidecar-b17-live.sh --temporary-module` with the host
running and no clients. The launcher downloads the exact B16
helper and patch hashes, compiles and signs only the disposable
module, verifies root parameter readback and temporarily opts the
host into the guarded test. Use one Honor Magic 6 Pro for both
HEVC and H.264 cases (in that order), 1080p60, fixed 20 Mbps, no
HDR, 10-bit SDR or 4:4:4. Include at least 90 seconds of motion in
each two-minute case. The verification checks one expected open
and close, at least 1800 matched pictures, bounded pending output,
no empty/error firmware replies, no fallback or reset, and the
kernel floor/guard/ramp ACKs. Stop after any failed case. Capture
screenshots during motion. The final trap restores the stock
module and port trace before restarting the original host. Upload
the installer and B17 live tar.gz archives. Syntax checks, nine
live-verifier fixtures, seven installer-metadata fixtures and
three cleanup-order/archive fixtures passed locally; actual
compiled host and device validation remain pending.

## PF-06 B17 live results and B18 rate-control diagnostic (2026-12-24)

Build 24 installed successfully. Both actual 1080p60 sessions used
Sidecar and the exact 16.946 Mbps encoder budget, QP38 with no guard.
HEVC submitted/collected 11,084/11,084 in about 203 s; H.264
8,283/8,283 in about 155 s. Firmware reply counts agree, zero empty
replies, errors, resets or outstanding captures. All transmitted
source AUs are accounted for except one HEVC AU between collection
and stream shutdown (host sent 11,083). The stock driver, trace flags,
USB identity and host variables returned to their original state.
The Sidecar on VHCI port 11 did not detach. The two disconnect
messages are for a different USB path (1-4.3).

| Codec | Average capture submissions/s | Approx. host egress Mbps | Median window encoder-age p50 |
| --- | --- | --- | --- |
| HEVC | 54.6 | 3.14 | 42.67 ms |
| H.264 | 53.6 | 4.04 | 41.98 ms |

Egress is weighted from rounded two-second host TX telemetry, not
the raw T2 bitstream bitrate. Lower rates also occur during high
source cadence, not just static screens. ABR stayed at 20 Mbps and
host send-queue drops stayed at zero; some client losses occurred
late in both sessions. Both phone quality notes report blurry/foggy
picture. QP38 is a stability reference and fails the visual-quality
goal. It is not ready for production. B17 establishes real-game
transport only; live end-to-end latency and quality remain open.

### B18

Keep Build 24 and normal Intel-first policy. Use the unchanged B16
native probe at 1080p60, 1,800 detailed pictures, four credits, queued
cut/IDR recovery and 16.946 Mbps encoder budget. Eight arms compare,
for each codec, QP38 reference, QP34 with RealTime enabled, QP34
with RealTime disabled, then QP34 with RealTime enabled plus a
separate DataRateLimits request. The latter is a property-list
array of 264781 bytes and 0.125 seconds. This is a hypothesis based
on the VideoToolbox property contract; the Sidecar firmware may
reject or ignore it. No bitrate is raised and no QP changes occur
inside a run. The aim is to distinguish encoder deadline pressure
from short-term output-rate pressure while permitting better quality.

The temporary patch extends the plist writer with a bounded two-item
array. The new keys are sampled before open; the rate limit is sent
in a separate transaction and must receive a successful ACK before
starting. No permanent DKMS or host changes. An ACK does not prove
enforcement. The report measures access-unit bytes in 125 ms PTS
windows as a proxy and one-second rates; compare full native-decoded
pictures and luma PSNR with the reference. Report partial streams,
do not classify them as successful. If a property is rejected, stop
further arms and restore before reviewing completed cases. Stop
immediately on device/queue faults. Ordinary synthetic gaps can
continue only after clean close. Keep all clients disconnected.

Local tests compiled the exact probe and reproduced the 11-cut
detector. The actual patched plist writer decoded via Python
plistlib with correct bytes/real values, including a short-buffer
failure and multiple array entries. The rate-window fixture detects
an over-limit burst. Shell syntax and patch/digest checks passed.
Target kernel compilation, firmware support and results remain
pending. No new RPM build is needed. Do not set the B17 live flag
with this module.

## Build 26 staging (2026-12-30)

Preserve Build 25 (7a9e015) on its development branch. Merge the
upstream snapshot 422854fb0839 on a separate staging branch. The
PSR V5 internal-panel regression passed on kernel 7.3.11; repeat
the docked and undocked tests after the merge. Keep Intel as the
primary encoder, AMD as automatic fallback, and T2 Sidecar opt-in.

Build 25 Sidecar HEVC live telemetry showed low network egress, but
the tester clarified that the reported quality difference may have
been influenced by the Android bitrate overlay. Do not classify this
as proven visual degradation or assume a hard encoder throughput
limit. Keep the existing guarded Sidecar configuration for the sync.
Perform a matched 1080p60, fixed 20 Mbps comparison with decoded
quality, raw AU bytes, peak packet sizes, cadence, latency and skips.
Report unavailable QP or quality measurements explicitly.


## Build 29 live baseline (2026-12-30)

Build 29 (73368a7, kernel 7.3.11-300.fc45) is installed and accepted
as the working baseline. Keep the staging branch and Build 25
rollback. Six 1080p60 SDR8 sessions used Intel VAAPI, HEVC and
H.264, both Android clients, including overlapping sessions.
Intel health passed, AMD was not probed; the host did not restart.
Internal-panel power, 3072x1920/200% scale restoration and EIS/audio
cleanup were observed. The user reported no regression. Network
loss occurred on the shared Honor Magic 6 Pro mobile hotspot;
the user attributes the drops to that topology. Do not treat
these losses as evidence of encoder failure or a clean network pass.
Docked restoration, PyroWave and HDR/Main10 are deferred at the
user's request, not newly verified. Other untested modes are
provisionally accepted, not claimed as hardware passes.

The longer Honor HEVC record contains 5869 sent frames (1037
repeats), 16.47 Mbps video UDP payload including parity/headers,
median/p95 encoder age 5.03/6.12 ms over 119.74 s from record start.
The longer H.264 record contains 8026 sent frames (110 repeats),
12.40 Mbps video wire rate and median/p95 encoder age 5.28/6.64 ms
over 140.39 s. Workloads differ; these are not matched quality
or raw encoder bitrate measurements.

## PF-06 Build 29 HEVC comparison

Earlier Build 25 HEVC accounted for 8354/8354 pictures at QP34,
no empty replies. H.264 had six empty firmware replies and hit the
existing skip safety latch; do not repeat that H.264 arm or loosen
the guard. Compare one Intel control against one explicitly opted-in
Sidecar HEVC session, same Honor, same 1080p60/20 Mbps SDR8 normal
display mode, same detailed moving scene. Hide the bitrate overlay
when judging image quality. Keep network conditions unchanged;
if possible wait for a stable network, but retain loss telemetry.

Run `pf06-sidecar-b29-hevc-ab.sh --temporary-module` at script
commit 39e7ff29bd83963e3c9e0b974aba436657aa4521. It checks the Intel
control before switching anything, pins the existing B24 R2 module
and B25 guard, changes only the temporary Sidecar opt-in, then
restores stock/trace/host. No new RPM, no permanent policy change,
no H.264, no new display-mode tests. It collects phase-separated
PFAR records and journals in a tar.gz, including partial records
on failure. Frame records expose wire bytes and measured timing,
not raw AU bytes or objective source/decoded quality; collect
comparable screenshots for subjective review. Raw AU instrumentation
and a controlled source comparison remain separate work if needed.

Shell syntax and nine log/record verifier fixtures passed locally,
including Intel render-node mismatch, Sidecar fallback rejection,
capability-probe exclusion, and missing/multiple PFAR sessions.
The live matched comparison remains pending.
