#!/usr/bin/env python3
"""Compare B21 IDR phase arms. Short-window sums use submission timestamps."""
import csv
import pathlib
import re
import statistics
import sys

root = pathlib.Path(sys.argv[1])
def rows(path):
    with path.open() as f:
        return list(csv.DictReader(f, delimiter="\t"))

def peak(items, window_us):
    left = total = maximum = 0
    for right, (stamp, size) in enumerate(items):
        total += size
        while left <= right and stamp - items[left][0] >= window_us:
            total -= items[left][1]
            left += 1
        maximum = max(maximum, total)
    return maximum

print("codec\tqp\tconfig_fps\tpace_fps\tidr_plan\tnative_rc\tordered\tfirmware_replies\tempty\terrors\tavg_fps\tavg_mbps\tmax_au_bytes\tpeak125ms_bytes\tpeak1s_mbps\tp50_ms\tp95_ms\tY_PSNR_dB\tmissing_indexes\tempty_reply_indexes\tempty_matches_missing\tordered_idr_indexes\tfirst_missing_after_idr")
for arm in rows(root / "arms.tsv"):
    path = root / arm["case"]
    def file(suffix):
        return pathlib.Path(str(path) + suffix)
    kernel = file("-kernel.log").read_text()
    reply = re.findall(r"PF06_B10 close replies=(\d+) empty=(\d+) errors=(\d+)", kernel)
    reply = reply[0] if len(reply) == 1 else ("-", "-", "-")
    native = file("-native.log").read_text()
    ordered = re.findall(r"PF06 SUMMARY .*?ordered=(\d+)", native)
    ordered = int(ordered[-1]) if ordered else 0
    items, delays = [], []
    if file("-frames.tsv").exists():
        fr = rows(file("-frames.tsv"))
        bytag = {int(r["tag_us"]): r for r in fr}
        events = rows(file("-ioctl.tsv"))
        for e in events:
            if e["queue"] != "9" or e["op"] != "DQ" or not int(e["bytesused"]):
                continue
            r = bytag.get(int(e["returned_tag"]))
            if r is None or int(r["frame"]) != len(items) or len(items) >= ordered:
                break
            stamp = int(r["tag_us"])
            items.append((stamp, int(e["bytesused"])))
            delays.append((int(r["receive_us"]) - int(r["submit_us"])) / 1000)
    if len(items) != ordered:
        raise SystemExit(f"Ordered count does not match trace: {path.name}")
    # Read only timestamp-confirmed contiguous AUs. Never treat pictures after
    # a gap as evidence of continuity.
    keys = []
    if items:
        with file("." + arm["codec"]).open("rb") as stream:
            for i, (_, size) in enumerate(items):
                au = stream.read(size)
                if len(au) != size:
                    raise SystemExit(f"Short ordered AU {i}: {path.name}")
                units = [n for n in re.split(b"\x00\x00\x01",au)[1:] if n]
                if arm["codec"] == "h264":
                    vcl = [n[0]&31 for n in units if 1 <= (n[0]&31) <= 5]
                    idr = {5}
                else:
                    vcl = [(n[0]>>1)&63 for n in units if len(n)>=2 and ((n[0]>>1)&63)<=31]
                    idr = {19,20}
                if not vcl:
                    raise SystemExit(f"No VCL in ordered AU {i}: {path.name}")
                if all(t in idr for t in vcl):
                    keys.append(i)
    metrics = ["-"] * 7
    missing = re.findall(r"^PF06 missing indexes:(.*)$", native, re.M)
    missing = ",".join(missing[-1].split()) if missing else "unknown"
    empty = ",".join(re.findall(r"PF06_B10 reply frame=(\d+) status=0 bytes=0", kernel))
    match = "yes" if missing != "unknown" and sorted(missing.split(",") if missing else []) == sorted(empty.split(",") if empty else []) else "no"
    if items:
        span = items[-1][0] - items[0][0]
        fps = (len(items)-1)*1e6/span if span > 0 else 0
        mbps = sum(x[1] for x in items)*8*fps/len(items)/1e6
        p125 = peak(items, 125000)
        p1s = peak(items, 1000000)*8/1e6
        metrics = [f"{fps:.2f}", f"{mbps:.3f}", str(max(x[1] for x in items)),
                   str(p125), f"{p1s:.3f}", f"{statistics.median(delays):.3f}",
                   f"{sorted(delays)[max(0,(len(delays)*95+99)//100-1)]:.3f}"]
    quality = "-"
    if file("-quality.tsv").exists():
        found = re.findall(r"^# y_psnr_db=(.+)$", file("-quality.tsv").read_text(), re.M)
        if found:
            quality = found[-1]
    offset = "-"
    if missing not in ("", "unknown") and keys:
        first = min(map(int,missing.split(",")))
        before = [i for i in keys if i < first]
        if before:
            offset = str(first-max(before))
    print("\t".join([arm[k] for k in ("codec","qp","config_fps","pace_fps","idr_plan","native")] +
                    [str(ordered), *reply, *metrics, quality, missing or "-", empty or "-", match, ",".join(map(str,keys)) or "-", offset]))
