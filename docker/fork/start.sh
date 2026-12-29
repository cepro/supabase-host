#!/bin/sh
# Start part of the stack. Always runs the preflight first and stops if it fails.
#   ./start.sh data [--debug]   PostgREST, PostGraphile, Kong        (gate 2)
#   ./start.sh auth [--debug]   adds the auth service and mail sink  (gate 3)
#   ./start.sh java             the Java service, natively           (gate 4)
#   ./start.sh home             Supabase home, the local front page (gate 6)
# --debug also publishes PostgREST on 8224 and auth on 8225, bypassing Kong.
set -eu
cd "$(dirname "$0")"
. ./lib.sh
usage() { echo "usage: ./start.sh data|auth [--debug] | java | home" >&2; exit 2; }
what=${1:-}; opt=${2:-}
case "$what" in data|auth|java|home) ;; *) usage;; esac
case "$opt" in "") ;; --debug) case "$what" in java|home) usage;; esac; DC_EXTRA="-f docker-compose.debug.yml";; *) usage;; esac

./render-kong.sh
./preflight.sh || exit 1

if [ "$what" = java ]; then
  if lsof -nP -iTCP:$JAVA_PORT -sTCP:LISTEN >/dev/null 2>&1; then echo "port $JAVA_PORT is already in use; not starting" >&2; exit 1; fi
  ./check-queues.sh || exit 1
  JAVA_HOME=$(/usr/libexec/java_home -v 17)
  # The log holds residents' data (the service logs at DEBUG), so keep it owner-only.
  umask 077; mkdir -p run
  here=$(pwd)
  # Clean environment: only java.env, read as plain KEY=VALUE lines and never evaluated.
  set -- PATH="$JAVA_HOME/bin:$PATH" HOME="$HOME" JAVA_HOME="$JAVA_HOME"
  while IFS= read -r line; do
    case "$line" in ""|\#*) ;; *=*) set -- "$@" "$line";; esac
  done < "$SECRETS/java.env"
  cd "$JAVA_REPO"
  nohup env -i "$@" ./mvnw -q spring-boot:run -Dspring-boot.run.profiles=fork > "$here/$JAVA_LOG" 2>&1 < /dev/null &
  echo $! > "$here/$JAVA_PID"
  cd "$here"
  i=0
  until lsof -nP -iTCP:$JAVA_PORT -sTCP:LISTEN >/dev/null 2>&1; do
    kill -0 "$(cat $JAVA_PID)" 2>/dev/null || { echo "the Java service exited; see $JAVA_LOG" >&2; rm -f "$JAVA_PID"; exit 1; }
    i=$((i+1)); [ $i -lt 90 ] || { echo "not listening after 180 s; see $JAVA_LOG, then ./stop.sh" >&2; exit 1; }
    sleep 2
  done
  echo "Java service is listening on $JAVA_PORT; log in $JAVA_LOG"
elif [ "$what" = home ]; then
  if lsof -nP -iTCP:8226 -sTCP:LISTEN >/dev/null 2>&1; then echo "port 8226 is already in use; not starting" >&2; exit 1; fi
  umask 077; mkdir -p run
  here=$(pwd)
  # Clean environment. The repo's own .env is never read: it points at production's Kong.
  set -- PATH="$PATH" HOME="$HOME" STACK_ENV=local HOST=127.0.0.1 PORT=8226 KONG_BASE_URL=http://localhost:$KONG_PORT KONG_URL=http://localhost:$KONG_PORT FORK_REPORT="$here/fork-report.py" \
    SUPABASE_ANON_KEY="$(sed -n 's/^ANON_KEY=//p' "$SECRETS/stack.env")"
  cd "$HOME_REPO"
  nohup env -i "$@" deno run --allow-net --allow-env --allow-read "--allow-run=$here/fork-report.py" --watch main.ts > "$here/$HOME_LOG" 2>&1 < /dev/null &
  echo $! > "$here/$HOME_PID"
  cd "$here"
  i=0
  until curl -sf -m 2 -o /dev/null http://127.0.0.1:8226/health; do
    i=$((i+1)); [ $i -lt 30 ] || { echo "not answering after 30 s; see $HOME_LOG, then ./stop.sh" >&2; exit 1; }
    sleep 1
  done
  echo "Supabase home is on http://localhost:8226; through Kong at http://localhost:$KONG_PORT"
elif [ "$what" = data ]; then
  dc up -d --build rest postgraphile kong
  dc --profile auth ps
else
  dc --profile auth up -d --build
  dc --profile auth ps
fi
echo "Now run ./audit.sh"
