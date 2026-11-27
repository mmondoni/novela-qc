#!/usr/bin/env python3
import concurrent.futures
import glob
import os
import subprocess
import time

VIDEO_DIR = "/Users/marcosmondoni/Movies/ESPOSA/V2/V2"
OUT_ROOT = "/Users/marcosmondoni/.gemini/antigravity/scratch/novela-qc/out"
EXTRACT_BIN = "/Users/marcosmondoni/.gemini/antigravity/scratch/novela-qc/extract_audio"

def extract_one(video_path):
    name = os.path.splitext(os.path.basename(video_path))[0]
    out_m4a = os.path.join(OUT_ROOT, name, "audio.m4a")
    os.makedirs(os.path.dirname(out_m4a), exist_ok=True)
    # 600s max duration covers any episode length cleanly
    res = subprocess.run([EXTRACT_BIN, video_path, out_m4a, "0", "600"], capture_output=True, text=True)
    if res.returncode != 0:
        return (name, False, res.stderr.strip() or f"exit {res.returncode}")
    size_kb = os.path.getsize(out_m4a) // 1024 if os.path.exists(out_m4a) else 0
    return (name, True, f"{size_kb}KB")

def main():
    files = sorted([f for f in glob.glob(os.path.join(VIDEO_DIR, "EP*.mp4")) if "_base" not in os.path.basename(f)])
    print(f"Extracting audio.m4a for {len(files)} episodes...", flush=True)
    t0 = time.time()
    ok_count = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
        for name, ok, msg in ex.map(extract_one, files):
            if ok:
                ok_count += 1
            else:
                print(f"FAIL {name}: {msg}", flush=True)
    print(f"Done: {ok_count}/{len(files)} audio files extracted in {time.time()-t0:.1f}s.", flush=True)

if __name__ == "__main__":
    main()
