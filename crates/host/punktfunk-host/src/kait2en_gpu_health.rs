//! Opt-in KaiT2en startup health check for the two-GPU AMD/Intel VAAPI path.
//! Never run driver submission in the serving process: a hung libva call cannot
//! be cancelled safely. Reuse the isolated 60-AU CLI and a bounded child.
//! This is an Intel-first host-wide health policy, not a per-session performance rank.

use std::path::{Path, PathBuf};
use std::process::Command;

const PROFILES: [&str; 3] = ["h264", "hevc", "hevc10"];

struct Verdict {
    platform_default: PathBuf,
    intel: PathBuf,
    amd: PathBuf,
    intel_ok: [bool; 3],
    amd_ok: Option<[bool; 3]>,
}

impl Verdict {
    fn choice(&self) -> Option<u32> {
        pf_gpu::kait2en_render_node_health_choice(self.intel_ok, self.amd_ok.unwrap_or([false; 3]))
    }

    fn selected(&self) -> &Path {
        match self.choice() {
            Some(pf_gpu::VENDOR_INTEL) => &self.intel,
            Some(pf_gpu::VENDOR_AMD) => &self.amd,
            _ => &self.platform_default,
        }
    }
}

/// Manual mode (including an absent manual GPU) and explicit pins never probe.
/// Restrict the experimental health priority to an AMD + Intel inventory.
fn candidates() -> anyhow::Result<(PathBuf, PathBuf, PathBuf)> {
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
    anyhow::ensure!(gpus.len() == 2, "requires one Intel and one AMD render GPU");
    let node_for = |vendor| {
        gpus.iter()
            .find(|g| g.vendor_id == vendor)
            .and_then(|g| g.handle.render_node.clone())
            .ok_or_else(|| anyhow::anyhow!("required GPU render node unavailable: {vendor:#x}"))
    };
    let intel = node_for(pf_gpu::VENDOR_INTEL)?;
    let amd = node_for(pf_gpu::VENDOR_AMD)?;
    let platform_default = pf_gpu::session::box_gpu().ok_or_else(|| anyhow::anyhow!("box GPU unavailable"))?.node().to_path_buf();
    anyhow::ensure!(
        platform_default == intel || platform_default == amd,
        "default render node is not in the current inventory"
    );
    Ok((platform_default, intel, amd))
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

fn evaluate(report_all: bool) -> anyhow::Result<Verdict> {
    let (platform_default, intel, amd) = candidates()?;
    let exe = std::env::current_exe()?;
    let intel_ok = PROFILES.map(|profile| probe(&exe, &intel, profile));
    // Startup avoids waking AMD if Intel is healthy. The explicit read-only
    // diagnostic may exercise both; that does not change routing.
    let amd_ok = (report_all || !intel_ok.iter().all(|&ok| ok))
        .then(|| PROFILES.map(|profile| probe(&exe, &amd, profile)));
    let verdict = Verdict { platform_default, intel, amd, intel_ok, amd_ok };
    let reason = match verdict.choice() {
        Some(pf_gpu::VENDOR_INTEL) => "intel-preferred-healthy",
        Some(pf_gpu::VENDOR_AMD) => "intel-failed-amd-healthy",
        _ => "neither-fully-healthy-preserve-default",
    };
    tracing::info!(platform_default = %verdict.platform_default.display(),
        intel = %verdict.intel.display(), amd = %verdict.amd.display(),
        intel_health = ?verdict.intel_ok, amd_health = ?verdict.amd_ok,
        selected = %verdict.selected().display(), reason, "PF05 GPU health decision");
    Ok(verdict)
}

/// Read-only diagnostic. Does not register a pin or start the host.
pub(crate) fn report() -> anyhow::Result<()> {
    let verdict = evaluate(true)?;
    println!("PF05-GPU-HEALTH selected={} complete={} fallback={}",
        verdict.selected().display(), verdict.choice().is_some(), verdict.choice() == Some(pf_gpu::VENDOR_AMD));
    anyhow::ensure!(verdict.choice().is_some(), "neither GPU passed all three native profiles");
    Ok(())
}

/// Apply only at startup, before capability advertising or session setup.
/// SAFETY: the caller invokes this at the same single-threaded startup point
/// as the existing ANV environment setup. The environment pin is process-local
/// and inherited by encoder/capture worker children so their GPU agrees.
/// A manual GPU preference takes precedence over the health policy.
pub(crate) fn on_startup() {
    if std::env::var("PUNKTFUNK_KAIT2EN_GPU_HEALTH").ok().as_deref() != Some("1") {
        return;
    }
    match evaluate(false) {
        Ok(verdict) if verdict.choice().is_some() => {
            // SAFETY: real_main runs this before startup or background workers.
            unsafe { std::env::set_var("PUNKTFUNK_RENDER_NODE", verdict.selected()) };
            pf_gpu::session::set_kait2en_health_node(verdict.selected().to_path_buf());
            tracing::info!(node = %verdict.selected().display(), "PF05 startup GPU health selection applied");
        }
        Ok(_) => {}
        Err(e) => tracing::info!(reason = %e, "PF05 startup GPU health policy skipped"),
    }
}
