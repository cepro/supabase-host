#!/bin/sh
# Before the Java service starts: nothing on the fork may be waiting for its listeners.
# Read-only, prints counts only. Fails closed: a query error counts as a failure.
set -u
cd "$(dirname "$0")"
. ./lib.sh
set -a; . ~/.simt/flux/tiger-prod-fork.env; set +a
case "$PGHOST" in ${FORK_ID}.*) ;; *) echo "queues: FAIL, the fork env file does not point at the fork"; exit 1;; esac
out=$(PGCONNECT_TIMEOUT=15 PGOPTIONS='-c default_transaction_read_only=on' psql -X -At -F ' ' -v ON_ERROR_STOP=1 -c \
 "select (select count(*) from myenergy.submittable_payments()),
         (select count(*) from myenergy.submittable_gifts()),
         (select count(*) from myenergy.postgres_notifications_outbox)") || { echo "queues: FAIL, query error"; exit 1; }
set -- $out
echo "queues: submittable payments ${1:-?}, submittable gifts ${2:-?}, outbox rows ${3:-?}"
[ "$out" = "0 0 0" ] && echo "queues: PASS" || { echo "queues: FAIL, all three must be 0; do not start the Java service"; exit 1; }
