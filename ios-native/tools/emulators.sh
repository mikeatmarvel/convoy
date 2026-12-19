#!/bin/bash
# Local Convoy backend: the repo's real rules and functions on the Firebase emulators.
#
#   ios-native/tools/emulators.sh                 keep running (Ctrl-C to stop)
#   ios-native/tools/emulators.sh "some command"  run a command against it, then stop
#
# Uses the project ID demo-convoy, which Firebase never connects to a real project, and its own
# ports, so it can run beside firebase/functions' own test emulators. Reads firebase/ and changes
# nothing in it.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
repo="$(cd "$here/.." && pwd)"
dir="$here/.emulators"
mkdir -p "$dir"
cp "$repo/firebase/database.rules.json" "$dir/database.rules.json"
ln -sfn "$repo/firebase/functions" "$dir/functions"
cat > "$dir/firebase.json" <<'JSON'
{
  "database": [{ "instance": "demo-convoy", "rules": "database.rules.json" }],
  "functions": [{ "source": "functions", "codebase": "default", "runtime": "nodejs22" }],
  "emulators": {
    "auth": { "port": 9109 },
    "database": { "port": 9010 },
    "functions": { "port": 5011 },
    "hub": { "port": 4410 },
    "logging": { "port": 4510 },
    "ui": { "enabled": false },
    "singleProjectMode": true
  }
}
JSON
[ -d "$repo/firebase/functions/node_modules" ] || (cd "$repo/firebase/functions" && npm ci)
cd "$dir"
# Pinned: firebase-tools 14 and 15 give functions different database names for a demo project.
cli=(npx -y firebase-tools@15.39.0)
args=(--only auth,database,functions --project demo-convoy)
if [ $# -gt 0 ]; then
  exec "${cli[@]}" emulators:exec "${args[@]}" "$1"
fi
exec "${cli[@]}" emulators:start "${args[@]}"
