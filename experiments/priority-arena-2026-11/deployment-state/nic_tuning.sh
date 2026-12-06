#!/usr/bin/env bash
# Tomislav-RetCtx (user 2026-11-11: "go ahead and do the enlargement, if that is something that one could reasonably
# expect in a production environment"): fixed receive-path tuning of every node's cluster NIC (the 10.10.1.x interface,
# bnx2, 8 RX queues, 8 CPUs), against the RX-ring overflow found in the spike investigation (node-3 rx_fw_discards ==
# usertimeline-db retransmissions; one CPU doing all VXLAN receive work):
#   * RX ring 255 -> 2040 (the NIC's maximum; ethtool -G resets the NIC, so the link drops for a few seconds)
#   * RPS on every RX queue over all 8 CPUs (rps_cpus = ff), so the VXLAN receive work of one hardware queue is spread
# Not persistent across reboots: re-run "nic_tuning.sh apply" after any reboot. TX ring, coalescing, offloads unchanged.
# Usage: nic_tuning.sh apply | verify      (from node-0; acts on node-0..14 over ssh)
set -uo pipefail
NODES="0 1 2 3 4 5 6 7 8 9 10 11 12 13 14"; RING=2040; MASK=ff
remote_state='IF=$(ip -o -4 addr show | awk "/10\.10\.1\./{print \$2}")
ring=$(sudo -n ethtool -g $IF | awk "/^Current hardware settings/{c=1} c&&/^RX:/{print \$2; exit}")
masks=$(cat /sys/class/net/$IF/queues/rx-*/rps_cpus | sed "s/^0*//" | sort -u | tr "\n" " ")
echo "$IF ring=$ring rps=$masks"'
case ${1:-} in
  apply)
    for n in $NODES; do
      ssh -o BatchMode=yes node-$n 'IF=$(ip -o -4 addr show | awk "/10\.10\.1\./{print \$2}")
        cur=$(sudo -n ethtool -g $IF | awk "/^Current hardware settings/{c=1} c&&/^RX:/{print \$2; exit}")
        [ "$cur" = '$RING' ] || sudo -n setsid ethtool -G $IF rx '$RING' > /dev/null 2>&1 < /dev/null &
        wait
        for q in /sys/class/net/$IF/queues/rx-*; do echo '$MASK' | sudo -n tee $q/rps_cpus > /dev/null; done' || echo "node-$n: ssh returned non-zero"
      # the ring change resets the NIC: wait until the node answers on the cluster network again
      for i in $(seq 1 60); do ping -c1 -W1 -q $(getent hosts node-$n | awk '{print $1}') > /dev/null 2>&1 && break; sleep 1; done
      echo "node-$n: $(ssh -o BatchMode=yes -o ConnectTimeout=10 node-$n "$remote_state")"
    done ;;
  verify)
    bad=0
    for n in $NODES; do
      s=$(ssh -o BatchMode=yes -o ConnectTimeout=10 node-$n "$remote_state")
      echo "node-$n: $s"
      echo "$s" | grep -q "ring=$RING rps=$MASK $" || bad=1
    done
    [ $bad = 0 ] && echo "NIC TUNING OK" || { echo "NIC TUNING MISSING"; exit 1; } ;;
  *) echo "usage: $0 apply | verify"; exit 2 ;;
esac
