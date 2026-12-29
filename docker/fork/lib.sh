# Shared by the stack's scripts. Source it from this folder; it starts nothing.
KONG_PORT=8221
JAVA_PORT=8222

# The workspace: the nearest folder above this one that holds the repos the stack needs. Found by
# looking, so the same files work in _local/myenergy-fork and in supabase-host/docker/fork.
ROOT=$(pwd)
until [ -d "$ROOT/supabase-host" ] && [ -d "$ROOT/simt-j-myenergyservice" ]; do
  [ "$ROOT" != / ] || { echo "no folder above here holds supabase-host and simt-j-myenergyservice" >&2; exit 1; }
  ROOT=$(dirname "$ROOT")
done
SECRETS=$ROOT/.secrets/myenergy-fork
# Which database is the fork, and which must never be used. Empty if the file or line is missing;
# the preflight, audit.sh and check-queues.sh then refuse, and stop.sh still works.
id_of() { sed -n "s/^$1=//p" "$SECRETS/ids.env" 2>/dev/null || true; }
FORK_ID=$(id_of FORK_ID); PROD_ID=$(id_of PROD_ID); RETIRED_IDS=$(id_of RETIRED_IDS)
JAVA_REPO=$ROOT/simt-j-myenergyservice
FORK_PROPS=$JAVA_REPO/src/main/resources/application-fork.properties
JAVA_PID=run/java.pid
JAVA_LOG=run/java.log
HOME_REPO=$ROOT/simt-supabase-home
HOME_PID=run/home.pid
HOME_LOG=run/home.log

# Docker Compose lets a shell variable override --env-file, so always run it with a clean
# environment and named files. Otherwise a stray FORK_HOST could redirect the whole stack.
dc() {
  env -i PATH="$PATH" HOME="$HOME" POSTGRAPHILE_BUILD="$ROOT/supabase-host/fly/postgraphile" \
    docker compose -p myenergy-fork -f docker-compose.yml ${DC_EXTRA:-} --env-file "$SECRETS/stack.env" "$@"
}
