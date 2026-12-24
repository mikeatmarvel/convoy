#!/usr/bin/env bash
# Is production what the app expects? Checks the functions the car app calls are deployed and
# that the database answers.   firebase/tools/prod-check.sh
set -uo pipefail
cd "$(dirname "$0")/.."
P="--project convoy-c1dbd"
need=(checkHandle createAccount setName setColor follow unfollow searchHandle startShare stopShare extendShare
      acceptInvite declineInvite block unblock report removeFollower startSecure completeSecure deleteAccount findNames reclaimName
      onShareRequest onPublish onProfile sweep refreshPeople startCarSignIn pickCarName)
list=$(firebase functions:list $P 2>&1 | sed 's/\x1b\[[0-9;]*m//g')
miss=0
for f in "${need[@]}"; do
  if echo "$list" | grep -qE "│ $f +│"; then echo "PASS  $f deployed"; else echo "FAIL  $f missing (firebase deploy --only functions)"; miss=$((miss+1)); fi
done
if firebase database:get /meta/searchIndex $P >/dev/null 2>&1; then echo "PASS  database reachable"; else echo "FAIL  database not reachable with your login"; miss=$((miss+1)); fi
n=$(firebase database:get /handles $P --shallow 2>/dev/null | grep -o '":' | wc -l | tr -d ' ')
echo "INFO  $n @names exist"
exit $miss
