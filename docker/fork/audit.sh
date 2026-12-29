#!/bin/sh
# After a start: show where the stack is actually connected. Read-only.
set -u
cd "$(dirname "$0")"
. ./lib.sh
echo "== containers"
dc --profile auth ps --format '{{.Service}}\t{{.State}}\t{{.Ports}}'
echo "== listening on this Mac in the stack's ports (must all be 127.0.0.1)"
for p in 8220 8221 8222 8223 8224 8225 8226 8227 8228 8650; do
  lsof -nP -iTCP:$p -sTCP:LISTEN 2>/dev/null | awk -v p=$p 'NR>1{print "  " p, $1, $9}' | sort -u
done
echo "== who is connected to the fork (read-only query)"
set -a; . ~/.simt/flux/tiger-prod-fork.env; set +a
case "$PGHOST" in ${FORK_ID}.*) ;; *) echo "  fork env file does not point at the fork; stopping"; exit 1;; esac
PGCONNECT_TIMEOUT=15 PGOPTIONS='-c default_transaction_read_only=on' psql -X -At -F '  ' -c \
 "select usename, coalesce(nullif(application_name,''),'-'), count(*) from pg_stat_activity where datname=current_database() group by 1,2 order by 1,2" | sed 's/^/  /'
echo "== outbound connections from the Java service, if running (must be the fork, localhost and, once a test key is set, Stripe's API)"
pid=$(lsof -nP -iTCP:$JAVA_PORT -sTCP:LISTEN 2>/dev/null | awk 'NR==2{print $2}')
if [ -z "${pid:-}" ]; then echo "  not running"; exit 0; fi
conns=$(lsof -nP -a -p "$pid" -iTCP -sTCP:ESTABLISHED 2>/dev/null | awk 'NR>1{print $9}' | grep -- '->' | sed 's/.*->//')
printf '%s\n' "$conns" | sort | uniq -c
# Tiger serves production and the fork from the same IP addresses, so an address proves nothing.
# The port and the fork's own session list do: every database connection must be in both.
port=$(sed -n 's/^FORK_PORT=//p' "$SECRETS/stack.env"); fork_ips=$(dig +short "$PGHOST")
other=$(printf '%s\n' "$conns" | grep -vE '^(127\.0\.0\.1|\[::1\]):' | while IFS= read -r c; do
  [ "${c##*:}" = "$port" ] && printf '%s\n' "$fork_ips" | grep -qxF -- "${c%:*}" || echo "$c"; done)
mine=$(printf '%s\n' "$conns" | grep -c ":$port\$")
theirs=$(PGCONNECT_TIMEOUT=15 PGOPTIONS='-c default_transaction_read_only=on' psql -X -At -c "select count(*) from pg_stat_activity where application_name='PostgreSQL JDBC Driver'")
[ "$mine" = "$theirs" ] && echo "  ok    $mine database connections here, $theirs seen by the fork" || { echo "  FAIL  $mine database connections here, $theirs seen by the fork"; exit 1; }
[ -z "$other" ] && echo "  ok    no other outside connection" || { echo "  CHECK outside connections that are not the fork (only Stripe's API is allowed): $other"; exit 1; }
