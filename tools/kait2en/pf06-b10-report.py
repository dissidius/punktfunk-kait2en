#!/usr/bin/env python3
"""Compare Sidecar's frame replies with the exact missing input indexes."""
import csv
import re
import sys
from pathlib import Path


def table(path):
    with path.open() as f:
        return list(csv.DictReader(f, delimiter="\t"))


def analyze(root, arm, result):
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
    if quality.exists() and result["verdict"] == "pass":
        metric = re.search(r"^# y_psnr_db=(\S+)$", quality.read_text(), re.M)
        if metric:
            psnr = metric[1]
    span = int(frames[-1]["submit_us"]) - int(frames[0]["submit_us"]) if frames else 0
    fps = (sent - 1) * 1e6 / span if span > 0 else 0
    rate = f"{sum(sizes) * 8 * fps / sent / 1e6:.3f}" if sent == received == 600 else "-"
    def indexes(values):
        return ",".join(map(str, values)) or "-"
    return [codec, floor, sent, received, indexes(missing), indexes(empty), evidence,
            sizes[0] if sizes else "-", f"{fps:.2f}", rate, psnr, result["verdict"]]


def main(root):
    with (root / "arms.tsv").open() as f:
        arms = list(csv.reader(f, delimiter="\t"))
    expected = [(codec, str(qp)) for codec, high in [("h264", 38), ("hevc", 35)]
                for qp in [-1, 24, 30, high]]
    if [(a[1], a[3]) for a in arms] != expected:
        raise ValueError("incomplete B10 matrix")
    rows = [analyze(root, arm, result) for arm, result in
            zip(arms, table(root / "summary.tsv"), strict=True)]
    with (root / "replies.tsv").open("w") as f:
        writer = csv.writer(f, delimiter="\t", lineterminator="\n")
        writer.writerow("codec qp sent received missing empty evidence opening_bytes fps Mbps Y_PSNR_dB verdict".split())
        writer.writerows(rows)
    print((root / "replies.tsv").read_text(), end="")
    if any(r[6] == "inconclusive" for r in rows):
        print("B10 received incomplete or conflicting driver evidence. Inspect the per-case logs.")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1])))
