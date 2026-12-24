#!/usr/bin/env python3
"""Compare Sidecar's frame replies with the exact missing input indexes."""
import csv
import re
import sys
from pathlib import Path


def table(path):
    with path.open() as f:
        return list(csv.DictReader(f, delimiter="\t"))


def cut_evidence(root, label, codec, mode, frames, events, stage="B10"):
    """Match each captured IDR to its input, including partial runs."""
    captures = [e for e in events if e["queue"] == "9" and e["op"] == "DQ" and int(e["bytesused"])]
    tags = {f["tag_us"]: int(f["frame"]) for f in frames}
    cuts = set(range(150, len(frames), 150))
    scheduled = {base + offset for base in range(0, len(frames), 600)
                 for offset in (73, 263, 503) if base + offset < len(frames)}
    expected = scheduled | (cuts if mode == "cutidr" else set())
    requests = {int(f["frame"]) for f in frames if int(f["request"])}
    detected = {int(f["frame"]) for f in frames if int(f["luma_sad"]) >= 40*64*36}
    if expected != requests or cuts != detected:
        raise ValueError(f"unexpected cut detection or force request in {label}")
    idrs, sizes = set(), {}
    with (root / (label + "." + codec)).open("rb") as stream:
        for event in captures:
            i = tags[event["returned_tag"]]
            size = int(event["bytesused"])
            au = stream.read(size)
            units = [n for n in re.split(b"\x00\x00\x01", au)[1:] if n]
            if codec == "h264":
                slices = [n[0] & 31 for n in units if 1 <= (n[0] & 31) <= 5]
                intra = {5}
            else:
                slices = [(n[0] >> 1) & 63 for n in units if len(n) >= 2 and ((n[0] >> 1) & 63) <= 31]
                intra = {19, 20}
            if len(au) != size or not slices or i in sizes or not int(frames[i]["receive_us"]):
                raise ValueError(f"invalid capture at frame {i} in {label}")
            sizes[i] = size
            if all(t in intra for t in slices):
                idrs.add(i)
        if stream.read(1):
            raise ValueError(f"trailing data in {label}")
    result = [mode, indexes(sorted(cuts)), indexes(sorted(cuts & idrs)),
              indexes(sorted(requests - idrs)), max(sizes.values(), default=0)]
    if stage == "B16":
        result.append(indexes(sorted(idrs - requests - {0})))
    return result


def guard_evidence(label, floor, frames, events, log, stage="B10"):
    """Check driver acknowledgements and count requests with pending captures."""
    match = re.fullmatch(r".+-1080p-qp(\d+)-g(\d+)x(\d+)(?:-r(\d+))?", label)
    if not match or match[1] != floor:
        raise ValueError(f"invalid guard label {label}")
    base, guard, length = map(int, match.groups()[:3])
    ramp = int(match[4] or 0)
    ramp_test = match[4] is not None
    ramp_ok = (not ramp_test or re.findall(r"PF06_B14 ramp step=(\d+)", log) == [str(ramp)])
    initial = guard if length else base
    expected_config = [(str(base), str(guard), str(length), str(initial), "0")]
    configs = re.findall(r"PF06_B13 config base=(\d+) guard_qp=(\d+) guard_frames=(\d+) initial=(\d+) ret=(-?\d+)", log)
    applied = re.findall(r"PF06_B13 apply frame=(\d+) from=(\d+) to=(\d+) ret=(-?\d+)", log)
    starts = {0} | {int(r["frame"]) for r in frames if int(r["request"])}
    last_step = (24 if label.startswith("h264-") else 18) if ramp_test else 6
    queued = stage == "B16" and "-queued-" in label
    offsets = (24,) if stage in ("B15", "B16") else range(6,last_step+1,6)
    boundaries = starts | {i + offset for i in starts for offset in offsets}
    expected, last, current, protected = [], 0, initial, 0
    for i in range(len(frames)):
        if i in starts:
            last = i
        if length and ramp:
            target = max(base, guard - ((i - last) // length) * ramp)
        else:
            target = guard if length and i - last < length else base
        protected += int(target > base)
        if current != target:
            expected.append((str(i), str(current), str(target), "0"))
            current = target
    pending = index = overlap = 0
    clean = True
    for event in events:
        if int(event["errno"]):
            clean = False
        if event["queue"] == "10" and event["op"] == "Q":
            if index in starts and pending:
                overlap += 1
            if not queued and index in boundaries and pending:
                clean = False
            pending += 1
            index += 1
        if event["queue"] == "9" and event["op"] == "DQ" and int(event["bytesused"]):
            pending -= 1
        if pending < 0 or pending > 4:
            clean = False
    valid = configs == expected_config and applied == expected and clean and index == len(frames) and ramp_ok
    verdict = "ack-fixed-floor" if queued else "ack-barriers-match"
    result = [guard, length, protected, len(applied), verdict if valid else "inconclusive"]
    if ramp_test:
        result.append(ramp)
    if stage == "B16":
        result.extend(["queued" if queued else "barrier", overlap])
    return result


def indexes(values):
    return ",".join(map(str, values)) or "-"


def analyze(root, arm, result, stage="B10"):
    label, codec, native, floor = arm
    if (result["case"], result["native_rc"]) != (label, native):
        raise ValueError(f"summary mismatch for {label}")
    log = (root / (label + "-kernel.log")).read_text(errors="replace")
    frames = table(root / (label + "-frames.tsv"))
    events = table(root / (label + "-ioctl.tsv"))
    sent, received = int(result["submitted"]), int(result["received"])
    missing = [int(f["frame"]) for f in frames if int(f["receive_us"]) == 0]
    opened = re.findall(r"PF06_B10 open qp=(-?\d+) ret=(-?\d+)", log)
    closed = re.findall(r"PF06_B10 close replies=(\d+) empty=(\d+) errors=(\d+)", log)
    replies = re.findall(r"PF06_B10 reply frame=(\d+) status=(-?\d+) bytes=(\d+)", log)
    empty = sorted(int(i) for i, status, size in replies if status == size == "0")
    sizes = [int(e["bytesused"]) for e in events
             if e["queue"] == "9" and e["op"] == "DQ" and int(e["bytesused"])]
    raw = [e["q_tag"] for e in events if e["queue"] == "10" and e["op"] == "Q"]
    reclaimed = [e["returned_tag"] for e in events if e["queue"] == "10" and e["op"] == "DQ"]
    consistent = (opened == [(floor, "0")] and closed == [(str(sent), str(len(empty)), "0")]
                  and len(replies) == len(empty) and len(sizes) == received
                  and [int(f["frame"]) for f in frames] == list(range(sent))
                  and len(missing) == sent - received and empty == missing
                  and raw == [f["tag_us"] for f in frames] and sorted(raw) == sorted(reclaimed))
    if not consistent:
        evidence = "inconclusive"
    elif missing:
        evidence = "empty-replies-match"
    else:
        evidence = "all-payloads"
    quality = root / (label + "-quality.tsv")
    psnr = "-"
    if quality.exists() and (result["verdict"] == "pass" or
                             (stage in ("B14", "B15", "B16") and result["verdict"] == "coverage-incomplete" and result["decode"] == "pass")):
        metric = re.search(r"^# y_psnr_db=(\S+)$", quality.read_text(), re.M)
        if metric:
            psnr = metric[1]
    span = int(frames[-1]["submit_us"]) - int(frames[0]["submit_us"]) if frames else 0
    fps = (sent - 1) * 1e6 / span if span > 0 else 0
    rate = f"{sum(sizes) * 8 * fps / sent / 1e6:.3f}" if sent == received == (1800 if stage in ("B12", "B16") else 600) else "-"
    extra = []
    if stage in ("B11", "B12", "B13", "B14", "B15", "B16"):
        extra = cut_evidence(root, label, codec, label.split("-")[1], frames, events, stage)
    if stage == "B12":
        extra += [label.split("-")[-2]]
    if stage in ("B13", "B14", "B15", "B16"):
        guard = guard_evidence(label, floor, frames, events, log, stage)
        if guard[4] == "inconclusive":
            evidence = "inconclusive"
        extra += guard
    return [codec, floor, sent, received, indexes(missing), indexes(empty), evidence,
            sizes[0] if sizes else "-", f"{fps:.2f}", rate, psnr, result["verdict"], *extra]


def main(root, stage="B10"):
    with (root / "arms.tsv").open() as f:
        arms = list(csv.reader(f, delimiter="\t"))
    headers = "codec qp sent received missing empty evidence opening_bytes fps Mbps Y_PSNR_dB verdict"
    if stage == "B11":
        expected = [(f"{codec}-{mode}-elapsed-c4-16946000-fast-qp{qp}", codec, str(qp))
                    for codec in ("h264", "hevc")
                    for mode, qp in [("observe", 24), ("cutidr", 24), ("cutidr", 30), ("observe", 30)]]
        if [(a[0], a[1], a[3]) for a in arms] != expected:
            raise ValueError("incomplete B11 matrix")
        headers += " mode detected_cuts cut_IDRs requests_without_IDR max_AU_bytes"
    elif stage == "B12":
        expected = [(f"{codec}-cutidr-elapsed-c4-16946000-fast-{height}p-qp{qp}", codec, str(qp))
                    for height in (720, 1080)
                    for codec, qp in (("h264", 24), ("hevc", 30))]
        if [(a[0], a[1], a[3]) for a in arms] != expected:
            raise ValueError("incomplete B12 matrix")
        headers += " mode detected_cuts cut_IDRs requests_without_IDR max_AU_bytes resolution"
    elif stage == "B13":
        expected = [(f"{codec}-cutidr-elapsed-c4-16946000-fast-1080p-qp{qp}-g{g}x{n}", codec, str(qp))
                    for codec, base in (("h264", 24), ("hevc", 30))
                    for qp, g, n in ((base, 0, 0), (40, 0, 0), (base, 40, 6))]
        if [(a[0], a[1], a[3]) for a in arms] != expected:
            raise ValueError("incomplete B13 matrix")
        headers += " mode detected_cuts cut_IDRs requests_without_IDR max_AU_bytes guard_qp guard_frames guarded_inputs property_changes guard_evidence"
    elif stage == "B14":
        expected = [(f"{codec}-cutidr-elapsed-c4-16946000-fast-1080p-qp{qp}-g{g}x{n}-r{r}", codec, str(qp))
                    for codec, base in (("h264", 24), ("hevc", 30))
                    for qp, g, n, r in ((36, 0, 0, 0), (36, 40, 6, 0), (base, 40, 6, 4))]
        if [(a[0], a[1], a[3]) for a in arms] != expected:
            raise ValueError("incomplete B14 matrix")
        headers += " mode detected_cuts cut_IDRs requests_without_IDR max_AU_bytes guard_qp guard_frames guarded_inputs property_changes guard_evidence ramp_step"
    elif stage == "B15":
        expected = [(f"{codec}-cutidr-elapsed-c4-16946000-fast-1080p-qp{qp}-g{g}x{n}-r0", codec, str(qp))
                    for codec in ("h264", "hevc")
                    for qp, g, n in [(40,0,0), (39,0,0), (38,0,0), (37,0,0), (36,40,24)]]
        if [(a[0], a[1], a[3]) for a in arms] != expected:
            raise ValueError("incomplete B15 matrix")
        headers += " mode detected_cuts cut_IDRs requests_without_IDR max_AU_bytes guard_qp guard_frames guarded_inputs property_changes guard_evidence ramp_step"
    elif stage == "B16":
        order = [("h264", "barrier"), ("h264", "queued"), ("hevc", "queued"), ("hevc", "barrier")]
        expected = [(f"{codec}-cutidr-elapsed-c4-16946000-{mode}-1080p-qp38-g0x0-r0", codec, "38")
                    for codec, mode in order]
        if [(a[0], a[1], a[3]) for a in arms] != expected:
            raise ValueError("incomplete B16 matrix")
        headers += " mode detected_cuts cut_IDRs requests_without_IDR max_AU_bytes automatic_IDRs"
        headers += " guard_qp guard_frames guarded_inputs property_changes guard_evidence ramp_step"
        headers += " queue_mode requests_with_pending_output"
    elif stage == "B10":
        expected = [(codec, str(qp)) for codec, high in [("h264", 38), ("hevc", 35)]
                    for qp in [-1, 24, 30, high]]
        if [(a[1], a[3]) for a in arms] != expected:
            raise ValueError("incomplete B10 matrix")
    else:
        raise ValueError("unknown diagnostic stage")
    rows = [analyze(root, arm, result, stage) for arm, result in
            zip(arms, table(root / "summary.tsv"), strict=True)]
    with (root / "replies.tsv").open("w") as f:
        writer = csv.writer(f, delimiter="\t", lineterminator="\n")
        writer.writerow(headers.split())
        writer.writerows(rows)
    print((root / "replies.tsv").read_text(), end="")
    if any(r[6] == "inconclusive" for r in rows):
        print(f"{stage} received incomplete or conflicting driver evidence. Inspect the per-case logs.")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1]), *sys.argv[2:]))
