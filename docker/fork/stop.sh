#!/bin/sh
# Stop the Java service and Supabase home, and remove every container in the stack. Leaves the fork and the env
# files alone.
set -eu
cd "$(dirname "$0")"
. ./lib.sh
if [ -f "$JAVA_PID" ]; then
  pid=$(cat "$JAVA_PID")
  # Only stop the process we started: check that it is still our Maven run.
  if ps -o command= -p "$pid" 2>/dev/null | grep -q 'spring-boot:run'; then
    pkill -TERM -P "$pid" 2>/dev/null || true
    kill "$pid" 2>/dev/null || true
    echo "stopped the Java service"
  fi
  rm -f "$JAVA_PID"
fi
if [ -f "$HOME_PID" ]; then
  pid=$(cat "$HOME_PID")
  if ps -o command= -p "$pid" 2>/dev/null | grep -q 'deno run .*main.ts'; then kill "$pid" 2>/dev/null || true; echo "stopped Supabase home"; fi
  rm -f "$HOME_PID"
fi
dc --profile auth down --remove-orphans
