#!/usr/bin/env bash
# Everything the server knows about one car, for cars you can't plug in.
#   firebase/tools/diag.sh mmoa1            (needs `firebase login`)
# Prints the car's own health report (diag/), its sharing state, and the last share-request lines
# from the function log. Times are UTC epoch ms; `date -r $((ms/1000))` turns one into local time.
set -euo pipefail
cd "$(dirname "$0")/.."
H="${1:?usage: diag.sh <@name>}"; H="${H#@}"; KEY="${H//./,}"
P="--project convoy-c1dbd"
ACCT=$(firebase database:get "/handles/$KEY" $P | tr -d '"')
if [ -z "$ACCT" ] || [ "$ACCT" = "null" ]; then
  echo "@$H has no account (released or never created)."
  firebase database:get /releasedAccounts $P | grep -o "[^{]*\"handle\":\"$H\"[^}]*" || true
  exit 1
fi
echo "@$H = $ACCT   (server now: $(date -u +%s)000)"
for p in "diag/$ACCT" "sessions/$ACCT" "shareRequests/$ACCT" "shareResults/$ACCT" "publish/$ACCT" "grants/$ACCT" "incoming/$ACCT" "feeds/$ACCT" "follows/$ACCT" "followers/$ACCT"; do
  echo; echo "== $p"; firebase database:get "/$p" $P --pretty || true
done
echo; echo "== function log (share requests for this car)"
firebase functions:log $P --only onShareRequest -n 200 2>/dev/null | grep -- "$ACCT" | tail -20 || true
