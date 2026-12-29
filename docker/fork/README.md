# MyEnergy stack on a development copy of the database

Runs PostgREST, PostGraphile, Kong, the auth service and a mail sink in Docker, and the MyEnergy
Java service and Supabase home natively, against a **fork**: a development copy of the database. For a
stack with its own empty database, use `docker/local/` instead.

Nothing in this stack may reach production.

## Before the first start

1. Clone these repos side by side in one workspace folder: `supabase-host`,
   `simt-j-myenergyservice` (it needs the `fork` profile) and `simt-supabase-home`. The scripts
   find the folder by looking upwards for them.
2. Copy `stack.env.example`, `java.env.example` and `ids.env.example` to
   `<workspace>/.secrets/myenergy-fork/`, without `.example`, and fill them in. All must be mode 600.
3. On the fork, give `authenticator`, `supabase_auth_admin` and `postgraphile` new passwords.
   Never use production's.
4. After a new fork, change `FORK_ID` in `ids.env`, and add the old id to `RETIRED_IDS` there.
5. `audit.sh` and `check-queues.sh` read the fork's admin login from
   `~/.simt/flux/tiger-prod-fork.env`, as does `fork-report.py`. Their sessions are read-only.

## Use

```sh
./preflight.sh       # safe at any time; changes nothing
./start.sh data      # PostgREST, PostGraphile, Kong
./start.sh auth      # adds the auth service and the mail sink
./start.sh java      # the Java service; first checks that no payment or gift is waiting
./start.sh home      # the front page, http://localhost:8226
./audit.sh           # what is running, and proof that Java talks only to the fork
./stop.sh            # stop everything
./test-preflight.sh  # proves the preflight refuses each unsafe setting; starts nothing
```

Never run `docker compose up` by hand. `start.sh` runs the preflight first, and runs Compose with
a clean environment because a shell variable would otherwise override the settings file.

| Piece | Port |
|---|---|
| Kong, in front of PostgREST and auth | 8221 |
| Java service | 8222 |
| PostGraphile | 8223 |
| PostgREST and auth, direct (`--debug` only) | 8224, 8225 |
| Supabase home | 8226 |
| Mail sink: web page, SMTP | 8227, 8228 |

http://localhost:8226/local/fork shows how fresh the fork is, whether its schema matches the repos, and
which outside services its data points at. `fork-report.py` reads those figures, counts only.

Everything binds 127.0.0.1. Browsers may call Kong only from the local apps' own addresses,
listed in `render-kong.sh`.

## Rules the preflight enforces

- `ids.env` says which database is the fork and which is production. If either is missing, nothing
  starts.
- Every database address is the fork. An unknown host is refused, not only production's.
- The signing secret is private to this machine. With Supabase's published default, any web page
  open in a browser here could forge a `service_role` token.
- Stripe is empty or a test key. DocuSeal and Top-up Meters point at dead local addresses.
- Mail goes only to the sink.

Kong's routes are rendered from `fly/kong/kong.yml`, so they match production's. Only the
upstream addresses, the keys and the allowed browser origins differ.

The auth service must be the version production runs. A newer one would migrate the fork's
`auth` schema when it starts.
