#!/bin/sh
# Make DNS lookups survive lost upstream replies.
#
# Docker points the container at its embedded resolver (127.0.0.11), which
# forwards to the upstreams the gateway set (HostConfig.Dns, e.g. 1.1.1.1 then
# 8.8.8.8) one at a time, waiting 4 s on each. glibc's default is to wait 5 s
# for 127.0.0.11. So a single dropped UDP reply from the first upstream stalls
# the lookup ~4 s, and an outage of that upstream stalls every lookup 4 s.
#
# This keeps 127.0.0.11 first (it is the only thing that resolves container
# names such as the gateway) and lists the same public upstreams after it, in
# the opposite order to Docker's, with a 1 s timeout. When the embedded
# resolver stalls, glibc moves on after 1 s and asks the other provider
# directly. Measured with injected loss: worst case ~1 s instead of 4 s, and no
# failures with either upstream fully down. Only the upstreams Docker already
# had are used, so the agent still cannot reach the host's tailnet resolver.
#
# Docker regenerates /etc/resolv.conf on every container start, so this runs on
# every boot (agent-dns.service). /etc/resolv.conf is a bind mount: write it in
# place, never rename over it. Idempotent.
set -eu

CONF=/etc/resolv.conf
MARK='# agent-dns: managed'

# 1) Send DNS without the IP Don't-Fragment flag. Docker's embedded resolver
# forwards from inside this network namespace, and on this network UDP to
# 1.1.1.1 that carries DF periodically goes unanswered for ~60 s at a time,
# while the same queries without DF are answered (measured: 14 failed lookups
# with DF vs 0 without, over 30 min). The setting is per network namespace and
# a container start creates a fresh one, so it is applied on every boot. It
# also turns off path-MTU discovery for this container's TCP, which is
# harmless at a standard 1500-byte path MTU.
sysctl -qw net.ipv4.ip_no_pmtu_disc=1 2>/dev/null || echo "agent-dns: could not set ip_no_pmtu_disc" >&2

# 2) Already rewritten since the last start? Docker's regenerated file lacks the mark.
grep -qF "$MARK" "$CONF" 2>/dev/null && exit 0

# Docker records the upstreams it forwards to, in order, as "# ExtServers: [a b]"
# (entries may carry a scheme, e.g. "host(127.0.0.53)", for the host resolver).
ext=$(sed -n 's/^# ExtServers: \[\(.*\)\]$/\1/p' "$CONF" | head -1)
servers=""
for s in $ext; do
  case "$s" in
    *[!0-9.]*|127.*) ;;  # skip non-IPv4 / host-internal entries (e.g. the host's own resolver)
    *) servers="$s $servers" ;;  # prepend -> reverse of Docker's order
  esac
done
[ -n "$servers" ] || servers="8.8.8.8 1.1.1.1"

{
  echo "$MARK (see /usr/local/bin/agent-dns). Rewritten from Docker's file on every boot."
  echo "nameserver 127.0.0.11"
  n=1
  for s in $servers; do
    [ "$n" -ge 3 ] && break  # glibc uses at most 3 nameservers
    echo "nameserver $s"
    n=$((n + 1))
  done
  echo "options edns0 trust-ad ndots:0 timeout:1 attempts:2"
  echo
  echo "# Docker's original:"
  sed 's/^/# /' "$CONF"
} > "$CONF.agent-dns.tmp"
cat "$CONF.agent-dns.tmp" > "$CONF"
rm -f "$CONF.agent-dns.tmp"
