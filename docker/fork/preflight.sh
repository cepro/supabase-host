#!/bin/sh
# Preflight for the MyEnergy local stack. Refuses to let anything start unless every setting
# points at the dev fork and nothing names production. Fails closed: an unknown database host
# is a failure, not a warning. Prints names and counts only, never values.
set -u
cd "$(dirname "$0")"
. ./lib.sh
fail=0
bad() { echo "  FAIL  $*"; fail=1; }
ok()  { echo "  ok    $*"; }

echo "preflight: MyEnergy local stack on fork $FORK_ID"

# 1. Files exist and are owner-only.
for f in "$SECRETS/stack.env" "$SECRETS/java.env" "$SECRETS/ids.env"; do
  [ -f "$f" ] || { bad "missing $f"; continue; }
  mode=$(stat -f '%Lp' "$f")
  [ "$mode" = "600" ] && ok "$(basename "$f") is owner-only" || bad "$(basename "$f") has mode $mode, want 600"
done
# The ids everything below is checked against. Without them no check means anything, so refuse.
for n in FORK_ID PROD_ID; do
  eval "v=\$$n"
  case "$v" in ""|*[!a-z0-9]*) bad "$n is missing or malformed in ids.env";; *) ok "$n is set";; esac
done
case " $PROD_ID $RETIRED_IDS " in *" $FORK_ID "*) bad "FORK_ID is production's id or a retired one";; *) ok "FORK_ID is neither production nor retired";; esac
[ -f rendered/kong.yml ] || ./render-kong.sh >/dev/null 2>&1 || bad "could not render kong.yml"

# The Java service runs with its fork profile, which binds it to this Mac and to the local ports.
[ -f "$FORK_PROPS" ] && ok "the Java service has its fork profile" || bad "missing application-fork.properties; is simt-j-myenergyservice on a branch that has it?"
# On a branch without the local pages, Supabase home would show production's catalogue instead.
[ -f "$HOME_REPO/lib/local-stack.ts" ] && [ -f "$HOME_REPO/routes/fork.ts" ] && ok "Supabase home has its local pages" || bad "simt-supabase-home has no local pages; is it on a branch that has them?"

FILES="docker-compose.yml docker-compose.debug.yml rendered/kong.yml $SECRETS/stack.env $SECRETS/java.env $FORK_PROPS"
EXTRA=""
[ -f $ROOT/simt-communities-app/.env ] && [ "${INCLUDE_COMMUNITIES_APP:-0}" = "1" ] && EXTRA="$ROOT/simt-communities-app/.env"
[ -f $ROOT/simt-supabase-home/.env ]   && [ "${INCLUDE_HOME:-0}" = "1" ]            && EXTRA="$EXTRA $ROOT/simt-supabase-home/.env"

# 2. No production identifier anywhere in what the stack reads.
for pat in $PROD_ID $RETIRED_IDS '-mgf\.fly\.dev' '\.flycast' 'fly\.dev' 'smtp\.resend\.com' \
           'sk_live_' 'pk_live_' 'rk_live_' 'veva\.topupmeters' 'topupmeters\.co\.uk' 'STRIPE_COLLECT_KEY=.'; do
  hits=$(grep -lE -- "$pat" $FILES $EXTRA 2>/dev/null | tr '\n' ' ')
  [ -z "$hits" ] && ok "no '$pat'" || bad "'$pat' found in: $hits"
done

# 3. Every database address is the fork, and only the fork (allow-list, not deny-list).
hosts=$(grep -hoE '(postgres(ql)?://[^@ ]*@|jdbc:postgresql://)[A-Za-z0-9.-]+' $SECRETS/stack.env $SECRETS/java.env $FORK_PROPS 2>/dev/null \
        | sed -E 's#.*[@/]##' | sort -u)
fh=$(sed -n 's/^FORK_HOST=//p' "$SECRETS/stack.env")
for h in $hosts $fh; do
  case "$h" in ${FORK_ID}.*) ok "database host is the fork (${FORK_ID}…)";; *) bad "database host is not the fork: $h";; esac
done
[ -n "$fh" ] || bad "FORK_HOST is empty"
# compose must take its database host from FORK_HOST, never a literal
grep -E 'postgres://' docker-compose.yml docker-compose.debug.yml | grep -v '\${FORK_HOST}' >/dev/null && bad "docker-compose.yml has a literal database host" || ok "compose database addresses all use FORK_HOST"

# 4. Stripe: empty or a test key. DocuSeal and Topupmeters: dummy and dead.
sk=$(sed -n 's/^STRIPESECRETKEY=//p' "$SECRETS/java.env")
case "$sk" in ""|sk_test_*) ok "Stripe secret key is empty or a test key";; *) bad "Stripe secret key is not a test key";; esac
pk=$(sed -n 's/^STRIPEPUBLISHABLEKEY=//p' "$SECRETS/java.env")
case "$pk" in ""|pk_test_*) ok "Stripe publishable key is empty or a test key";; *) bad "Stripe publishable key is not a test key";; esac
[ "$(sed -n 's/^DOCUSEAL_API_KEY=//p' "$SECRETS/java.env")" = "local-dummy" ] && ok "DocuSeal key is the dummy" || bad "DocuSeal key is not the dummy"
case "$(sed -n 's/^DOCUSEAL_API_URL=//p' "$SECRETS/java.env")" in http://localhost:*) ok "DocuSeal address is local and dead";; *) bad "DocuSeal address is not local";; esac
[ -n "$(sed -n 's/^TOPUPMETERSUKXAPITOKEN=//p' "$SECRETS/java.env")" ] && ok "Topupmeters API token is set (dummy)" || bad "TOPUPMETERSUKXAPITOKEN is missing; the Java service would not boot"
case "$(sed -n 's/^TOPUPMETERSUKRESTURI=//p' "$SECRETS/java.env")" in http://localhost:*) ok "Topupmeters address is local and dead";; *) bad "Topupmeters address is not local";; esac

# 5. Mail goes only to the local sink.
grep -E 'GOTRUE_SMTP_HOST: mail$' docker-compose.yml >/dev/null && ok "auth mail host is the local sink" || bad "auth mail host is not the local sink"

# 6. Every published port binds 127.0.0.1.
loose=$(grep -hE '^\s*- "' docker-compose.yml docker-compose.debug.yml | grep -E '[0-9]+:[0-9]+"' | grep -v '"127\.0\.0\.1:' | wc -l | tr -d ' ')
[ "$loose" = "0" ] && ok "all published ports bind 127.0.0.1" || bad "$loose published port(s) not bound to 127.0.0.1"

[ "$(sed -n 's/^SERVER_ADDRESS=//p' "$SECRETS/java.env")" = "127.0.0.1" ] && ok "Java service binds 127.0.0.1" || bad "SERVER_ADDRESS is not 127.0.0.1; the Java service would listen on every interface"

# 7. The signing secret is private to this Mac, and every key is signed with it. Supabase's
#    published default would let any web page forge a service_role token for the database.
python3 - "$SECRETS/stack.env" "$SECRETS/java.env" rendered/kong.yml <<'PY' || fail=1
import base64, hashlib, hmac, json, sys
def env(p): return dict(l.rstrip("\n").split("=", 1) for l in open(p) if "=" in l and not l.startswith("#"))
s, j, kong = env(sys.argv[1]), env(sys.argv[2]), open(sys.argv[3]).read()
bad = []
def check(cond, good, wrong):
    print("  ok    " + good if cond else "  FAIL  " + wrong)
    if not cond: bad.append(wrong)
b64 = lambda x: base64.urlsafe_b64decode(x + "=" * (-len(x) % 4))
sec = s.get("JWT_SECRET", "")
# sha256 of Supabase's published default secret
check(hashlib.sha256(sec.encode()).hexdigest() != "a064b502e61d27e94b8717290e5e1b32e36720e9fbdf952ec81a84c07128cb37" and len(sec) >= 40,
      "signing secret is long and not the public default", "signing secret is the public default, or too short")
for name, role in (("ANON_KEY", "anon"), ("SERVICE_ROLE_KEY", "service_role"), ("BACKEND_KEY", "public_backend")):
    try:
        h, p, sig = s[name].split(".")
        good = hmac.compare_digest(hmac.new(sec.encode(), f"{h}.{p}".encode(), hashlib.sha256).digest(), b64(sig))
        c = json.loads(b64(p)); good = good and c.get("iss") == "myenergy-fork-local" and c.get("role") == role
    except Exception: good = False
    check(good, f"{name} is a local {role} key", f"{name} is not a {role} key signed here")
same = (j.get("SUPABASEJWTSECRET"), j.get("SUPABASEAPIANONKEY"), j.get("SUPABASEAPIBACKENDKEY")) == (sec, s.get("ANON_KEY"), s.get("BACKEND_KEY"))
check(same, "java.env uses the same secret and keys", "java.env and stack.env disagree on the secret or keys")
check(s.get("ANON_KEY", "?") in kong and s.get("SERVICE_ROLE_KEY", "?") in kong, "kong.yml has the current keys", "kong.yml has old keys; run ./render-kong.sh")
lines = [l for l in kong.splitlines() if not l.lstrip().startswith("#")]
cors = [i for i, l in enumerate(lines) if l.strip() == "- name: cors"]
origins = [l.strip()[2:] for l in lines if l.strip().startswith("- http") or l.strip() in ("- '*'", '- "*"', "- *")]
check(cors and all(lines[i + 2].strip() == "origins:" for i in cors) and all(".localhost:" in o or o.startswith("http://localhost:") for o in origins),
      f"all {len(cors)} Kong cors plugins allow only local origins", "a Kong cors plugin allows other origins")
sys.exit(1 if bad else 0)
PY

# 8. Nothing in the calling shell shadows a stack setting. The start uses a clean environment
#    anyway; this catches a hand-run Compose and a setting someone believes is in force.
shadow=""
for v in $(sed -nE 's/^([A-Za-z_][A-Za-z0-9_]*)=.*/\1/p' "$SECRETS/stack.env" "$SECRETS/java.env" 2>/dev/null) \
         COMPOSE_FILE COMPOSE_PROFILES COMPOSE_PROJECT_NAME COMPOSE_ENV_FILES; do
  printenv "$v" >/dev/null 2>&1 && shadow="$shadow $v"
done
[ -z "$shadow" ] && ok "no shell variable shadows a stack setting" || bad "unset these shell variables first:$shadow"

# 9. What Compose will really run, after substitution: same rules again on the resolved result.
DC_EXTRA="-f docker-compose.debug.yml" dc --profile auth config --format json 2>/dev/null | python3 -c '
import json, re, sys
fork, banned = sys.argv[1], sys.argv[2].split()
try: raw = sys.stdin.read(); c = json.loads(raw)["services"]
except Exception: print("  FAIL  could not resolve the Compose config"); sys.exit(1)
hosts = re.findall(r"postgres(?:ql)?://[^@\s\"]*@([^:/\s\"]+)", raw)
ports = [p for s in c.values() for p in s.get("ports", [])]
prod = any(b in raw for b in banned) or re.search(r"fly\.dev|\.flycast|resend\.com|_live_", raw)
ok = True
def check(cond, good, wrong):
    global ok
    print("  ok    " + good if cond else "  FAIL  " + wrong); ok = ok and bool(cond)
check(fork and len(hosts) == 3 and all(h.startswith(fork + ".") for h in hosts), "resolved: all 3 database addresses are the fork", "resolved: a database address is not the fork")
check(ports and all(p.get("host_ip") == "127.0.0.1" for p in ports), f"resolved: all {len(ports)} published ports bind 127.0.0.1", "resolved: a port is not bound to 127.0.0.1")
check(not prod, "resolved: no production identifier", "resolved: a production identifier is present")
sys.exit(0 if ok else 1)' "$FORK_ID" "$PROD_ID $RETIRED_IDS" || fail=1

if [ $fail -eq 0 ]; then echo "preflight: PASS"; else echo "preflight: FAIL - nothing may start"; fi
exit $fail
