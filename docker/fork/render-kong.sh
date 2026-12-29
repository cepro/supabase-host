#!/bin/sh
# Render the local Kong config from production's (supabase-host/fly/kong/kong.yml), so the routes
# stay the same as production and only the upstream addresses, the keys and the allowed browser origins differ.
set -eu
cd "$(dirname "$0")"
. ./lib.sh
SRC=$ROOT/supabase-host/fly/kong/kong.yml
ENVF=$SECRETS/stack.env
[ -f "$SRC" ] && [ -f "$ENVF" ] || { echo "render-kong: missing $SRC or $ENVF" >&2; exit 1; }
ANON=$(sed -n 's/^ANON_KEY=//p' "$ENVF"); SERVICE=$(sed -n 's/^SERVICE_ROLE_KEY=//p' "$ENVF")
mkdir -p rendered
umask 077
sed -e 's#supabase-auth-\$ENVIRONMENT\.flycast:9999#auth:9999#g' \
    -e 's#supabase-rest-\$ENVIRONMENT\.flycast:3000#rest:3000#g' \
    -e 's#supabase-postgraphile-\$ENVIRONMENT\.flycast:5000#postgraphile:5000#g' \
    -e 's#supabase-home-\$ENVIRONMENT\.flycast:8000#host.docker.internal:8226#g' \
    -e "s#\\\$SUPABASE_ANON_KEY#$ANON#g" -e "s#\\\$SUPABASE_SERVICE_KEY#$SERVICE#g" \
    -e 's#\$DASHBOARD_USERNAME#local#g' -e 's#\$DASHBOARD_PASSWORD#local#g' \
    "$SRC" | awk '
  # Production leaves cors at its default, any origin. Here only the local apps may read replies.
  { print }
  /^ *- name: cors *$/ {
    pad = $0; sub(/- name: cors *$/, "", pad)
    print pad "  config:"; print pad "    origins:"
    n = split("http://waterlilies.localhost:8220 http://hazelmead.localhost:8220 " \
              "http://waterlilies.localhost:8650 http://hazelmead.localhost:8650 " \
              "http://localhost:8226", o, " ")
    for (i = 1; i <= n; i++) print pad "      - " o[i]
  }' > rendered/kong.yml
if grep -nE '\$[A-Z_]+|flycast|fly\.dev' rendered/kong.yml | grep -v '^\s*[0-9]*:\s*#' ; then
  echo "render-kong: unrendered variable or Fly hostname left in rendered/kong.yml" >&2; exit 1
fi
echo "render-kong: wrote rendered/kong.yml"
