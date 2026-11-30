#!/bin/bash
# Sequential, resumable download of the JamendoLyrics English subset.
#  (1) audio from the official Jamendo download endpoint for each listed track id
#  (2) the dataset's own hosted mp3 (HF jamendolyrics/jamendolyrics @ fixed revision) for timing verification
source "$(dirname "$0")/env.sh"
OUT1=$AE/dl/jamendo-audio; OUT2=$AE/dl/jamendolyrics-hf/subsets/en/mp3; mkdir -p $OUT1 $OUT2
REV=de188c963fd4539bc769b3feb83582e5a9595e36
while read tid name; do
  for k in 1 2 3; do curl -sSfL -C - --retry 3 -o "$OUT1/$name.mp3" "https://prod-1.storage.jamendo.com/download/track/$tid/mp32/" && break; sleep 5; done || echo "FAIL jamendo $tid"
  sleep 1
done < $AE/dl/jamendolyrics-hf/en_tracks.txt
while read tid name; do
  for k in 1 2 3; do curl -sSfL -C - --retry 3 -o "$OUT2/$name.mp3" "https://huggingface.co/datasets/jamendolyrics/jamendolyrics/resolve/$REV/subsets/en/mp3/$name.mp3" && break; sleep 5; done || echo "FAIL hf $name"
done < $AE/dl/jamendolyrics-hf/en_tracks.txt
echo ALLDONE
