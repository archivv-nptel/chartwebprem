#!/usr/bin/env bash
set -euo pipefail
url=${1:?supply a review app API URL}
attempts=${2:-10}
delay=${3:-3}
[[ $attempts =~ ^[1-9][0-9]?$ && $delay =~ ^[0-9]{1,3}$ ]] || exit 2
[[ $url == https://* || $url == http://127.0.0.1:* ]] || exit 2
body=$(mktemp)
trap 'rm -f "$body"' EXIT
for ((attempt=1; attempt<=attempts; attempt++)); do
  if status=$(curl --silent --show-error --connect-timeout 10 --max-time 30 \
    --output "$body" --write-out '%{http_code}' -- "$url") &&
    [[ "$status" == 200 ]] &&
    jq -es 'length == 1 and (.[0] | (.version | strings | length > 0) and
      (.timestamp | strings | length > 0) and .queue_services == "ok" and .data_services == "ok")' "$body" >/dev/null; then
    echo "Rails API, PostgreSQL and Redis are ready"
    exit 0
  fi
  echo "Review app check $attempt/$attempts returned HTTP ${status:-unknown}" >&2
  if ((attempt < attempts)); then sleep "$delay"; fi
done
echo "::error::Review app did not become healthy after $attempts attempts"
exit 1
