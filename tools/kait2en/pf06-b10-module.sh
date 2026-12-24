#!/usr/bin/env bash
# Sourced by the PF06 harness. The temporary-module tests share the same driver patch.
b10_stock=126C975CE87957D83360B91
b10_sys=/sys/module/t2_sidecar
b10_param=$b10_sys/parameters/pf06_min_qp
b10_builddir=
b10_root=
b10_switching=0
b10_restored=0
b10_src=
b10_stock_loaded() {
    [[ ! -e "$b10_param" && $(cat "$b10_sys/srcversion" 2>/dev/null) == "$b10_stock" ]]
}
b10_test_loaded() {
    [[ -n $b10_src && -e "$b10_param" && $(cat "$b10_sys/srcversion" 2>/dev/null) == "$b10_src" ]]
}
b10_build() {
    local repo=/usr/local/src/KaiT2en-Fedora rev=1a4aa1c14ac179f43d55f5c8bbe926db051066f5
    local dir=t2-services/t2-ave/kernel/t2-sidecar file ko
    b10_kdir=/lib/modules/$(uname -r)/build
    for c in make git modinfo sha256sum; do command -v "$c" >/dev/null || fail "Missing $c."; done
    [[ -f $b10_kdir/Makefile ]] || fail "Missing kernel-devel for $(uname -r)."
    [[ $(modinfo -F srcversion t2_sidecar) == "$b10_stock" ]] && b10_stock_loaded ||
        fail "Installed and running Sidecar must both match the tested stock version."
    b10_builddir=$(mktemp -d /var/tmp/pf06-b10-XXXXXXXX)
    cp "$here/pf06-b10-sidecar.patch" "$out/"
    if [[ $stage == B1[3-6] ]]; then cp "$here/pf06-b13-sidecar.patch" "$out/"; fi
    if [[ $stage == B1[4-6] ]]; then cp "$here/pf06-b14-sidecar.patch" "$out/"; fi
    echo "Building a temporary Sidecar module from KaiT2en-Fedora $rev"
    for file in Makefile bplist.c bplist.h session.c sidecar.h usb.c video.c; do
        if ! git -C "$repo" cat-file blob "$rev:$dir/$file" > "$b10_builddir/$file" 2>/dev/null; then
            curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 \
                --retry 2 -fsSL "https://raw.githubusercontent.com/kaiT2en/KaiT2en-Fedora/$rev/$dir/$file" \
                -o "$b10_builddir/$file"
        fi
    done
    (
        cd "$b10_builddir" || exit 1
        sha256sum -c - <<'STOCK' || exit 1
ba9d4307bc0c44c2a3e66ba7aad194f4077bff3e641a3c707d0366432adbe3fc  Makefile
7be4f95f0d686e236eda07878b478c0c67d675b49961fe4dfa800505a2bc40e1  bplist.c
78a045abc444d97a38cbd2b875451c79e46d05cffcf52dcfd6f78c20a8c8f5a6  bplist.h
c3a9aff3600f2c9ee5a560a5f880d4246775b770c99f8f207bace20e887d6244  session.c
6f149277a3219d3ee0ed259ab41c96250908a1949ad2fbbe2b4c61d9d0f64f7e  sidecar.h
380dbd776b00a4e5a55599edcaf23e203d08bb4e2495e1a02200604ab8abe355  usb.c
bf4cb9150bb02202c74ac9a97809bce1a9d953ee2b092bacdcf71ac5c1b8f60b  video.c
STOCK
        git apply --no-index "$out/pf06-b10-sidecar.patch" || exit 1
        sha256sum -c - <<'PATCHED' || exit 1
eae9390085b097fb019464fc671ba838a71bf0a0c990d5d7aff97b5c0907c307  session.c
6f2dfc3913da05363cb3ce4ba922673954d7e7d3ad46ff8cba0aa03ae45a11e5  sidecar.h
PATCHED
        if [[ $stage == B1[3-6] ]]; then
            git apply --no-index "$out/pf06-b13-sidecar.patch" || exit 1
            sha256sum -c - <<'GUARDED' || exit 1
06e69cb50d941a82f0f0470af2da558577aff7937797f2e8a0d39919e97adff1  session.c
dd43be06ff2a661615d29894b719a9fc122ddfdc3d593c6c508f8c60bebd00fc  sidecar.h
GUARDED
        fi
        if [[ $stage == B1[4-6] ]]; then
            git apply --no-index "$out/pf06-b14-sidecar.patch" || exit 1
            sha256sum -c - <<'RAMPED' || exit 1
a0adee70a281ba0abbcce5cb23adcb4165c0746186d68ff12f39e3fe5864e2a5  session.c
d647082d503351f223503934c327c45ff87caf03e932166ce242d6366961e19b  sidecar.h
RAMPED
        fi
        make -C "$b10_kdir" M="$b10_builddir" -j4 modules
    ) 2>&1 | tee "$out/module-build.log"
    ko=$b10_builddir/t2-sidecar.ko
    modinfo "$ko" > "$out/module-test.txt"
    b10_src=$(modinfo -F srcversion "$ko")
    [[ $b10_src =~ ^[0-9A-F]{23,24}$ && $b10_src != "$b10_stock" &&
       $(modinfo -F name "$ko") == t2_sidecar &&
       $(modinfo -F vermagic "$ko") == "$(modinfo -F vermagic t2_sidecar)" ]] ||
        fail "Temporary module identity or kernel version mismatch."
    modinfo -p "$ko" | grep -q '^pf06_min_qp:' || fail "Missing diagnostic parameter."
    if [[ $stage == B1[3-6] ]]; then
        modinfo -p "$ko" | grep -q '^pf06_guard_qp:' || fail "Missing guard floor parameter."
        modinfo -p "$ko" | grep -q '^pf06_guard_frames:' || fail "Missing guard length parameter."
    fi
    if [[ $stage == B1[4-6] ]]; then
        modinfo -p "$ko" | grep -q '^pf06_ramp_step:' || fail "Missing ramp step parameter."
    fi
    echo "PF06 $stage build verified srcversion=$b10_src"
}
b10_find() {
    local i node
    udevadm settle --timeout=8 || return 1
    for ((i=0;i<40;i++)); do
        if node=$(find_sidecar) && [[ -r $node && -w $node ]]; then
            printf '%s\n' "$node"; return 0
        fi
        sleep 0.25
    done
    return 1
}
b10_load() {
    local ko=$b10_builddir/t2-sidecar.ko sign=$b10_kdir/scripts/sign-file dest before after stock_key
    for c in sudo rmmod insmod modprobe udevadm; do command -v "$c" >/dev/null || fail "Missing $c."; done
    [[ -x $sign && $(cat "$out/kernel-access.txt") == available ]] ||
        fail "This test needs the kernel signing tool and access to the kernel journal."
    echo "$stage uses sudo to sign a temporary module with the local DKMS key and switch only t2_sidecar."
    echo "Keep this terminal open until RESTORED=yes. No module is installed."
    stock_key=$(modinfo -F sig_key t2_sidecar)
    [[ -n $stock_key ]] || fail "Expected a signed stock module."
    before=$(sha256sum < "$ko")
    sudo -v
    b10_root=$(sudo mktemp -d /run/pf06-b10-XXXXXXXX)
    [[ $b10_root =~ ^/run/pf06-b10-[[:alnum:]]{8}$ ]] || fail "Unexpected staging directory."
    dest=$b10_root/t2-sidecar.ko
    sudo install -o root -g root -m 0600 "$ko" "$dest"
    after=$(sudo sha256sum "$dest")
    [[ ${before%% *} == "${after%% *}" ]] || fail "Staged module differs from build."
    sudo "$sign" sha512 /var/lib/dkms/mok.key /var/lib/dkms/mok.pub "$dest"
    [[ $(sudo modinfo -F sig_key "$dest") == "$stock_key" &&
       $(sudo modinfo -F srcversion "$dest") == "$b10_src" ]] ||
        fail "Module signing identity or source version mismatch."
    check_idle; check_node
    b10_stock_loaded || fail "Loaded module changed before switch."
    [[ $(cat "$b10_sys/refcnt") == 0 ]] || fail "Sidecar has active users."
    if sudo fuser "$dev" >/dev/null 2>&1; then fail "Sidecar in use."; fi
    b10_switching=1
    sudo rmmod t2_sidecar || fail "Stock Sidecar busy. No forced unload."
    sudo insmod "$dest" || fail "Test module load failed."
    b10_test_loaded || fail "Loaded test module identity mismatch."
    sudo rm -f -- "$dest"
    sudo rmdir -- "$b10_root"
    b10_root=''
    dev=$(b10_find) || fail "Sidecar did not return after the switch."
    initial_identity=$(stat -Lc '%d:%i:%t:%T' "$dev")
    echo "$stage temporary Sidecar $dev identity=$initial_identity"
    kernel_slice "$start" > "$out/kernel-switch.log"
    start=$(date '+%Y-%m-%d %H:%M:%S.%6N')
}
b10_restore() {
    local node
    if b10_test_loaded; then
        printf '%s\n' -1 | sudo tee "$b10_param" >/dev/null || echo "Warning while clearing test parameter."
        sudo rmmod t2_sidecar || return 1
    fi
    if [[ ! -d $b10_sys ]]; then
        sudo modprobe t2_sidecar || return 1
    fi
    b10_stock_loaded || return 1
    node=$(b10_find) || return 1
    echo "RESTORED=yes stock=$b10_stock node=$node"
    b10_switching=0
    b10_restored=1
}
b10_cleanup() {
    local failed=0
    if (( b10_switching )); then
        if ! b10_restore; then
            echo "RESTORED=no. Close clients and reboot before using Sidecar." >&2
            failed=1
        fi
    elif (( ! b10_restored )); then
        echo "RESTORED=not-needed"
    fi
    if [[ $b10_root =~ ^/run/pf06-b10-[[:alnum:]]{8}$ ]]; then
        sudo rm -f -- "$b10_root/t2-sidecar.ko" || failed=1
        sudo rmdir -- "$b10_root" || failed=1
    fi
    if [[ $b10_builddir =~ ^/var/tmp/pf06-b10-[[:alnum:]]{8}$ ]]; then
        rm -rf -- "$b10_builddir" || failed=1
    fi
    return "$failed"
}
b10_arm() {
    local codec=$1 qp=$2 mode=$3 label=qp$2 height=${4:-720}
    if [[ $stage == B1[2-6] ]]; then label="${height}p-$label"; fi
    local guard_qp=${5:-0} guard_frames=${6:-0} ramp=${7:-0}
    if [[ $stage == B1[3-6] ]]; then label="$label-g${guard_qp}x${guard_frames}"; fi
    if [[ $stage == B1[4-6] ]]; then label="$label-r$ramp"; fi
    if [[ $qp == -1 ]]; then label=control; fi
    check_idle; check_node
    b10_test_loaded || fail "Temporary module changed during $stage."
    [[ $(cat "$b10_sys/refcnt") == 0 ]] || fail "Sidecar is in use."
    printf '%s\n' "$qp" | sudo tee "$b10_param" >/dev/null
    [[ $(sudo cat "$b10_param") == "$qp" ]] || fail "QP parameter readback mismatch."
    if [[ $stage == B1[3-6] ]]; then
        local guard_param="$b10_sys/parameters/pf06_guard_qp"
        local frames_param="$b10_sys/parameters/pf06_guard_frames"
        printf '%s\n' "$guard_qp" | sudo tee "$guard_param" >/dev/null
        printf '%s\n' "$guard_frames" | sudo tee "$frames_param" >/dev/null
        [[ $(sudo cat "$guard_param") == "$guard_qp" && $(sudo cat "$frames_param") == "$guard_frames" ]] ||
            fail "Guard parameter readback mismatch."
    fi
    if [[ $stage == B1[4-6] ]]; then
        local ramp_param="$b10_sys/parameters/pf06_ramp_step"
        printf '%s\n' "$ramp" | sudo tee "$ramp_param" >/dev/null
        [[ $(sudo cat "$ramp_param") == "$ramp" ]] || fail "Ramp parameter readback mismatch."
    fi
    local poll=fast
    if [[ $stage == B16 ]]; then
        [[ $qp == 38 && $guard_qp == 0 && $guard_frames == 0 && $ramp == 0 ]] ||
            fail "The queue comparison requires a fixed QP floor of 38."
        poll=$8
        b16_check_usb
    fi
    run_case "$codec" "$mode" elapsed 4 16946000 "$poll" "$label" "$qp" "$height"
}
b10_matrix() {
    local codec qp limit
    b10_build
    b10_quality_build
    if [[ $1 == "--${stage,,}-build-only" ]]; then
        echo "Build check complete. No driver switch."
        return
    fi
    [[ $1 == "--${stage,,}-temporary-module" ]] || fail "Missing module opt-in."
    if [[ $stage == B16 ]]; then
        source "$here/pf06-b16-trace.sh"
        b16_trace_begin
    fi
    b10_load
    : > "$out/arms.tsv"
    if [[ $stage == B16 ]]; then
        # Reverse the order for HEVC so the same mode does not always go first.
        b10_arm h264 38 cutidr 1080 0 0 0 barrier
        b10_arm h264 38 cutidr 1080 0 0 0 queued
        b10_arm hevc 38 cutidr 1080 0 0 0 queued
        b10_arm hevc 38 cutidr 1080 0 0 0 barrier
        return
    fi
    if [[ $stage == B15 ]]; then
        for codec in h264 hevc; do
            # Same driver as B14; bracket the fixed floor before testing a longer guard.
            for qp in 40 39 38 37; do b10_arm "$codec" "$qp" cutidr 1080 0 0 0; done
            b10_arm "$codec" 36 cutidr 1080 40 24 0
        done
        return
    fi
    if [[ $stage == B14 ]]; then
        for codec in h264 hevc; do
            if [[ $codec == h264 ]]; then qp=24; else qp=30; fi
            b10_arm "$codec" 36 cutidr 1080 0 0 0
            b10_arm "$codec" 36 cutidr 1080 40 6 0
            b10_arm "$codec" "$qp" cutidr 1080 40 6 4
        done
        return
    fi
    if [[ $stage == B13 ]]; then
        for codec in h264 hevc; do
            if [[ $codec == h264 ]]; then qp=24; else qp=30; fi
            b10_arm "$codec" "$qp" cutidr 1080 0 0
            b10_arm "$codec" 40 cutidr 1080 0 0
            b10_arm "$codec" "$qp" cutidr 1080 40 6
        done
        return
    fi
    if [[ $stage == B12 ]]; then
        # Compare the best complete B11 floor for each codec at each resolution.
        b10_arm h264 24 cutidr 720
        b10_arm hevc 30 cutidr 720
        b10_arm h264 24 cutidr 1080
        b10_arm hevc 30 cutidr 1080
        return
    fi
    for codec in h264 hevc; do
        if [[ $stage == B11 ]]; then
            # Reverse the order in the second pair.
            b10_arm "$codec" 24 observe
            b10_arm "$codec" 24 cutidr
            b10_arm "$codec" 30 cutidr
            b10_arm "$codec" 30 observe
        else
            if [[ $codec == h264 ]]; then limit=38; else limit=35; fi
            for qp in -1 24 30 "$limit"; do b10_arm "$codec" "$qp" detail; done
        fi
    done
}
b10_quality_build() {
    cat > "$out/quality.c" <<'C'
#define main pf06_probe_main
#include "pf06-v4l2-sidecar-b8.c"
#undef main
#include <math.h>
int main(void) {
    static uint8_t reference[WIDTH * HEIGHT * 3 / 2], decoded[sizeof(reference)];
    uint64_t total = 0;
    puts("frame\ty_sse");
    for (unsigned i = 0; i < PRESSURE_FRAMES; ++i) {
        if (fread(decoded, 1, sizeof(decoded), stdin) != sizeof(decoded)) return 1;
        detail(reference, i);
        uint64_t sse = 0;
        for (unsigned j = 0; j < WIDTH * HEIGHT; ++j) {
            int delta = (int)reference[j] - decoded[j];
            sse += (unsigned)(delta * delta);
        }
        total += sse;
        printf("%u\t%" PRIu64 "\n", i, sse);
    }
    if (getchar() != EOF || ferror(stdin)) return 1;
    printf("# y_psnr_db=%.3f\n", total ? 10.0 * log10(65025.0 * WIDTH * HEIGHT * PRESSURE_FRAMES / total) : INFINITY);
    return 0;
}
C
    if [[ $stage == B1[3-6] ]]; then
        cc -std=c11 -O2 -Wall -Wextra -Werror -DPF06_WIDTH=1920 -DPF06_HEIGHT=1080 \
            -DPF06_PRESSURE_FRAMES="$target" -DPF06_GUARD_TEST=1 "$out/quality.c" -lm -o "$out/quality-1080"
    elif [[ $stage == B12 ]]; then
        local height
        for height in 720 1080; do
            cc -std=c11 -O2 -Wall -Wextra -Werror -DPF06_WIDTH="$((height*16/9))" -DPF06_HEIGHT="$height" \
                -DPF06_PRESSURE_FRAMES="$target" "$out/quality.c" -lm -o "$out/quality-$height"
        done
    else
        cc -std=c11 -O2 -Wall -Wextra -Werror "$out/quality.c" -lm -o "$out/quality"
    fi
}
b10_report() {
    local label native sent received ordered decoded verdict prefix codec rc=0 quality
    local -a decoder=()
    cp "$here/pf06-b10-report.py" "$out/"
    while IFS=$'\t' read -r label native sent received ordered decoded verdict; do
        if [[ $verdict != pass ]]; then
            # Keep luma scores for complete streams with insufficient timing coverage.
            [[ $stage == B1[4-6] && $verdict == coverage-incomplete && $decoded == pass ]] || continue
        fi
        prefix=$out/$label
        codec=${label%%-*}
        if [[ $stage == B1[1-6] ]]; then decoder=(-c:v "$codec"); fi
        quality="$out/quality"
        if [[ $stage == B1[2-6] ]]; then
            case "$label" in
                *-720p-*) quality="$out/quality-720";;
                *-1080p-*) quality="$out/quality-1080";;
                *) fail "B12 quality resolution missing.";;
            esac
        fi
        if timeout --kill-after=2s 180s ffmpeg -nostdin -v error -xerror -hwaccel none \
            -f "$codec" "${decoder[@]}" -i "$prefix.$codec" -pix_fmt yuv420p -fps_mode passthrough -f rawvideo - \
            2>"$prefix-quality.log" | "$quality" > "$prefix-quality.tsv.partial"; then
            mv "$prefix-quality.tsv.partial" "$prefix-quality.tsv"
        else
            echo "Luma comparison pending for $label."
            incomplete=$((incomplete+1))
        fi
    done < "$out/summary.tsv"
    python3 "$out/pf06-b10-report.py" "$out" "$stage" || rc=$?
    if (( rc != 0 )); then incomplete=$((incomplete+1)); fi
    if [[ $stage == B1[2-6] ]]; then
        echo "$stage: check RESTORED and replies.tsv for every case."
    else
        echo "$stage counts control failures too. Check RESTORED and replies.tsv."
    fi
}
