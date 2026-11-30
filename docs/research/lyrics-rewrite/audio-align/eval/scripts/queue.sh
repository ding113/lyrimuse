#!/bin/bash
# Sequential job queue. Each line of $1: <env> <model> <lang> <conds> <protos>
# Every job runs in its own process under /usr/bin/time -l (peak memory footprint is parsed from the log).
source "$(dirname "$0")/env.sh"
LOGD="${LOGDIR:-$AE/logs/runs}"; mkdir -p "$LOGD"
while read -r env model lang conds protos; do
  [ -z "$env" ] && continue; [[ "$env" == \#* ]] && continue
  tag="${lang}_${model}_${conds//,/+}_${protos//,/+}"
  [ -f "$LOGD/$tag.done" ] && continue
  echo "$(date +%H:%M:%S) START $tag"
  /usr/bin/time -l "$AE/envs/$env/bin/python" -I "$AE/scripts/run_aligner.py" "$model" "$lang" "$conds" "$protos" \
      > "$LOGD/$tag.log" 2>&1 && touch "$LOGD/$tag.done"
  echo "$(date +%H:%M:%S) END $tag rc=$? $(grep -E 'peak memory footprint' $LOGD/$tag.log | awk '{print $1}')"
done < "$1"
echo QUEUE_DONE
