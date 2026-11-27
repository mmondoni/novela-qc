#!/usr/bin/env python3
import concurrent.futures
import glob
import json
import os
import subprocess
import sys
import time

VIDEO_DIR = "/Users/marcosmondoni/Movies/ESPOSA/V2/V2"
OUT_ROOT = "/Users/marcosmondoni/.gemini/antigravity/scratch/novela-qc/out"
QC_BIN = "/Users/marcosmondoni/.gemini/antigravity/scratch/novela-qc/qc_video"

def run_one(video_path):
    name = os.path.splitext(os.path.basename(video_path))[0]
    out_dir = os.path.join(OUT_ROOT, name)
    res = subprocess.run([QC_BIN, video_path, out_dir], capture_output=True, text=True)
    if res.returncode != 0:
        return (name, False, res.stderr.strip() or f"exit {res.returncode}")
    return (name, True, res.stdout.strip())

def main():
    files = sorted(glob.glob(os.path.join(VIDEO_DIR, "*.mp4")))
    print(f"Starting batch QC on {len(files)} videos with 4 workers...", flush=True)
    t0 = time.time()
    done = 0
    errors = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as ex:
        futs = {ex.submit(run_one, f): f for f in files}
        for fut in concurrent.futures.as_completed(futs):
            name, ok, msg = fut.result()
            done += 1
            status = msg if ok else f"FAIL {name}: {msg}"
            print(f"[{done:02d}/{len(files)}] {status}", flush=True)
            if not ok:
                errors.append((name, msg))

    # Build consolidated summary
    summary = []
    for f in files:
        name = os.path.splitext(os.path.basename(f))[0]
        rpath = os.path.join(OUT_ROOT, name, "report.json")
        if os.path.exists(rpath):
            with open(rpath) as fp:
                summary.append(json.load(fp))

    with open(os.path.join(OUT_ROOT, "batch_summary.json"), "w") as fp:
        json.dump(summary, fp, ensure_ascii=False, indent=2)

    elapsed = time.time() - t0
    print(f"\nBatch finished in {elapsed:.1f}s ({len(summary)}/{len(files)} reports, {len(errors)} errors).", flush=True)

if __name__ == "__main__":
    main()
