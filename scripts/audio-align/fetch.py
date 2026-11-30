"""Download the source weights and licence texts from their official URLs and verify sha256.

usage: fetch.py [model-id ...] [--seed DIR ...]
  model-id   any of aa_common.MODEL_IDS (default: all)
  --seed DIR before downloading, look for a file with the same name, size and sha256 under DIR
             (e.g. an existing benchmark download) and copy it instead.
Files land in $AA_WORK/dl/<model-id>/ and $AA_WORK/dl/licenses/<name>/. Nothing downloaded is executed.
"""
import argparse
import os
import shutil
import sys
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from aa_common import DL, LICENSE_SOURCES, MODEL_IDS, REGISTRY, sha256_file  # noqa: E402

UA = "cantilena-audio-align-fetch/1.0"


def index_seeds(dirs):
    idx = {}
    for d in dirs:
        for dp, _, fn in os.walk(d, followlinks=True):
            for n in fn:
                idx.setdefault(n, []).append(os.path.join(dp, n))
    return idx


def download(url, dst):
    tmp = dst + ".part"
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=120) as r, open(tmp, "wb") as f:
        shutil.copyfileobj(r, f, length=1 << 20)
    os.replace(tmp, dst)


def ensure(group, spec, seeds):
    dst = os.path.join(DL, group, spec["name"])
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    if os.path.exists(dst) and sha256_file(dst) == spec["sha256"]:
        return "ok"
    for cand in seeds.get(spec["name"], []):
        real = os.path.realpath(cand)
        if spec.get("size_bytes") and os.path.getsize(real) != spec["size_bytes"]:
            continue
        if sha256_file(real) == spec["sha256"]:
            shutil.copyfile(real, dst)
            return f"seeded from {cand}"
    download(spec["url"], dst)
    got = sha256_file(dst)
    if got != spec["sha256"]:
        os.rename(dst, dst + ".bad")
        raise SystemExit(f"sha256 mismatch for {spec['url']}: got {got}, want {spec['sha256']}")
    return "downloaded"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("models", nargs="*", default=MODEL_IDS)
    ap.add_argument("--seed", action="append", default=[])
    a = ap.parse_args()
    seeds = index_seeds(a.seed)
    lic = set()
    for mid in a.models:
        reg = REGISTRY[mid]
        for spec in reg["files"]:
            print(f"{mid}/{spec['name']}: {ensure(mid, spec, seeds)}", flush=True)
        lic.update(reg["licenses"])
    for name in sorted(lic):
        spec = LICENSE_SOURCES[name]
        print(f"licenses/{name}/{spec['name']}: {ensure(os.path.join('licenses', name), spec, seeds)}", flush=True)


if __name__ == "__main__":
    main()
