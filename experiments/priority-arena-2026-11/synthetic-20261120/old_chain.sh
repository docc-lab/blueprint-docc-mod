#!/bin/bash
# Old priority processor pipeline (old.yaml: priorityotlp, priority, batch, priority/queue, otlp) through the same evict900 and outage60
# scenarios as the arena's existing packed runs. Internal metrics are scraped every second on the agent node.
O=/users/tomislav/deployments/prioab-20261120
AB=/users/tomislav/opentelemetry-collector-contrib/receiver/priorityarenareceiver/testbed/ab
for sc in evict900 outage60; do
  ssh -o BatchMode=yes node-1 "setsid bash -c 'exec -a prioab-scraper bash -c \"while true; do t=\\\$(date +%s.%N); curl -s -m 1 localhost:18888/metrics | grep -E \\\"^otelcol_(exporter_(send_failed|enqueue_failed|sent)_spans|receiver_(refused|accepted)_spans|exporter_queue_size|processor_(incoming|outgoing|refused|dropped)_items|process_runtime_heap_alloc_bytes|process_memory_rss)\\\" | sed \\\"s/^/\\\$t /\\\"; sleep 1; done\"' > ~/prioab/out/metrics-$sc.txt 2>&1 < /dev/null &"
  python3 $AB/run_ab.py old $sc --out $O/packing/old/$sc --hp-fraction 0.33 --drain 30 --binary prioritycol.packed
  ssh -o BatchMode=yes node-1 "pkill -f prioab-scraper; true"
  scp -q node-1:prioab/out/metrics-$sc.txt $O/packing/old/$sc/old/metrics.txt
  echo "$(date -u +%FT%TZ) done $sc"
done
echo ALL_DONE
