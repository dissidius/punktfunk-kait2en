//! Opt-in KaiT2en startup health check for the two-GPU AMD/Intel VAAPI path.
//! Never run driver submission in the serving process: a hung libva call cannot
//! be cancelled safely. Reuse the isolated 60-AU CLI and a bounded child.
//! This is a conservative host-wide fallback, not a per-session performance rank.

use std::path::{Path, PathBuf};
use std::process::Command;

const PROFILES: [&str; 3] = ["h264", "hevc", "hevc10"];

struct Verdict {
    baseline: PathBuf,
    alternate: PathBuf,
    baseline_ok: [bool; 3],
    alternate_ok: [bool; 3],
}

impl Verdict {
    fn fallback(&self) -> bool {
        pf_gpu::kait2en_render_node_health_fallback(self.baseline_ok, self.alternate_ok)
    }

    fn selected(&self) -> &Path {
        if self.fallback() {
            &self.alternate
        } else {
            &self.baseline
        }
    }

    fn complete(&self) -> bool {
        self.baseline_ok.iter().all(|&ok| ok) || self.alternate_ok.iter().all(|&ok| ok)
    }
}

/// The old selection is the tie-breaker: boot/display affinity avoids speculative
/// cross-GPU copies and preserves an idle GPU until measurements say otherwise.
/// Manual mode (including an absent manual GPU) and explicit pins never probe.
fn candidates() -> anyhow::Result<(PathBuf, PathBuf)> {
    anyhow::ensure!(
        pf_gpu::prefs().get().mode == pf_gpu::GpuMode::Auto,
        "GPU preference is not Auto"
    );
    anyhow::ensure!(pf_gpu::render_node_env().is_none(), "operator render-node pin exists");
    anyhow::ensure!(
        matches!(pf_host_config::config().encoder_pref.as_str(), "auto" | ""),
        "encoder preference is not Auto"
    );
    anyhow::ensure!(!pf_gpu::nvidia_present(), "NVIDIA path is out of scope");
    let gpus = pf_gpu::enumerate();
    anyhow::ensure!(
        gpus.len() == 2
            && gpus.iter().any(|g| g.vendor_id == pf_gpu::VENDOR_INTEL)
            && gpus.iter().any(|g| g.vendor_id == pf_gpu::VENDOR_AMD),
        "requires one Intel and one AMD render GPU"
    );
    let baseline = pf_gpu::linux_render_node();
    anyhow::ensure!(
        gpus.iter().any(|g| g.handle.render_node.as_deref() == Some(baseline.as_path())),
        "default render node is not in the current inventory"
    );
    let alternate = gpus
        .into_iter()
        .filter_map(|g| g.handle.render_node)
        .find(|node| node != &baseline)
        .ok_or_else(|| anyhow::anyhow!("alternate render node unavailable"))?;
    Ok((baseline, alternate))
}

fn probe(exe: &Path, node: &Path, profile: &str) -> bool {
    // Fedora coreutils timeout bounds each child; no shell, no interpolation.
    // No diagnostic or quality override is allowed to make a failing default
    // appear healthy. The child CLI disables production bitstream dumps.
    let result = Command::new("/usr/bin/timeout")
        .args(["--kill-after=1s", "4s"])
        .arg(exe)
        .arg("vaapi-selftest")
        .arg(node)
        .arg(profile)
        .env_remove("PUNKTFUNK_VAAPI_INTEL_HEVC_DIAG")
        .env_remove("PUNKTFUNK_VAAPI_INTEL_HEVC_PRESET")
        .env_remove("PUNKTFUNK_KAIT2EN_GPU_HEALTH")
        .output();
    match result {
        Ok(out) => {
            let stdout = String::from_utf8_lossy(&out.stdout);
            let stderr = String::from_utf8_lossy(&out.stderr);
            let marker = format!("PF05: PASS profile={profile} frames=60 ");
            let pass = out.status.success() && stdout.lines().any(|line| line.starts_with(&marker));
            tracing::info!(node = %node.display(), profile, pass, status = %out.status,
                result = %stdout.trim(), "PF05 GPU health probe");
            if !pass {
                tracing::warn!(node = %node.display(), profile, detail = %stderr.trim(),
                    "PF05 GPU health probe did not pass");
            }
            pass
        }
        Err(e) => {
            tracing::warn!(node = %node.display(), profile, error = %e,
                "PF05 GPU health probe could not start");
            false
        }
    }
}

fn evaluate() -> anyhow::Result<Verdict> {
    let (baseline, alternate) = candidates()?;
    let exe = std::env::current_exe()?;
    let baseline_ok = PROFILES.map(|profile| probe(&exe, &baseline, profile));
    let alternate_ok = PROFILES.map(|profile| probe(&exe, &alternate, profile));
    let verdict = Verdict { baseline, alternate, baseline_ok, alternate_ok };
    let reason = if verdict.fallback() {
        "alternate-fully-healthy"
    } else if verdict.complete() {
        "default-fully-healthy"
    } else {
        "neither-fully-healthy-preserve-default"
    };
    tracing::info!(default = %verdict.baseline.display(), alternate = %verdict.alternate.display(),
        default_health = ?verdict.baseline_ok, alternate_health = ?verdict.alternate_ok,
        selected = %verdict.selected().display(), reason, "PF05 GPU health decision");
    Ok(verdict)
}

/// Read-only diagnostic. Does not register a pin or start the host.
pub(crate) fn report() -> anyhow::Result<()> {
    let verdict = evaluate()?;
    println!("PF05-GPU-HEALTH selected={} complete={} fallback={}",
        verdict.selected().display(), verdict.complete(), verdict.fallback());
    anyhow::ensure!(verdict.complete(), "neither GPU passed all three native profiles");
    Ok(())
}

/// Apply only at startup, before capability advertising or session setup.
/// SAFETY: the caller invokes this at the same single-threaded startup point
/// as the existing ANV environment setup. The environment pin is process-local
/// and inherited by encoder/capture worker children so their GPU agrees.
/// A manual selection still takes precedence in pf_gpu::linux_render_node.
pub(crate) fn on_startup() {
    if std::env::var("PUNKTFUNK_KAIT2EN_GPU_HEALTH").ok().as_deref() != Some("1") {
        return;
    }
    match evaluate() {
        Ok(verdict) if verdict.fallback() => {
            // SAFETY: real_main runs this before startup or background workers.
            unsafe { std::env::set_var("PUNKTFUNK_RENDER_NODE", verdict.selected()) };
            tracing::info!(node = %verdict.selected().display(), "PF05 startup GPU health fallback applied");
        }
        Ok(_) => {}
        Err(e) => tracing::info!(reason = %e, "PF05 startup GPU health policy skipped"),
    }
}
