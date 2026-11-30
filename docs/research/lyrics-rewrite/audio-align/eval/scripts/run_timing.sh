#!/bin/bash
# Isolated timing pass: run ONLY when no other job uses the GPU/ANE.
# 1) every aligner on htdemucs_ft vocals, RT + SEG protocols -> results/raw_timing, logs/timing
# 2) 10 s window separation latency for both separators
# 3) full-song separation of 3 English songs per separator -> results/sep_times_isolated.csv
source "$(dirname "$0")/env.sh"
export AE_RAW=$AE/results/raw_timing LOGDIR=$AE/logs/timing
$AE/scripts/queue.sh $AE/scripts/queue_timing.txt
: > $AE/results/sep_window_latency.csv
$AE/envs/main/bin/python -I $AE/scripts/sep_window_timing.py htdemucs_ft 2>&1 | grep latency
$AE/envs/sep/bin/python -I $AE/scripts/sep_window_timing.py mdx 2>&1 | grep latency
S3="Avercage_-_Embers,HILA_-_Give_Me_the_Same,Rxbyn_-_Bad_Side"
n0=$(wc -l < $AE/results/sep_times.csv)
/usr/bin/time -l $AE/envs/main/bin/python -I $AE/scripts/separate.py htdemucs_ft en $S3 > $AE/logs/timing/sep_htdemucs_iso.log 2>&1
/usr/bin/time -l $AE/envs/sep/bin/python -I $AE/scripts/separate.py mdx en $S3 > $AE/logs/timing/sep_mdx_iso.log 2>&1
{ head -1 $AE/results/sep_times.csv; tail -n +$((n0 + 1)) $AE/results/sep_times.csv; } > $AE/results/sep_times_isolated.csv
head -n $n0 $AE/results/sep_times.csv > $AE/results/sep_times.tmp && mv $AE/results/sep_times.tmp $AE/results/sep_times.csv
grep "peak memory" $AE/logs/timing/sep_*_iso.log
echo TIMING_DONE
