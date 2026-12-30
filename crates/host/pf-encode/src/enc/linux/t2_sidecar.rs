//! Apple T2 Sidecar V4L2 M2M session: isolated self-test and opt-in live transport.
//! The C bridge uses the target kernel UAPI. Rust owns the handle and detached packets.

use anyhow::{Context, Result, bail, ensure};
use std::{
    collections::BTreeMap,
    ffi::{CString, c_void},
    fs::{self, OpenOptions},
    io::{self, Write},
    os::unix::{ffi::OsStrExt, fs::FileTypeExt},
    path::{Path, PathBuf},
    ptr::NonNull,
    time::{Duration, Instant},
};

unsafe extern "C" {
    fn pf_t2_open(
        path: *const libc::c_char,
        codec: libc::c_uint,
        width: libc::c_uint,
        height: libc::c_uint,
        fps: libc::c_uint,
        bitrate: libc::c_uint,
        out: *mut *mut c_void,
    ) -> libc::c_int;
    fn pf_t2_packet_capacity(handle: *mut c_void) -> usize;
    fn pf_t2_credit(handle: *mut c_void) -> libc::c_uint;
    fn pf_t2_submit(
        handle: *mut c_void,
        input: *const u8,
        len: usize,
        tag: u64,
        force: libc::c_int,
    ) -> libc::c_int;
    fn pf_t2_poll(
        handle: *mut c_void,
        dst: *mut u8,
        capacity: usize,
        len: *mut usize,
        tag: *mut u64,
        key: *mut libc::c_int,
        allow_empty: libc::c_int,
    ) -> libc::c_int;
    fn pf_t2_stop(handle: *mut c_void) -> libc::c_int;
    fn pf_t2_close(handle: *mut c_void) -> libc::c_int;
}

fn status(rc: i32, op: &'static str) -> Result<i32> {
    if rc < 0 {
        return Err(io::Error::from_raw_os_error(-rc)).context(op);
    }
    Ok(rc)
}

fn sidecar_identity(name: &str, driver: Option<&str>) -> bool {
    matches!(name.trim(), "t2-sidecar" | "Apple T2 Sidecar Encoder")
        && driver.is_none_or(|d| d == "t2-sidecar")
}

pub(crate) fn discover() -> Result<PathBuf> {
    let mut candidates = Vec::new();
    for entry in fs::read_dir("/sys/class/video4linux").context("enumerate V4L2 devices")? {
        let entry = entry?;
        let base = entry.file_name();
        let Some(number) = base.to_str().and_then(|s| s.strip_prefix("video")) else {
            continue;
        };
        if number.is_empty() || !number.bytes().all(|b| b.is_ascii_digit()) {
            continue;
        }
        let name = fs::read_to_string(entry.path().join("name")).unwrap_or_default();
        let driver = fs::read_link(entry.path().join("device/driver"))
            .ok()
            .and_then(|p| p.file_name().map(|n| n.to_string_lossy().into_owned()));
        let node = Path::new("/dev").join(base);
        if sidecar_identity(&name, driver.as_deref())
            && fs::metadata(&node).is_ok_and(|m| m.file_type().is_char_device())
        {
            candidates.push(node);
        }
    }
    ensure!(candidates.len() == 1, "expected exactly one Sidecar node, found {candidates:?}");
    Ok(candidates.remove(0))
}

struct Packet {
    data: Vec<u8>,
    pts_ns: u64,
    keyframe: bool,
}

enum Completion {
    Picture(Packet),
    Skipped(u64),
}

struct Sidecar {
    handle: Option<NonNull<c_void>>,
    input_size: usize,
    packet: Vec<u8>,
    pending: BTreeMap<u64, u64>,
    credit: usize,
    last_tag: u64,
    eos: bool,
    allow_empty: bool,
}

impl Sidecar {
    fn open_node(path: &Path, codec: u32, width: u32, height: u32, fps: u32, bitrate: u32) -> Result<Self> {
        let name = CString::new(path.as_os_str().as_bytes()).context("Sidecar device path")?;
        let mut raw = std::ptr::null_mut();
        // SAFETY: path is NUL-terminated and out is a valid pointer; the bridge checks identity
        // and initializes the handle only on success.
        status(unsafe { pf_t2_open(name.as_ptr(), codec, width, height, fps, bitrate, &mut raw) }, "open Sidecar V4L2 session")?;
        let handle = NonNull::new(raw).context("Sidecar returned a null handle")?;
        let mut session = Self {
            handle: Some(handle),
            input_size: width as usize * height as usize * 3 / 2,
            packet: Vec::new(),
            pending: BTreeMap::new(),
            credit: 0,
            last_tag: 0,
            eos: false,
            allow_empty: false,
        };
        // SAFETY: owned live handle; read-only queries.
        let (capacity, credit) = unsafe {
            (pf_t2_packet_capacity(handle.as_ptr()), pf_t2_credit(handle.as_ptr()))
        };
        ensure!((1..=32 * 1024 * 1024).contains(&capacity) && (1..=4).contains(&credit),
            "invalid Sidecar capacity or credits");
        session.packet.resize(capacity, 0);
        session.credit = credit as usize;
        Ok(session)
    }

    fn raw(&self) -> *mut c_void {
        self.handle.expect("live Sidecar session").as_ptr()
    }

    fn submit(&mut self, input: &[u8], pts_ns: u64, force: bool) -> Result<bool> {
        ensure!(input.len() == self.input_size, "invalid NV12 input length");
        let tag = pts_ns / 1000;
        ensure!(tag > self.last_tag, "Sidecar timestamp must strictly increase at microsecond precision");
        // SAFETY: live exclusive handle and valid input slice; C copies before returning.
        let rc = unsafe { pf_t2_submit(self.raw(), input.as_ptr(), input.len(), tag, if force { 1 } else { 0 }) };
        if rc == -libc::EAGAIN {
            return Ok(false);
        }
        status(rc, "submit Sidecar NV12 frame")?;
        self.pending.insert(tag, pts_ns);
        self.last_tag = tag;
        Ok(true)
    }

    fn poll_completion(&mut self) -> Result<Option<Completion>> {
        let (mut len, mut tag, mut key) = (0, 0, 0);
        // SAFETY: the handle is live and exclusive; the output slice and scalar pointers are
        // valid for the call. The bridge detaches bytes before requeueing the capture buffer.
        let rc = unsafe {
            pf_t2_poll(self.raw(), self.packet.as_mut_ptr(), self.packet.len(), &mut len, &mut tag, &mut key, i32::from(self.allow_empty))
        };
        match status(rc, "poll Sidecar output")? {
            0 => Ok(None),
            1 => {
                ensure!(len > 0 && len <= self.packet.len(), "invalid Sidecar packet length");
                let pts_ns = self.pending.remove(&tag).context("unmatched Sidecar timestamp")?;
                Ok(Some(Completion::Picture(Packet { data: self.packet[..len].to_vec(), pts_ns, keyframe: key != 0 })))
            }
            2 => {
                ensure!(self.pending.is_empty(), "Sidecar EOS with missing frames");
                self.eos = true;
                Ok(None)
            }
            3 => {
                ensure!(self.allow_empty && len == 0 && key == 0, "invalid Sidecar skip");
                let pts_ns = self.pending.remove(&tag).context("unmatched Sidecar skip timestamp")?;
                Ok(Some(Completion::Skipped(pts_ns)))
            }
            rc => bail!("unexpected Sidecar poll status {rc}"),
        }
    }

    fn poll(&mut self) -> Result<Option<Packet>> {
        match self.poll_completion()? {
            Some(Completion::Picture(packet)) => Ok(Some(packet)),
            Some(Completion::Skipped(_)) => bail!("Sidecar skip in strict self-test"),
            None => Ok(None),
        }
    }

    fn stop(&mut self) -> Result<bool> {
        // SAFETY: live exclusive handle. EAGAIN means raw/output ownership has not settled.
        let rc = unsafe { pf_t2_stop(self.raw()) };
        if rc == -libc::EAGAIN {
            return Ok(false);
        }
        status(rc, "drain Sidecar session")?;
        Ok(true)
    }

    fn close(mut self) -> Result<()> {
        let handle = self.handle.take().context("Sidecar already closed")?;
        // SAFETY: consume the only handle; Drop cannot close it again.
        status(unsafe { pf_t2_close(handle.as_ptr()) }, "close Sidecar queues")?;
        Ok(())
    }
}

impl Drop for Sidecar {
    fn drop(&mut self) {
        if let Some(handle) = self.handle.take() {
            // SAFETY: release our sole handle, including partially initialized streams.
            unsafe { pf_t2_close(handle.as_ptr()) };
        }
    }
}

const WIDTH: usize = 1920;
const HEIGHT: usize = 1080;
const FRAMES: usize = 180;
const FORCE: usize = 73;
const PERIOD: Duration = Duration::from_nanos(1_000_000_000 / 60);

fn pts(frame: usize) -> u64 {
    1_000_000_000 + frame as u64 * 1_000_000_000 / 60
}

// Same heavy moving bars and chroma as the successful PF06 B3/B4 hardware probe.
fn pattern(nv12: &mut [u8], frame: usize) {
    let (y, uv) = nv12.split_at_mut(WIDTH * HEIGHT);
    for (row, line) in y.chunks_exact_mut(WIDTH).enumerate() {
        let mut x = 0;
        while x < WIDTH {
            let bx = x + frame * 7;
            let end = (x + 48 - bx % 48).min(WIDTH);
            let color = if ((bx / 48 + row / 32) & 1) != 0 { 188 } else { 48 };
            line[x..end].fill(color);
            x = end;
        }
    }
    let mut chroma = [0u8; WIDTH];
    for (pair, px) in chroma.chunks_exact_mut(2).enumerate() {
        px[1] = (176 - (frame * 2 + pair / 2) % 80) as u8;
    }
    for (row, line) in uv.chunks_exact_mut(WIDTH).enumerate() {
        let u = (80 + (frame * 3 + row) % 80) as u8;
        for px in chroma.chunks_exact_mut(2) {
            px[0] = u;
        }
        line.copy_from_slice(&chroma);
    }
}

/// Isolated native transport check. No capture, host startup, resolver or settings changes.
pub fn kait2en_sidecar_selftest(profile: &str, output: &str) -> Result<()> {
    let codec = match profile {
        "h264" => 1,
        "hevc" => 2,
        _ => bail!("Sidecar self-test supports only h264 and hevc (8-bit NV12)"),
    };
    let node = discover()?;
    println!("PF06-NATIVE opening {} {profile} 1920x1080@60 20Mbps", node.display());
    let mut session = Sidecar::open_node(&node, codec, WIDTH as u32, HEIGHT as u32, 60, 20_000_000)?;
    let mut out = OpenOptions::new().write(true).create_new(true).open(output)
        .context("create synthetic bitstream (will not overwrite)")?;
    let mut input = vec![0; WIDTH * HEIGHT * 3 / 2];
    let (mut sent, mut matched, mut bytes) = (0, 0, 0);
    let mut prepared = false;
    let started = Instant::now();
    let mut next = started;
    let mut progress = started;
    while matched < FRAMES {
        while let Some(packet) = session.poll()? {
            ensure!(packet.pts_ns == pts(matched), "Sidecar output order mismatch at frame {matched}");
            if matched == 0 || matched == FORCE {
                ensure!(packet.keyframe, "missing Sidecar keyframe at frame {matched}");
                println!("PF06-NATIVE keyframe frame={matched}");
            }
            out.write_all(&packet.data)?;
            bytes += packet.data.len();
            matched += 1;
            progress = Instant::now();
        }
        let now = Instant::now();
        ensure!(now.duration_since(started) < Duration::from_secs(15)
            && now.duration_since(progress) < Duration::from_secs(2),
            "Sidecar stalled: submitted={sent} matched={matched}");
        if sent < FRAMES && session.pending.len() < session.credit && now >= next {
            if !prepared {
                pattern(&mut input, sent);
                prepared = true;
            }
            if session.submit(&input, pts(sent), sent == FORCE)? {
                sent += 1;
                prepared = false;
                next = now + PERIOD;
            }
        }
        std::thread::sleep(Duration::from_micros(200));
    }
    ensure!(sent == FRAMES, "Sidecar returned excess packets");
    let draining = Instant::now();
    loop {
        ensure!(draining.elapsed() < Duration::from_secs(2), "Sidecar STOP timeout");
        if session.stop()? {
            break;
        }
        ensure!(session.poll()?.is_none(), "unexpected Sidecar output during STOP");
        std::thread::sleep(Duration::from_micros(200));
    }
    while !session.eos {
        ensure!(draining.elapsed() < Duration::from_secs(2), "Sidecar LAST timeout");
        ensure!(session.poll()?.is_none(), "unexpected Sidecar output during drain");
        std::thread::sleep(Duration::from_micros(200));
    }
    out.flush()?;
    session.close()?;
    println!("PF06-NATIVE PASS codec={profile} submitted={sent} matched={matched} bytes={bytes} forced_keyframe=true elapsed_ms={:.3}",
        started.elapsed().as_secs_f64() * 1000.0);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kait2en_selftest_sidecar_identity() {
        assert!(sidecar_identity("t2-sidecar\n", Some("t2-sidecar")));
        assert!(sidecar_identity("Apple T2 Sidecar Encoder", None));
        assert!(!sidecar_identity("apple-ave-enc", None));
        assert!(!sidecar_identity("FaceTime HD Camera", Some("uvcvideo")));
        assert!(!sidecar_identity("t2-sidecar", Some("uvcvideo")));
    }

    #[test]
    fn kait2en_selftest_sidecar_rejects_non_encoder() {
        assert!(Sidecar::open_node(Path::new("/dev/null"), 1, 1920, 1080, 60, 20_000_000).is_err());
    }

    #[test]
    fn kait2en_selftest_sidecar_timestamp_pattern() {
        assert!((1..FRAMES).all(|i| pts(i) / 1000 > pts(i - 1) / 1000));
        let mut input = vec![0; WIDTH * HEIGHT * 3 / 2];
        pattern(&mut input, 0);
        assert_eq!(&input[..48], &[48u8; 48]);
        assert_eq!(input[48], 188);
        assert_eq!(&input[WIDTH * HEIGHT..WIDTH * HEIGHT + 6], &[80, 176, 80, 176, 80, 175]);
    }
}

// Live Sidecar encoder: CPU RGB -> studio-range BT.709 NV12, then V4L2.
use crate::{Codec, EncodeCompletion, EncodedFrame, Encoder, OpenParams};
use pf_frame::{CapturedFrame, FramePayload, PixelFormat};
use std::{
    collections::{BTreeSet, VecDeque},
    sync::atomic::{AtomicBool, Ordering},
};

// SAFETY: Sidecar owns one fd, its MMAPs and queue state. All calls take exclusive
// ownership or &mut self; the bridge starts no threads and has no thread-local state.
unsafe impl Send for Sidecar {}

static LIVE_BUSY: AtomicBool = AtomicBool::new(false);
static QP38_TEST_FAILED: AtomicBool = AtomicBool::new(false);
static B25_TEST_FAILED: AtomicBool = AtomicBool::new(false);

const B25_TEST_MODULE: &str = "8977AEC5928261484B07C8E";

pub(crate) fn b25_test_requested() -> bool {
    std::env::var_os("PUNKTFUNK_KAIT2EN_SIDECAR_B25_TEST").as_deref()
        == Some(std::ffi::OsStr::new("1"))
}

fn b25_module_matches() -> bool {
    fs::read_to_string("/sys/module/t2_sidecar/srcversion")
        .is_ok_and(|s| s.trim() == B25_TEST_MODULE)
        && Path::new("/sys/module/t2_sidecar/parameters/pf06_report_empty").exists()
}

// The launcher verifies the root-only module parameters. Firmware skips are
// accepted only in this exact diagnostic profile, never on a stock driver.
const SKIP_WINDOW: usize = 120;
const SKIP_MAX: usize = 5;
const SKIP_RUN_MAX: usize = 2;

#[derive(Default)]
struct SkipBudget {
    window: VecDeque<bool>,
    skips: usize,
    run: usize,
}

impl SkipBudget {
    fn record(&mut self, skipped: bool) -> Result<()> {
        if self.window.len() == SKIP_WINDOW && self.window.pop_front() == Some(true) {
            self.skips -= 1;
        }
        self.window.push_back(skipped);
        if skipped {
            self.skips += 1;
            self.run += 1;
        } else {
            self.run = 0;
        }
        ensure!(self.run <= SKIP_RUN_MAX && self.skips <= SKIP_MAX,
            "Sidecar firmware skip budget exceeded (run={}, recent={})", self.run, self.skips);
        Ok(())
    }
}

// Sample the same 64×36 luma grid as the hardware diagnostic. Limit
// scene-triggered keyframes to one per 30 accepted inputs.
#[derive(Default)]
struct SceneDetector {
    previous: Vec<u8>,
    last_key_request: u64,
}

impl SceneDetector {
    fn detect(&self, nv12: &[u8], submitted: u64) -> (Vec<u8>, bool) {
        let mut sample = Vec::with_capacity(64 * 36);
        for y in (15..1080).step_by(30) {
            for x in (15..1920).step_by(30) {
                sample.push(nv12[y * 1920 + x]);
            }
        }
        let cut = self.previous.len() == sample.len()
            && submitted.saturating_sub(self.last_key_request) >= 30
            && sample.iter().zip(&self.previous)
                .map(|(&a, &b)| usize::from(a.abs_diff(b))).sum::<usize>() >= 40 * sample.len();
        (sample, cut)
    }
}

// This profile is for the B17 temporary-module harness only. It is not
// a general relaxation of the existing Sidecar eligibility envelope.
const QP38_TEST_MODULE: &str = "E42140120BA259A1EE972F3";

fn qp38_test_requested() -> bool {
    std::env::var_os("PUNKTFUNK_KAIT2EN_SIDECAR_QP38_TEST").as_deref()
        == Some(std::ffi::OsStr::new("1"))
}

fn qp38_module_matches() -> bool {
    fs::read_to_string("/sys/module/t2_sidecar/srcversion")
        .is_ok_and(|s| s.trim() == QP38_TEST_MODULE)
        && Path::new("/sys/module/t2_sidecar/parameters/pf06_min_qp").exists()
}
// The temporary module's parameters are root-only. The B17 launcher
// checks the actual floor/guard/ramp readback before and after sessions.

struct LiveLease;
impl LiveLease {
    fn acquire() -> Result<Self> {
        ensure!(
            LIVE_BUSY.compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire).is_ok(),
            "another live Sidecar encoder is active"
        );
        Ok(Self)
    }
}
impl Drop for LiveLease {
    fn drop(&mut self) {
        LIVE_BUSY.store(false, Ordering::Release);
    }
}

// Validated B3/B4 modes and bitrate floors. The wire budget also covers FEC/audio,
// so the client's configured bitrate must be higher than the encoder floor.
fn live_eligible_for(p: &OpenParams, qp38_test: bool, module_matches: bool) -> bool {
    let floor = if qp38_test {
        if !module_matches || (p.width, p.height, p.fps, p.bitrate_bps)
            != (1920, 1080, 60, 16_946_000) {
            return false;
        }
        16_946_000
    } else {
        match (p.width, p.height, p.fps) {
            (1280, 720, 60) => 10_000_000,
            (1920, 1080, 60) => 20_000_000,
            _ => return false,
        }
    };
    matches!(p.codec, Codec::H264 | Codec::H265)
        && p.bit_depth == 8 && !p.hdr && !p.chroma.is_444() && !p.full_range
        && !p.cuda && !p.cursor_blend && !p.single_reference && p.bitrate_bps >= floor
        && p.bitrate_bps <= 100_000_000 && rgb_layout(p.format).is_some()
}

pub(crate) fn live_eligible(p: &OpenParams) -> bool {
    let qp38 = qp38_test_requested();
    let b25 = b25_test_requested();
    if qp38 && b25 { return false; }
    live_eligible_for(p, qp38 || b25,
        (qp38 && qp38_module_matches()) || (b25 && b25_module_matches()))
}

fn rgb_layout(format: PixelFormat) -> Option<(usize, usize, usize)> {
    match format {
        PixelFormat::Rgb => Some((3, 0, 2)),
        PixelFormat::Bgr => Some((3, 2, 0)),
        PixelFormat::Rgba | PixelFormat::Rgbx => Some((4, 0, 2)),
        PixelFormat::Bgra | PixelFormat::Bgrx => Some((4, 2, 0)),
        _ => None,
    }
}

// Integer BT.709 studio-range CSC, 2x2 chroma box filter. Coefficients are
// scaled by 256; rounding differs by at most one code from the float CSC.
fn rgb_nv12(input: &[u8], output: &mut [u8], w: usize, h: usize, format: PixelFormat) -> Result<()> {
    let (bpp, ri, bi) = rgb_layout(format).context("Sidecar requires packed RGB")?;
    ensure!(w > 0 && h > 0 && w % 2 == 0 && h % 2 == 0, "invalid Sidecar RGB geometry");
    let pixels = w.checked_mul(h).context("Sidecar RGB geometry overflow")?;
    ensure!(
        input.len() == pixels.checked_mul(bpp).context("Sidecar RGB size overflow")?
            && output.len() == pixels + pixels / 2,
        "invalid Sidecar RGB/NV12 payload size"
    );
    let (y, uv) = output.split_at_mut(pixels);
    let row_size = w * bpp;
    for (by, rows) in input.chunks_exact(row_size * 2).enumerate() {
        let (top, bottom) = rows.split_at(row_size);
        let (y0, y1) = y[by * w * 2..(by + 1) * w * 2].split_at_mut(w);
        let chroma = &mut uv[by * w..(by + 1) * w];
        for (bx, (a, b)) in top.chunks_exact(bpp * 2).zip(bottom.chunks_exact(bpp * 2)).enumerate() {
            let mut rs = 0;
            let mut gs = 0;
            let mut bs = 0;
            let mut lumas = [0u8; 4];
            for (i, pixel) in [a, &a[bpp..], b, &b[bpp..]].iter().enumerate() {
                let r = i32::from(pixel[ri]);
                let g = i32::from(pixel[1]);
                let b = i32::from(pixel[bi]);
                lumas[i] = (16 + ((47*r + 157*g + 16*b + 128) >> 8)).clamp(16,235) as u8;
                rs += r; gs += g; bs += b;
            }
            let x = bx * 2;
            y0[x..x+2].copy_from_slice(&lumas[..2]);
            y1[x..x+2].copy_from_slice(&lumas[2..]);
            chroma[x] = (128 + ((-26*rs - 86*gs + 112*bs + 512) >> 10)).clamp(16,240) as u8;
            chroma[x+1] = (128 + ((112*rs - 102*gs - 10*bs + 512) >> 10)).clamp(16,240) as u8;
        }
    }
    Ok(())
}

const LIVE_WAIT: Duration = Duration::from_millis(300);
const LIVE_READY_MAX: usize = 8;

fn check_required_keyframe(required: bool, keyframe: bool, skipped: bool) -> Result<()> {
    ensure!(!required || (!skipped && keyframe), "Sidecar required keyframe missing");
    Ok(())
}
// Limit the lifetime total, not just consecutive stalls after successful AUs.
const LIVE_RESET_MAX: u32 = 5;

fn live_stamp(elapsed: Duration) -> u64 {
    1_000_000_000 + elapsed.as_nanos() as u64
}

fn check_live_order(expected: Option<u64>, actual: u64) -> Result<()> {
    ensure!(expected == Some(actual),
        "Sidecar output order mismatch: expected_ns={expected:?} actual_ns={actual}");
    Ok(())
}

pub(crate) struct SidecarEncoder {
    session: Option<Sidecar>,
    node: PathBuf,
    params: OpenParams,
    nv12: Vec<u8>,
    ready: VecDeque<EncodeCompletion>,
    forced: BTreeSet<u64>,
    submitted: u64,
    collected: u64,
    epoch: Instant,
    total_submitted: u64,
    total_collected: u64,
    abandoned: u64,
    resets: u32,
    force_next: bool,
    block_poll: bool,
    next_submit: Option<Instant>,
    draining: bool,
    qp38_test: bool,
    b25_test: bool,
    total_skipped: u64,
    skip_budget: SkipBudget,
    scene: SceneDetector,
    _lease: LiveLease,
}

impl SidecarEncoder {
    pub(crate) fn open(p: &OpenParams) -> Result<Self> {
        let qp38_test = qp38_test_requested();
        let b25_test = b25_test_requested();
        ensure!(
            live_eligible(p),
            "Sidecar mode outside validated SDR envelope or temporary module missing"
        );
        let lease = LiveLease::acquire()?;
        ensure!(!qp38_test || !QP38_TEST_FAILED.load(Ordering::Acquire),
            "PF06 Sidecar QP38 test stopped after encoder fault");
        ensure!(!b25_test || !B25_TEST_FAILED.load(Ordering::Acquire),
            "PF06 Sidecar B25 test stopped after encoder fault");
        let session = (|| {
            let node = discover()?;
            let mut session = Self::open_session(&node, p)?;
            session.allow_empty = b25_test;
            Ok::<_, anyhow::Error>((node, session))
        })();
        if qp38_test && session.is_err() {
            QP38_TEST_FAILED.store(true, Ordering::Release);
        }
        if b25_test && session.is_err() {
            B25_TEST_FAILED.store(true, Ordering::Release);
        }
        let (node, session) = session?;
        tracing::info!(
            node = %node.display(), codec = ?p.codec, width = p.width, height = p.height,
            fps = p.fps, bitrate_bps = p.bitrate_bps, qp38_test, b25_test,
            "PF06 Sidecar live encoder opened"
        );
        Ok(Self {
            session: Some(session),
            node,
            params: *p,
            nv12: vec![0; p.width as usize * p.height as usize * 3 / 2],
            ready: VecDeque::new(),
            forced: BTreeSet::new(),
            submitted: 0,
            collected: 0,
            epoch: Instant::now(),
            total_submitted: 0,
            total_collected: 0,
            abandoned: 0,
            resets: 0,
            force_next: false,
            block_poll: false,
            next_submit: None,
            draining: false,
            qp38_test,
            b25_test,
            total_skipped: 0,
            skip_budget: SkipBudget::default(),
            scene: SceneDetector::default(),
            _lease: lease,
        })
    }

    fn open_session(node: &Path, p: &OpenParams) -> Result<Sidecar> {
        Sidecar::open_node(node, if p.codec == Codec::H264 { 1 } else { 2 },
            p.width, p.height, p.fps, p.bitrate_bps as u32)
    }

    fn session(&mut self) -> Result<&mut Sidecar> {
        self.session.as_mut().context("Sidecar session closed")
    }

    fn collect_one(&mut self) -> Result<bool> {
        let expected = self.session()?.pending.first_key_value().map(|(_, stamp)| *stamp);
        let Some(completion) = self.session()?.poll_completion()? else { return Ok(false) };
        ensure!(self.ready.len() < LIVE_READY_MAX, "Sidecar completion queue full");
        let (stamp, keyframe) = match &completion {
            Completion::Picture(packet) => (packet.pts_ns, packet.keyframe),
            Completion::Skipped(stamp) => (*stamp, false),
        };
        if let Err(error) = check_live_order(expected, stamp) {
            tracing::warn!(
                expected_ns = ?expected, actual_ns = stamp,
                submitted = self.submitted, collected = self.collected,
                pending = self.submitted - self.collected, keyframe,
                "PF06 Sidecar timestamp gap"
            );
            return Err(error);
        }
        let forced = self.forced.remove(&stamp);
        let frame = self.collected;
        self.collected += 1;
        self.total_collected += 1;
        match completion {
            Completion::Skipped(_) => {
                self.total_skipped += 1;
                ensure!(self.b25_test, "Sidecar skip outside B25");
                check_required_keyframe(forced, false, true)?;
                self.skip_budget.record(true)?;
                tracing::info!(frame, stamp, drops = self.total_skipped,
                    "PF06 Sidecar explicit firmware skip");
                self.ready.push_back(EncodeCompletion::Skipped);
            }
            Completion::Picture(packet) => {
                check_required_keyframe(forced, keyframe, false)?;
                if self.b25_test { self.skip_budget.record(false)?; }
                if forced {
                    tracing::debug!(frame, "PF06 Sidecar keyframe confirmed");
                }
                self.ready.push_back(EncodeCompletion::Picture(EncodedFrame {
                    data: packet.data,
                    pts_ns: stamp - 1_000_000_000,
                    keyframe,
                    recovery_anchor: false,
                    recovery_point: false,
                    recovery_close: false,
                    chunk_aligned: false,
                }));
            }
        }
        Ok(true)
    }

    fn test_failed(&self) {
        if self.b25_test {
            B25_TEST_FAILED.store(true, Ordering::Release);
        }
    }

    fn stop_session(&mut self) -> Result<()> {
        if self.submitted == 0 { return Ok(()) }
        let deadline = Instant::now() + LIVE_WAIT;
        while self.collected < self.submitted {
            ensure!(Instant::now() < deadline, "Sidecar drain output timeout");
            if !self.collect_one()? { std::thread::sleep(Duration::from_micros(200)); }
        }
        loop {
            ensure!(Instant::now() < deadline, "Sidecar STOP timeout");
            if self.session()?.stop()? { break }
            ensure!(!self.collect_one()?, "unexpected Sidecar output during STOP");
            std::thread::sleep(Duration::from_micros(200));
        }
        while !self.session()?.eos {
            ensure!(Instant::now() < deadline, "Sidecar LAST timeout");
            ensure!(!self.collect_one()?, "unexpected Sidecar output during drain");
            std::thread::sleep(Duration::from_micros(200));
        }
        Ok(())
    }
    fn submit_frame(&mut self, frame: &CapturedFrame) -> Result<()> {
        ensure!(!self.draining, "Sidecar session is draining");
        ensure!((frame.width,frame.height) == (self.params.width,self.params.height),
            "Sidecar capture dimensions changed");
        // Any metadata cursor belongs to the host/client; this backend never blends.
        ensure!(self.ready.len() + ((self.submitted - self.collected) as usize) < LIVE_READY_MAX,
            "Sidecar caller did not drain output");
        let FramePayload::Cpu(input) = &frame.payload else {
            anyhow::bail!("Sidecar requires CPU RGB capture");
        };
        // Prepare before the cadence deadline; no catch-up burst into the T2.
        rgb_nv12(input, &mut self.nv12, frame.width as usize, frame.height as usize, frame.format)?;
        if let Some(next) = self.next_submit {
            if let Some(wait) = next.checked_duration_since(Instant::now()) {
                std::thread::sleep(wait);
            }
        }
        let deadline = Instant::now() + LIVE_WAIT;
        let (scene_sample, cut) = if self.b25_test {
            ensure!(self.can_submit(), "Sidecar submitted without credit");
            self.scene.detect(&self.nv12, self.submitted)
        } else {
            (Vec::new(), false)
        };
        let need_key = self.submitted == 0 || self.force_next || cut;
        loop {
            ensure!(Instant::now() < deadline, "Sidecar output credit timeout");
            let now = Instant::now();
            // Timestamp the actual submission attempt, after CSC and pacing.
            // A quiet desktop must not compress elapsed time into nominal FPS.
            let stamp = live_stamp(now.duration_since(self.epoch));
            let session = self.session.as_mut().context("Sidecar session closed")?;
            // The first input is an automatic IDR; request only subsequent recovery IDRs.
            if session.submit(&self.nv12, stamp, need_key && self.submitted != 0)? {
                self.next_submit = Some(now + Duration::from_nanos(1_000_000_000 / u64::from(self.params.fps)));
                if need_key { self.forced.insert(stamp); }
                if self.b25_test {
                    self.scene.previous = scene_sample;
                    if need_key { self.scene.last_key_request = self.submitted; }
                    if cut {
                        tracing::debug!(frame = self.submitted, "PF06 Sidecar scene keyframe requested");
                    }
                }
                self.force_next = false;
                self.submitted += 1;
                self.total_submitted += 1;
                return Ok(());
            }
            // Raw-buffer reclaim is not an output credit. Detach the oldest AU
            // into a bounded queue rather than drop a chain member or burst input.
            ensure!(self.ready.len() < LIVE_READY_MAX, "Sidecar caller did not drain output");
            if !self.collect_one()? {
                std::thread::sleep(Duration::from_micros(200));
            }
        }
    }

    fn poll_ordered(&mut self) -> Result<Option<EncodeCompletion>> {
        ensure!(!self.b25_test || !B25_TEST_FAILED.load(Ordering::Acquire),
            "PF06 Sidecar B25 test stopped after encoder fault");
        if let Some(au) = self.ready.pop_front() { return Ok(Some(au)) }
        if self.collected == self.submitted { return Ok(None) }
        let deadline = Instant::now() + LIVE_WAIT;
        loop {
            if self.collect_one()? { return Ok(self.ready.pop_front()) }
            if !self.block_poll { return Ok(None) }
            ensure!(Instant::now() < deadline, "Sidecar pending AU timeout");
            std::thread::sleep(Duration::from_micros(200));
        }
    }

}

impl Encoder for SidecarEncoder {
    fn submit(&mut self, frame: &CapturedFrame) -> Result<()> {
        let result = self.submit_frame(frame);
        if result.is_err() { self.test_failed(); }
        result
    }

    fn request_keyframe(&mut self) { self.force_next = true; }

    fn can_submit(&self) -> bool {
        if !self.b25_test { return true; }
        let Some(session) = self.session.as_ref() else { return false; };
        let outstanding = (self.submitted - self.collected) as usize + self.ready.len();
        let limit = if self.submitted < 4 || self.block_poll { 1 } else { session.credit };
        !self.draining && !B25_TEST_FAILED.load(Ordering::Acquire) && outstanding < limit
    }

    fn poll_completion(&mut self) -> Result<Option<EncodeCompletion>> {
        let result = self.poll_ordered();
        if result.is_err() { self.test_failed(); }
        result
    }

    fn poll(&mut self) -> Result<Option<EncodedFrame>> {
        match self.poll_completion()? {
            Some(EncodeCompletion::Picture(au)) => Ok(Some(au)),
            Some(EncodeCompletion::Skipped) => {
                self.test_failed();
                bail!("Sidecar skip requires native whole-frame completion caller")
            }
            None => Ok(None),
        }
    }

    fn set_pipelined(&mut self, on: bool) -> bool {
        self.block_poll = !on;
        on
    }

    fn hold_to_one(&mut self, on: bool) { self.block_poll = on; }

    fn applied_bitrate_bps(&self) -> Option<u64> { Some(self.params.bitrate_bps) }

    fn reconfigure_bitrate(&mut self, bps: u64) -> bool {
        // No tested in-place bitrate updates. Let the caller rebuild on change.
        bps == self.params.bitrate_bps
    }

    fn reset(&mut self) -> bool {
        if self.b25_test {
            self.test_failed();
            tracing::warn!("PF06 Sidecar B25 test stopped after encoder fault");
            return false;
        }
        if self.qp38_test {
            QP38_TEST_FAILED.store(true, Ordering::Release);
            tracing::warn!("PF06 Sidecar QP38 test stopped after encoder fault");
            return false;
        }
        if self.resets >= LIVE_RESET_MAX {
            tracing::warn!(resets = self.resets, "PF06 Sidecar lifetime reset limit");
            return false;
        }
        self.resets += 1;
        self.abandoned += self.submitted - self.collected + self.ready.len() as u64;
        if let Some(old) = self.session.take() {
            if let Err(e) = old.close() {
                tracing::warn!(error = %e, "PF06 Sidecar reset close");
                return false;
            }
        }
        match Self::open_session(&self.node, &self.params) {
            Ok(session) => {
                self.session = Some(session);
                self.ready.clear(); self.forced.clear();
                self.submitted = 0; self.collected = 0;
                self.epoch = Instant::now();
                self.force_next = false; self.next_submit = None;
                self.draining = false;
                tracing::info!(
                    resets = self.resets, total_submitted = self.total_submitted,
                    total_collected = self.total_collected, abandoned = self.abandoned,
                    "PF06 Sidecar live encoder reset"
                );
                true
            }
            Err(e) => {
                tracing::warn!(error = %format!("{e:#}"), "PF06 Sidecar reset open");
                false
            }
        }
    }

    fn flush(&mut self) -> Result<()> {
        if self.draining { return Ok(()) }
        self.draining = true;
        let result = self.stop_session();
        if result.is_err() { self.test_failed(); }
        result
    }
}

impl Drop for SidecarEncoder {
    fn drop(&mut self) {
        // No receiver remains for outstanding AUs. Drain only if everything is
        // already collected; a failed/abandoned session closes without waiting.
        if self.session.is_some() && !self.draining && self.submitted == self.collected
            && !(self.b25_test && B25_TEST_FAILED.load(Ordering::Acquire)) {
            if let Err(e) = self.stop_session() {
                self.test_failed();
                if self.qp38_test {
                    QP38_TEST_FAILED.store(true, Ordering::Release);
                    tracing::warn!(error = %e, "PF06 Sidecar QP38 teardown drain");
                } else {
                    tracing::debug!(error = %e, "PF06 Sidecar teardown drain");
                }
            }
        }
        if let Some(session) = self.session.take() {
            if let Err(e) = session.close() {
                self.test_failed();
                if self.qp38_test {
                    QP38_TEST_FAILED.store(true, Ordering::Release);
                }
                tracing::warn!(error = %e, "PF06 Sidecar teardown close");
            }
        }
        tracing::info!(
            codec = ?self.params.codec, width = self.params.width, height = self.params.height,
            submitted = self.total_submitted, collected = self.total_collected,
            abandoned = self.abandoned, resets = self.resets,
            pending = self.submitted - self.collected, ready = self.ready.len(),
            skipped = self.total_skipped, pictures = self.total_collected - self.total_skipped,
            b25_test = self.b25_test,
            b25_failed = self.b25_test && B25_TEST_FAILED.load(Ordering::Acquire),
            "PF06 Sidecar live encoder closed"
        );
    }
}

#[cfg(test)]
mod live_tests {
    use super::*;
    use crate::ChromaFormat;

    #[test]
    fn kait2en_selftest_sidecar_skip_budget() {
        assert!(check_required_keyframe(true, false, true).is_err());
        assert!(check_required_keyframe(true, false, false).is_err());
        assert!(check_required_keyframe(true, true, false).is_ok());
        assert!(check_required_keyframe(false, false, true).is_ok());
        let mut budget = SkipBudget::default();
        assert!(budget.record(true).is_ok());
        assert!(budget.record(true).is_ok());
        assert!(budget.record(true).is_err());
        let mut budget = SkipBudget::default();
        for _ in 0..5 {
            budget.record(true).unwrap();
            budget.record(false).unwrap();
        }
        assert!(budget.record(true).is_err());
        let mut budget = SkipBudget::default();
        for _ in 0..5 {
            budget.record(true).unwrap();
            for _ in 0..119 { budget.record(false).unwrap(); }
        }
        assert!(budget.record(true).is_ok());
    }

    #[test]
    fn kait2en_selftest_sidecar_scene_detector() {
        let mut detector = SceneDetector::default();
        let image = vec![16; 1920 * 1080 * 3 / 2];
        let (sample, cut) = detector.detect(&image, 0);
        assert!(!cut);
        detector.previous = sample;
        let changed = vec![235; image.len()];
        assert!(!detector.detect(&changed, 29).1);
        assert!(detector.detect(&changed, 30).1);
        assert!(!detector.detect(&image, 30).1);
    }

    #[test]
    fn kait2en_selftest_sidecar_live_csc() {
        let mut dst = [0u8; 6];
        for (rgb, expected) in [
            ([0,0,0], [16,128,128]), ([255,255,255],[235,128,128]),
            ([255,0,0],[63,102,240]), ([0,255,0],[172,42,26]),
            ([0,0,255],[32,240,118]),
        ] {
            let src = rgb.repeat(4);
            rgb_nv12(&src,&mut dst,2,2,PixelFormat::Rgb).unwrap();
            assert_eq!(dst,[expected[0],expected[0],expected[0],expected[0],expected[1],expected[2]]);
            let bgrx = [rgb[2],rgb[1],rgb[0],255].repeat(4);
            rgb_nv12(&bgrx,&mut dst,2,2,PixelFormat::Bgrx).unwrap();
            assert_eq!(dst,[expected[0],expected[0],expected[0],expected[0],expected[1],expected[2]]);
        }
        // 2 black + 2 white pixels: neutral chroma, luma not averaged.
        rgb_nv12(&[0,0,0,255,255,255,0,0,0,255,255,255],&mut dst,2,2,PixelFormat::Rgb).unwrap();
        assert_eq!(dst,[16,235,16,235,128,128]);
        assert!(rgb_nv12(&[0;11],&mut dst,2,2,PixelFormat::Rgb).is_err());
    }

    #[test]
    fn kait2en_selftest_sidecar_live_gate() {
        let p = OpenParams { codec: Codec::H265, format: PixelFormat::Bgrx,
            width: 1920,height:1080,fps:60,bitrate_bps:20_000_000,cuda:false,
            bit_depth:8,hdr:false,chroma:ChromaFormat::Yuv420,cursor_blend:false,
            slices:1,single_reference:false,full_range:false };
        assert!(live_eligible_for(&p, false, false));
        assert!(live_eligible_for(&OpenParams { codec: Codec::H264, width:1280,height:720,bitrate_bps:10_000_000,..p }, false, false));
        for unsupported in [
            OpenParams { bit_depth:10,..p }, OpenParams { hdr:true,..p },
            OpenParams { chroma:ChromaFormat::Yuv444,..p },
            OpenParams { full_range:true,..p },OpenParams { fps:120,..p },
            OpenParams { width:2560,height:1440,..p },
            OpenParams { bitrate_bps:19_999_999,..p },OpenParams { codec:Codec::Av1,..p },
            OpenParams { cuda:true,..p },OpenParams { cursor_blend:true,..p }, OpenParams { single_reference:true,..p },
        ] { assert!(!live_eligible_for(&unsupported, false, false)); }
        let p = OpenParams { bitrate_bps:16_946_000,..p };
        assert!(!live_eligible_for(&p, false, true));
        assert!(!live_eligible_for(&p, true, false));
        assert!(live_eligible_for(&p, true, true));
        assert!(live_eligible_for(&OpenParams { codec:Codec::H264,..p }, true, true));
        for unsupported in [
            OpenParams { bitrate_bps:16_945_999,..p },
            OpenParams { bitrate_bps:16_946_001,..p },
            OpenParams { bitrate_bps:20_000_000,..p },
            OpenParams { width:1280,height:720,..p }, OpenParams { fps:30,..p },
            OpenParams { bit_depth:10,..p }, OpenParams { hdr:true,..p },
            OpenParams { chroma:ChromaFormat::Yuv444,..p },
            OpenParams { full_range:true,..p }, OpenParams { codec:Codec::Av1,..p },
            OpenParams { cuda:true,..p }, OpenParams { cursor_blend:true,..p },
        ] { assert!(!live_eligible_for(&unsupported, true, true)); }
    }

    #[test]
    fn kait2en_selftest_sidecar_live_timestamps() {
        let a = live_stamp(Duration::from_millis(10));
        let b = live_stamp(Duration::from_millis(27));
        let c = live_stamp(Duration::from_millis(730));
        assert_eq!(b - a, 17_000_000);
        assert_eq!(c - b, 703_000_000);
        assert!(check_live_order(Some(a), a).is_ok());
        assert!(check_live_order(Some(a), b).is_err());
        assert!(check_live_order(None, c).is_err());
    }

    #[test]
    fn kait2en_selftest_sidecar_single_live_lease() {
        let one = LiveLease::acquire().unwrap();
        assert!(LiveLease::acquire().is_err());
        drop(one);
        assert!(LiveLease::acquire().is_ok());
    }
}
