#!/bin/bash
# After the English pass-2 queue and the Mandarin GPU queue are both done, run the extra GPU queue;
# after the Mandarin CPU queue is done, run the extra CPU queue (zhgt data must exist by then).
A=/private/tmp/claude-501/-Users-ding-Github-lyrimuse/368424d2-e411-4492-9028-d223d51b07c6/scratchpad/aligneval
( until grep -q QUEUE_DONE $A/logs/queue_zh_cpu.log 2>/dev/null && [ -d $A/work/data/zhgt ]; do sleep 30; done
  $A/scripts/queue.sh $A/scripts/queue_extra_cpu.txt > $A/logs/queue_extra_cpu.log 2>&1 ) &
until grep -q QUEUE_DONE $A/logs/queue_zh_gpu.log 2>/dev/null && [ -d $A/work/data/zhgt ]; do sleep 30; done
$A/scripts/queue.sh $A/scripts/queue_extra_gpu.txt > $A/logs/queue_extra_gpu.log 2>&1
wait
