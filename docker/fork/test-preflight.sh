#!/bin/sh
# Prove the preflight can fail. Copies the stack to an owner-only temporary folder, breaks one
# thing at a time and checks that the preflight refuses for the right reason. Starts nothing,
# changes nothing here, and removes the copy when it ends.
set -u
umask 077
cd "$(dirname "$0")"
. ./lib.sh
root=$ROOT
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT INT TERM
W=$T/_local/myenergy-fork; S=$T/.secrets/myenergy-fork; P=$T/simt-j-myenergyservice/src/main/resources; H=$T/simt-supabase-home
fails=0
reset() {
  rm -rf "$T/_local" "$T/.secrets" "$T/simt-j-myenergyservice" "$H"
  mkdir -p "$W/rendered" "$S" "$P" "$H/lib" "$H/routes"
  cp -p "$root/simt-supabase-home/lib/local-stack.ts" "$H/lib/"; cp -p "$root/simt-supabase-home/routes/fork.ts" "$H/routes/"
  cp -p ./*.sh ./*.yml "$W/"; cp -p rendered/kong.yml "$W/rendered/"
  cp -p "$root"/.secrets/myenergy-fork/*.env "$S/"
  cp -p "$root/simt-j-myenergyservice/src/main/resources/application-fork.properties" "$P/"
  [ -e "$T/supabase-host" ] || ln -s "$root/supabase-host" "$T/supabase-host"
}
# expect <name> <text that must be in a FAIL line> [VAR=value ...]
expect() {
  name=$1; want=$2; shift 2
  out=$(env "$@" "$W/preflight.sh" 2>&1); rc=$?
  if [ $rc -ne 0 ] && printf '%s\n' "$out" | grep 'FAIL' | grep -qF -- "$want"; then echo "  ok    refused: $name"
  else echo "  WRONG not refused for the right reason: $name (exit $rc)"; fails=$((fails+1)); fi
}
edit() { f=$1; shift; sed -i '' "$@" "$f"; }

reset
"$W/preflight.sh" >/dev/null 2>&1 && echo "  ok    unbroken copy passes" || { echo "  WRONG unbroken copy fails"; fails=$((fails+1)); }

expect "shell FORK_HOST override" "unset these shell variables first: FORK_HOST" FORK_HOST=shell-override.example
edit "$S/stack.env" 's/^JWT_SECRET=.*/JWT_SECRET=super-secret-jwt-token-with-at-least-32-characters-long/'
expect "public default signing secret" "signing secret is the public default"
reset; edit "$S/stack.env" 's/^FORK_HOST=.*/FORK_HOST=elsewhere.example/'
expect "unknown database host" "resolved: a database address is not the fork"
reset; edit "$S/stack.env" 's/^\(SERVICE_ROLE_KEY=.*\)....$/\1AAAA/'
expect "service key not signed here" "SERVICE_ROLE_KEY is not"
reset; edit "$S/java.env" 's/^SUPABASEJWTSECRET=.*/SUPABASEJWTSECRET=other/'
expect "java.env secret differs" "java.env and stack.env disagree"
reset; edit "$W/rendered/kong.yml" 's#http://localhost:8226#https://example.com#'
expect "foreign Kong origin" "a Kong cors plugin allows other origins"
reset; awk '/name: cors *$/&&!d{print;getline;getline;for(i=0;i<7;i++)getline;d=1;next}1' "$W/rendered/kong.yml" > "$T/k" && cp "$T/k" "$W/rendered/kong.yml"
expect "Kong cors plugin with no origin limit" "a Kong cors plugin allows other origins"
reset; edit "$W/docker-compose.debug.yml" 's/127.0.0.1:8224/0.0.0.0:8224/'
expect "port open to the network" "resolved: a port is not bound to 127.0.0.1"
reset; echo 'spring.datasource.url=jdbc:postgresql://elsewhere.example:5432/x' >> "$P/application-fork.properties"
expect "other database in application-fork.properties" "database host is not the fork"
reset; echo 'stripeSecretKey=sk_live_x' >> "$P/application-fork.properties"
expect "live Stripe key in application-fork.properties" "'sk_live_' found"
reset; rm "$P/application-fork.properties"
expect "fork profile missing" "missing application-fork.properties"
reset; rm "$H/lib/local-stack.ts"
expect "Supabase home on the wrong branch" "simt-supabase-home has no local pages"
reset; edit "$S/java.env" '/^TOPUPMETERSUKXAPITOKEN=/d'
expect "Topupmeters token missing" "TOPUPMETERSUKXAPITOKEN is missing"
reset; edit "$S/java.env" 's#^DOCUSEAL_API_URL=.*#DOCUSEAL_API_URL=https://api.docuseal.com#'
expect "real DocuSeal address" "DocuSeal address is not local"
reset; edit "$S/java.env" '/^SERVER_ADDRESS=/d'
expect "Java service on every interface" "SERVER_ADDRESS is not 127.0.0.1"

reset; rm "$S/ids.env"
expect "ids file missing" "FORK_ID is missing or malformed"
reset; edit "$S/ids.env" 's/^FORK_ID=.*/FORK_ID=/'
expect "fork id empty" "FORK_ID is missing or malformed"
expect "fork id set only in the shell" "FORK_ID is missing or malformed" FORK_ID="$FORK_ID"
reset; edit "$S/ids.env" '/^PROD_ID=/d'
expect "production id missing" "PROD_ID is missing or malformed"
reset; edit "$S/ids.env" "s/^FORK_ID=.*/FORK_ID=$PROD_ID/"
expect "fork id is production's" "FORK_ID is production's id or a retired one"
reset; echo "# $PROD_ID" >> "$S/java.env"
expect "production id in the settings" "'$PROD_ID' found in"
for r in $RETIRED_IDS; do reset; echo "# $r" >> "$S/java.env"; expect "retired id in the settings" "'$r' found in"; done

[ $fails -eq 0 ] && echo "test-preflight: PASS" || { echo "test-preflight: $fails WRONG"; exit 1; }
