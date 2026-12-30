#!/bin/sh
set -eu
umask 077
cd "$(dirname "$0")"
export LC_ALL=C
project=${AIRSIM_PRIVATE_PROJECT:-airsim-private}
config=".private-relay.env"
case "$project" in *[!a-z0-9_-]*|'') echo "Invalid Compose project name" >&2; exit 2;; esac

usage() {
  printf '%s\n' "Usage: ./start.sh [--external] relay.example.com [https://official-wake.example.com]" \
      "       ./start.sh pair [--uri] | status | stop | update" >&2
  exit 2
}

valid_host() {
  case "$1" in ""|*[!a-z0-9.:-]*|*..*|.*|*.|-*|*:|*:*:*) return 1;; esac
  printf '%s\n' "$1" | awk -F: 'length($1)>253 || (NF>1 && ($2!~/^[1-9][0-9]*$/ || $2>65535 || $2==443)) {exit 1}
    {n=split($1,a,"."); for(i=1;i<=n;i++) if(length(a[i])>63 || a[i]~/^-/ || a[i]~/-$/) exit 1
     if(a[n]~/^[0-9]+$/){if(n!=4) exit 1; for(i=1;i<=4;i++) if(a[i]!~/^[0-9]+$/ || a[i]~/^0[0-9]/ || a[i]+0>255) exit 1}}'
}

command -v docker >/dev/null || { echo "Install Docker Engine and Compose first." >&2; exit 1; }
docker compose version >/dev/null
action=start
case "${1:-}" in
  pair|status|stop|update)
    action="$1"; shift
    [ -f "$config" ] || usage
    ;;
  *)
    mode=auto
    if [ "${1:-}" = "--external" ]; then mode=external; shift; fi
    [ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
    host=$(printf '%s' "${1#https://}" | tr '[:upper:]' '[:lower:]')
    valid_host "$host" || usage
    if [ "$mode" = auto ]; then case "$host" in *:*) usage;; *.*) :;; *) usage;; esac; fi
    gateway=${2:-}
    if [ -n "$gateway" ]; then
      case "$gateway" in https://*) valid_host "${gateway#https://}" || usage;; *) usage;; esac
      [ "$gateway" != "https://$host" ] || usage
    fi
    port=${RELAY_LOOPBACK_PORT:-8787}
    case "$port" in *[!0-9]*|0*) usage;; esac
    [ "$port" -ge 1024 ] && [ "$port" -le 65535 ] || usage
    bundle=${ALLOWED_BUNDLE_ID:-com.eric3u.airsim}
    case "$bundle" in ""|*[!A-Za-z0-9.-]*) usage;; esac
    tmp=$(mktemp .private-relay.env.XXXXXX)
    trap 'rm -f "$tmp"' EXIT
    printf '%s\n' "PRIVATE_ORIGIN=https://$host" "RELAY_TLS_MODE=$mode" "RELAY_LOOPBACK_PORT=$port" \
      "ALLOWED_BUNDLE_ID=$bundle" "WAKE_GATEWAY_URL=$gateway" >"$tmp"
    if [ -f "$config" ] && ! cmp -s "$config" "$tmp"; then
      echo "Existing settings differ. Review $config and run ./start.sh update. No service was changed." >&2
      exit 1
    fi
    mv "$tmp" "$config"
    ;;
esac
# Do not let a parent shell's production Relay variables silently override this profile.
unset PRIVATE_ORIGIN RELAY_TLS_MODE WAKE_GATEWAY_URL RELAY_LOOPBACK_PORT ALLOWED_BUNDLE_ID
if grep -qx 'RELAY_TLS_MODE=external' "$config"; then ports=compose.external.yaml; else ports=compose.https.yaml; fi
export AIRSIM_PRIVATE_IMAGE="airsim-private-relay:$project"
compose() { docker compose --project-name "$project" --env-file "$config" -f compose.yaml -f "$ports" "$@"; }
case "$action" in
  stop) compose down; exit;;
  status) compose ps; exit;;
  pair)
    [ "$#" -eq 0 ] || { [ "$#" -eq 1 ] && [ "$1" = "--uri" ]; } || usage
    compose exec -T relay pair "$@"; exit;;
esac
compose config --quiet
docker build -f Dockerfile -t "$AIRSIM_PRIVATE_IMAGE" ..
compose up --no-build --wait --wait-timeout 195 -d
if [ -t 1 ]; then
  compose exec -T relay pair
else
  echo 'Relay ready. Run ./start.sh pair in your terminal to generate the single-use QR code.'
fi
