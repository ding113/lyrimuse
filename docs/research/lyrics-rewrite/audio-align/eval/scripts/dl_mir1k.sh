#!/bin/bash
# Internet Archive capture (2026-01-31) of the official MIR-1K URL http://mirlab.org/dataset/public/MIR-1K.zip
# (the official path returns 404 as of 2026-11-29). Sequential, resumable; verifies the expected size.
cd "$1"
U="https://web.archive.org/web/20260131162639id_/http://mirlab.org/dataset/public/MIR-1K.zip"
WANT=1022400042
for i in $(seq 1 60); do
  have=$(stat -f %z MIR-1K.zip 2>/dev/null || echo 0)
  [ "$have" = "$WANT" ] && { echo DONE; exit 0; }
  curl -sS --http1.1 -fL -C - -m 3600 -o MIR-1K.zip "$U"; echo "attempt $i rc=$? size=$(stat -f %z MIR-1K.zip)"; sleep 10
done
echo FAILED; exit 1
