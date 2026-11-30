"""Sequential, resumable download of GTSinger (AaronZ345/GTSinger, CC BY-NC-SA 4.0) Mandarin Control_Group
(normal-technique) segments: wav + TextGrid only, one technique folder per singer. Local evaluation only."""
import json, os, sys, time, urllib.parse, urllib.request
OUT = sys.argv[1]
API = "https://huggingface.co/api/datasets/AaronZ345/GTSinger/tree/main/"
RES = "https://huggingface.co/datasets/AaronZ345/GTSinger/resolve/main/"
def ls(path):
    for k in range(5):
        try:
            with urllib.request.urlopen(API + urllib.parse.quote(path), timeout=60) as r:
                return json.load(r)
        except Exception as e:
            print("retry ls", k, repr(e)[:80], flush=True); time.sleep(5)
    raise SystemExit("ls failed")
def get(path, dst):
    if os.path.exists(dst) and os.path.getsize(dst) > 0:
        return
    for k in range(5):
        try:
            tmp = dst + ".part"
            with urllib.request.urlopen(RES + urllib.parse.quote(path), timeout=120) as r, open(tmp, "wb") as f:
                f.write(r.read())
            os.replace(tmp, dst); return
        except Exception as e:
            print("retry get", k, repr(e)[:80], flush=True); time.sleep(5)
    print("FAIL", flush=True)
plan = []
for singer in ["ZH-Alto-1", "ZH-Tenor-1"]:
    techs = sorted(x["path"].split("/")[-1] for x in ls(f"Chinese/{singer}") if x["type"] == "directory")
    tech = techs[0]
    songs = sorted(x["path"] for x in ls(f"Chinese/{singer}/{tech}") if x["type"] == "directory")
    for s in songs:
        plan.append((singer, tech, s))
print("songs planned:", len(plan), flush=True)
for i, (singer, tech, s) in enumerate(plan):
    files = [x["path"] for x in ls(f"{s}/Control_Group") if x["path"].endswith((".wav", ".TextGrid"))]
    d = os.path.join(OUT, f"{singer}__{tech}__{i:02d}")
    os.makedirs(d, exist_ok=True)
    for p in files:
        get(p, os.path.join(d, p.split("/")[-1]))
    print(f"{i+1}/{len(plan)} {singer} {tech} files={len(files)}", flush=True)
print("ALLDONE", flush=True)
