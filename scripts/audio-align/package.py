"""Pack installed models into the zip archives the app downloads (Settings › Lyrics › Timing & Breaks › Audio Alignment).

usage: package.py [model-id ...] [--root DIR] [--out DIR]
  --root  installed models (default: the app's models/audio-align, same as install.py)
  --out   where to write <id>.zip (default: $AA_WORK/release)

Each archive unpacks to <id>/ and holds what the app reads at run time, plus the licence files: metadata.json, LICENSE,
ATTRIBUTION.md, the default variant's .mlpackage, frontend/ and the tokenizer file when metadata names one. Test vectors
and the other variants stay out. The default variant is checked against its sha256_tree in metadata.json before packing.

Upload the archives to a release of this repository whose tag does not start with "v" (release.yml builds the app on
v* tags), not marked latest (the app's update feed reads releases/latest), then put the printed size and sha256 of each
archive into AudioAlignModelCatalog (lyrimuse/Sources/LyrimuseCore/AudioAlign/AlignModelDownload.swift).
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from aa_common import INSTALL_ROOT, read_json, sha256_file, sha256_tree, tree_size  # noqa: E402

# The models the app offers for download, in download order.
DEFAULT_IDS = ["mdx-voc-ft", "dolphin-base-ctc", "wav2vec2-large-960h-lv60-self"]
REQUIRED = ["metadata.json", "LICENSE", "ATTRIBUTION.md"]


def pack(root, mid, out):
    src = os.path.join(root, mid)
    meta = read_json(os.path.join(src, "metadata.json"))
    if meta.get("id") != mid:
        sys.exit(f"{mid}: metadata id is {meta.get('id')!r}")
    variants = [v for v in meta["variants"] if v.get("default")]
    if len(variants) != 1:
        sys.exit(f"{mid}: expected one default variant, found {len(variants)}")
    variant = variants[0]
    pkg = os.path.join(src, variant["file"])
    got = sha256_tree(pkg)
    if got != variant["sha256_tree"]:
        sys.exit(f"{mid}: {variant['file']} sha256_tree {got} does not match metadata {variant['sha256_tree']}")

    files = list(REQUIRED) + [variant["file"]]
    if os.path.isdir(os.path.join(src, "frontend")):
        files.append("frontend")
    tokenizer = (meta.get("ctc") or {}).get("tokenizer_file")
    if tokenizer:
        files.append(tokenizer)
    for rel in files:
        if not os.path.exists(os.path.join(src, rel)):
            sys.exit(f"{mid}: missing {rel}")

    with tempfile.TemporaryDirectory() as tmp:
        stage = os.path.join(tmp, mid)
        os.makedirs(stage)
        for rel in files:
            a, b = os.path.join(src, rel), os.path.join(stage, rel)
            if os.path.isdir(a):
                shutil.copytree(a, b)
            else:
                shutil.copy2(a, b)
        archive = os.path.join(out, f"{mid}.zip")
        if os.path.exists(archive):
            os.remove(archive)
        # No resource forks, extended attributes, quarantine flags or ACLs: the archive holds plain files only.
        subprocess.run(["/usr/bin/ditto", "-c", "-k", "--norsrc", "--noextattr", "--noqtn", "--noacl", "--keepParent",
                        stage, archive], check=True)
        installed = tree_size(stage)
    return dict(id=mid, file=os.path.basename(archive), archive_bytes=os.path.getsize(archive),
                installed_bytes=installed, sha256=sha256_file(archive), files=sorted(files))


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("ids", nargs="*", default=DEFAULT_IDS)
    ap.add_argument("--root", default=INSTALL_ROOT)
    ap.add_argument("--out", default=os.path.join(os.environ.get("AA_WORK", "."), "release"))
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    results = [pack(a.root, mid, a.out) for mid in a.ids]
    with open(os.path.join(a.out, "packages.json"), "w") as f:
        json.dump(results, f, indent=1)
        f.write("\n")
    for r in results:
        print(f"{r['file']}: {r['archive_bytes']} bytes, installed {r['installed_bytes']} bytes, sha256 {r['sha256']}")
    print(f"wrote {os.path.join(a.out, 'packages.json')}")


if __name__ == "__main__":
    main()
