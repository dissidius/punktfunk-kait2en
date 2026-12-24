#!/usr/bin/env python3
"""Validate explicit firmware drop completions without treating them as pictures."""
import csv
import json
import re
import sys
from pathlib import Path

prefix, codec, n, decode = sys.argv[1:]
n = int(n)
if n not in (600, 1800):
    raise SystemExit("Expected a B23 600- or 1800-frame arm")
def require(ok, msg):
    if not ok:
        raise SystemExit("PF06 validation error: " + msg)
def rows(suffix):
    with open(prefix + suffix) as f:
        return list(csv.DictReader(f, delimiter="\t"))
events, frames = rows("-ioctl.tsv"), rows("-frames.tsv")
raw = [e for e in events if e["queue"] == "10" and e["op"] == "Q"]
reclaimed = [e for e in events if e["queue"] == "10" and e["op"] == "DQ"]
dq = [e for e in events if e["queue"] == "9" and e["op"] == "DQ"]
cap = [e for e in dq if not (int(e["flags"], 16) & 0x100000)]
last = [e for e in dq if int(e["flags"], 16) & 0x100000]
require(len(raw) == len(reclaimed) == len(cap) == len(frames) == n, "queue counts")
require(len(last) == 1 and last[0] == dq[-1] and int(last[0]["bytesused"]) == 0, "drain LAST")
require(all(int(e["errno"]) == 0 for e in events), "queue ioctl")
tags = [int(r["q_tag"]) for r in raw]
require(tags == sorted(set(tags)), "input timestamps")
require(tags == [int(e["returned_tag"]) for e in cap] == [int(f["tag_us"]) for f in frames], "completion timestamps")
require(tags == sorted(int(e["returned_tag"]) for e in reclaimed), "raw reclaim timestamps")
require([int(f["frame"]) for f in frames] == list(range(n)), "frame indexes")
require(all(int(f["receive_us"]) >= int(f["submit_us"]) > 0 for f in frames), "completion times")
sizes = [int(e["bytesused"]) for e in cap]
drops = [i for i,s in enumerate(sizes) if not s]
pictures = [i for i,s in enumerate(sizes) if s]
require(drops == [i for i,f in enumerate(frames) if int(f["dropped"])], "explicit drop flags")
require(all(not (int(cap[i]["flags"],16) & (8|16|32|64|0x100000)) and not int(frames[i]["key"]) for i in drops), "drop marker flags")
kernel = Path(prefix + "-kernel.log").read_text()
require([int(i) for i in re.findall(r"PF06_B10 reply frame=(\d+) status=0 bytes=0", kernel)] == drops, "firmware empty replies")
require([int(i) for i in re.findall(r"PF06_B22 completion frame=(\d+) bytes=0", kernel)] == drops, "kernel completion markers")
require(re.findall(r"PF06_B10 close replies=(\d+) empty=(\d+) errors=(\d+)", kernel) == [(str(n),str(len(drops)),"0")], "firmware counters")
keys = []
with open(prefix+"."+codec,"rb") as stream:
    for i in pictures:
        au = stream.read(sizes[i])
        require(len(au)==sizes[i], f"short AU {i}")
        units = [u for u in re.split(b"\x00\x00\x01", au)[1:] if u]
        if codec == "h264":
            vcl = [u[0]&31 for u in units if 1 <= (u[0]&31) <= 5]
            idr = {5}
        else:
            vcl = [(u[0]>>1)&63 for u in units if len(u)>=2 and ((u[0]>>1)&63)<=31]
            idr = {19,20}
        require(vcl, f"no video slice {i}")
        if all(t in idr for t in vcl): keys.append(i)
    require(not stream.read(1), "trailing bitstream")
cuts = set(range(150, n, 150))
requested = {0} | cuts | {base + i for base in range(0, n, 600) for i in (73,263,503)}
require(requested - {0} == {i for i,f in enumerate(frames) if int(f["request"])}, "force requests")
require({i for i,f in enumerate(frames) if int(f["luma_sad"])>=40*64*36} == cuts, "scene detector")
require(requested.issubset(keys), "requested IDRs")
require(all((int(cap[i]["flags"],16)&8) and int(frames[i]["key"]) for i in requested), "IDR flags")
# Account for every completed input, including a marked firmware skip; do not
# interpret a real unknown/out-of-order completion as an acknowledged drop.
pending = peak = idx = 0
for e in events:
    if e["queue"]=="10" and e["op"]=="Q":
        if idx<4: require(pending==0, "startup serialization")
        idx += 1
        pending += 1
        peak = max(peak,pending)
    if e["queue"]=="9" and e["op"]=="DQ" and not (int(e["flags"],16)&0x100000):
        pending -= 1
    require(0<=pending<=4, "credit accounting")
require(idx==n and pending==0,"final queue state")
span = int(frames[-1]["submit_us"])-int(frames[0]["submit_us"])
require(span>0,"submission span")
fps=(n-1)*1e6/span
require(58.2<=fps<=60.6,"60fps submission coverage")
offsets=[(i,i-max(k for k in keys if k<i)) for i in drops]
picture_latency = sorted(int(frames[i]["receive_us"]) - int(frames[i]["submit_us"]) for i in pictures)
longest_run = run = 0
for size in sizes:
    run = run + 1 if not size else 0
    longest_run = max(longest_run, run)
print(f"PF06 picture_latency_us p50={picture_latency[(len(picture_latency)-1)*50//100]} p95={picture_latency[(len(picture_latency)-1)*95//100]} p99={picture_latency[(len(picture_latency)-1)*99//100]} max={picture_latency[-1]}")
print(f"PF06 IDR_count={len(keys)} max_consecutive_drops={longest_run} max_IDR_bytes={max(sizes[i] for i in keys)}")

print("PF06 IDRs:",keys)
print("PF06 skips (frame, offset from prior IDR):",offsets)
print(f"PF06 complete={n} pictures={len(pictures)} drops={len(drops)} drop_pct={len(drops)*100/n:.3f} submit_fps={fps:.2f} delivered_fps={fps*len(pictures)/n:.2f} avg_mbps={sum(sizes)*8*fps/n/1e6:.3f} max_au_bytes={max(sizes)} pending_peak={peak}")
Path(prefix+"-map.txt").write_text("".join(f"{i}\n" for i in pictures))
if decode=="yes":
    d=json.loads(Path(prefix+"-decode.json").read_text())
    s=d["streams"][0]
    require((s["codec_name"],s["width"],s["height"])==(codec,1920,1080),"decoded format")
    require(s["pix_fmt"] in ("yuv420p","yuvj420p") and len(d["frames"])==len(pictures),"decoded pictures")
    print("PF06 independent decoded pictures:",len(d["frames"]))
print("PF06 diagnostic accounting pass; NOT a lossless pass" if drops else "PF06 no-drop native accounting pass")
