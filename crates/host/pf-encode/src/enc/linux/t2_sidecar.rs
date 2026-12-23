//! Experimental Apple T2 Sidecar V4L2 M2M session. Never selected by the live resolver.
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

fn discover() -> Result<PathBuf> {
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

struct Sidecar {
    handle: Option<NonNull<c_void>>,
    input_size: usize,
    packet: Vec<u8>,
    pending: BTreeMap<u64, u64>,
    credit: usize,
    last_tag: u64,
    eos: bool,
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

    fn poll(&mut self) -> Result<Option<Packet>> {
        let (mut len, mut tag, mut key) = (0, 0, 0);
        // SAFETY: the handle is live and exclusive; the output slice and scalar pointers are
        // valid for the call. The bridge detaches bytes before requeueing the capture buffer.
        let rc = unsafe {
            pf_t2_poll(self.raw(), self.packet.as_mut_ptr(), self.packet.len(), &mut len, &mut tag, &mut key)
        };
        match status(rc, "poll Sidecar output")? {
            0 => Ok(None),
            1 => {
                ensure!(len > 0 && len <= self.packet.len(), "invalid Sidecar packet length");
                let pts_ns = self.pending.remove(&tag).context("unmatched Sidecar timestamp")?;
                Ok(Some(Packet { data: self.packet[..len].to_vec(), pts_ns, keyframe: key != 0 }))
            }
            2 => {
                ensure!(self.pending.is_empty(), "Sidecar EOS with missing frames");
                self.eos = true;
                Ok(None)
            }
            rc => bail!("unexpected Sidecar poll status {rc}"),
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
