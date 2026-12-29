#!/usr/bin/env python3
"""Report on the fork as JSON, for the fork page in Supabase home. Counts, dates and migration
names only: no personal data and no credential is ever printed. Reads the fork in a read-only
session and never reads production. If the fork cannot be read it says so and gives no figures."""
import datetime, json, os, re, subprocess, sys

HERE = os.path.dirname(os.path.realpath(__file__))
ENV_FILE = os.path.expanduser("~/.simt/flux/tiger-prod-fork.env")
root = HERE
while not all(os.path.isdir(os.path.join(root, d)) for d in ("supabase-host", "simt-j-myenergyservice")):
    if root == "/": sys.exit("no workspace folder above this script")
    root = os.path.dirname(root)
try: ids = open(os.path.join(root, ".secrets/myenergy-fork/ids.env")).read()
except OSError: ids = ""
FORK_ID = (re.findall(r"^FORK_ID=([a-z0-9]+)$", ids, re.M) or [""])[0]

# Schema, its sqitch registry, the repo, and the branch that production is released from.
SCHEMAS = [
    ("flows", "flows_sqitch", "simt-flows-db", "origin/main", "sqitch/sqitch.plan"),
    ("myenergy", "myenergy_sqitch", "simt-myenergy-db", "origin/main", "sqitch/sqitch.plan"),
    ("flux", "flux_sqitch", "~/code/simt-flux/simt-flux-edge", "dev/main-v3.x", "db/sqitch/sqitch.plan"),
    ("supabase setup", "supabase_config_sqitch", "supabase-host", "origin/main", "sqitch/sqitch.plan"),
]

def finish(d):
    print(json.dumps({"read_at": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"), "fork_id": FORK_ID, **d}))
    sys.exit(0)

def run(args, **kw): return subprocess.run(args, capture_output=True, text=True, timeout=25, **kw)

if not FORK_ID: finish({"ok": False, "error": "FORK_ID is not set in ids.env, so nothing was read"})
try: text = open(ENV_FILE).read()
except OSError: finish({"ok": False, "error": "the fork's settings file is missing"})
login = dict(re.findall(r"^(?:export\s+)?(PG[A-Z]+)=[\"']?([^\"'\n]*)", text, re.M))
if not login.get("PGHOST", "").startswith(FORK_ID + "."):
    finish({"ok": False, "error": "the settings file does not point at the fork, so nothing was read"})
m = re.search(r"forked (\d{4}-\d\d-\d\d) ~?(\d\d:\d\d)Z", text)
forked_at = f"{m.group(1)}T{m.group(2)}:00+00:00" if m else None

SQL = """
select json_build_object(
 'freshness', json_build_object(
  'database_bytes', pg_database_size(current_database()),
  'interval', (select max(timestamp) from flows.register_interval_hh),
  'balance', (select max(timestamp) from flows.meter_prepay_balance),
  'payment', (select max(created_at) from myenergy.payments),
  'topup', (select max(created_at) from myenergy.topups),
  'sign_in_before_fork', (select max(last_sign_in_at) from auth.users where last_sign_in_at < FORKED),
  'sign_in_any', (select max(last_sign_in_at) from auth.users)),
 'auth_head', (select max(version) from auth.schema_migrations),
 'counts', json_build_object(
  'stripe_payment_ids', (select count(payment_intent) from myenergy.payments),
  'stripe_receipts', (select count(*) from myenergy.payments where receipt_url ~ '^https://pay\\.stripe\\.com/'),
  'docuseal_documents', (select count(*) from myenergy.contracts where signed_contract_url ~ 'docuseal'),
  'docuseal_submissions', (select count(docuseal_submission_id) from myenergy.contracts),
  'docuseal_templates', (select count(docuseal_template_id) from myenergy.contract_terms),
  'meter_serials', (select count(serial) from myenergy.meters),
  'topup_tokens', (select count(*) from myenergy.topups where token <> ''),
  'login_emails', (select count(*) from auth.users where email <> ''),
  'customer_emails', (select count(*) from myenergy.customers where email <> ''),
  'phones', (select count(*) from auth.users where phone <> ''),
  'passwords', (select count(*) from auth.users where encrypted_password <> ''),
  'copied_sessions', (select count(*) from auth.refresh_tokens where not revoked and created_at < FORKED),
  'sims', (select count(iccid) from flows.meter_registry),
  'emnify_ids', (select count(emnify_id) from flows.meter_registry),
  'invites', (select count(*) from myenergy.customer_invites where invite_url ~ '^https://app\\.'),
  'invites_open', (select count(*) from myenergy.customer_invites where status::text <> 'expired')),
 'changes', json_build_object(CHANGES))
""".replace("FORKED", f"'{forked_at}'::timestamptz" if forked_at else "'infinity'::timestamptz")
SQL = SQL.replace("CHANGES", ", ".join(
    f"'{name}', (select json_agg(change order by committed_at, planned_at) from {reg}.changes)" for name, reg, *_ in SCHEMAS))

env = {"PATH": os.environ["PATH"], "HOME": os.environ["HOME"], **login, "PGCONNECT_TIMEOUT": "8",
       "PGOPTIONS": "-c default_transaction_read_only=on", "PGAPPNAME": "fork-report"}
try: out = run(["psql", "-X", "-At", "-v", "ON_ERROR_STOP=1", "-q", "-c", "set statement_timeout = 15000", "-c", "begin read only", "-c", SQL], env=env)
except subprocess.TimeoutExpired: finish({"ok": False, "error": "cannot reach the fork: no answer in time"})
if out.returncode == 2: finish({"ok": False, "error": "cannot reach the fork, or it refused the connection"})
if out.returncode: finish({"ok": False, "error": "the fork answered, but a query failed: " + (re.findall(r"ERROR:\s+(.*)", out.stderr) or ["unknown"])[0]})
data = json.loads(out.stdout)

schemas = []
for name, _, repo, ref, plan in SCHEMAS:
    path = os.path.expanduser(repo) if repo[0] == "~" else os.path.join(root, repo)
    got = run(["git", "-C", path, "show", f"{ref}:{plan}"])
    on_fork = data["changes"][name] or []
    row = {"schema": name, "repo": os.path.basename(path), "branch": ref, "fork_head": on_fork[-1] if on_fork else None}
    if got.returncode: row["error"] = "could not read the repo's plan"
    else:
        planned = [l.split()[0] for l in got.stdout.splitlines() if l.strip() and l[0] not in "%#@"]
        row |= {"repo_head": planned[-1], "only_on_fork": [c for c in on_fork if c not in planned],
                "only_in_repo": [c for c in planned if c not in on_fork]}
    schemas.append(row)

try: img = run(["docker", "ps", "--filter", "name=myenergy-fork-auth", "--format", "{{.Image}}"]).stdout.strip()
except (OSError, subprocess.TimeoutExpired): img = ""
finish({"ok": True, "forked_at": forked_at, "freshness": data["freshness"], "schemas": schemas,
        "auth": {"head": data["auth_head"], "image": img or None}, "counts": data["counts"]})
