#!/usr/bin/env python3
import concurrent.futures, glob, os, subprocess, time

VIDEO_DIR = "/Users/marcosmondoni/Movies/ESPOSA/11-60/v2"
OUT_DIR = "/Users/marcosmondoni/.gemini/antigravity/scratch/novela-qc/v2_subs"
BIN = "/Users/marcosmondoni/.gemini/antigravity/scratch/novela-qc/dump_subs"
os.makedirs(OUT_DIR, exist_ok=True)

def run_one(vp):
    name = os.path.splitext(os.path.basename(vp))[0]
    out_txt = os.path.join(OUT_DIR, f"{name}_subs.txt")
    res = subprocess.run([BIN, vp, out_txt], capture_output=True, text=True)
    return (name, res.returncode == 0, res.stdout.strip() or res.stderr.strip())

def main():
    files = sorted(glob.glob(os.path.join(VIDEO_DIR, "EP*.mp4")))
    t0 = time.time()
    ok = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
        for name, good, msg in ex.map(run_one, files):
            if good: ok += 1
            else: print(f"FAIL {name}: {msg}", flush=True)
    print(f"Extracted subtitles for {ok}/{len(files)} episodes in {time.time()-t0:.1f}s.", flush=True)

if __name__ == "__main__":
    main()
