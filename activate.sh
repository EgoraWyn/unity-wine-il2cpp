#!/usr/bin/env bash
# Activate a Unity license inside the Wine prefix (it counts as its own machine).
#
#   ./activate.sh <unity-version>              prompts for your Unity ID email and password
#   UNITY_ACCESS_TOKEN=... ./activate.sh <ver> uses an access token instead (e.g. accounts with 2FA)
#   ./activate.sh <unity-version> --deactivate returns the seat again
#
# Personal is used when no paid seat is assigned to the account.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$here/common.sh"

version="${1:-}"; [ -n "$version" ] || uwi_die "usage: activate.sh <unity-version> [--deactivate]"
action=(--activate-all --include-personal)
[ "${2:-}" = "--deactivate" ] && action=(--deactivate-all)

export WINEPREFIX; WINEPREFIX="$(uwi_prefix "$version")"
client='C:\Unity\Editor\Data\Resources\Licensing\Client\Unity.Licensing.Client.exe'
[ -f "$WINEPREFIX/drive_c/Unity/Editor/Unity.exe" ] || uwi_die "Unity $version is not set up. Run: $here/setup.sh $version"

uwi_lock "$version"

if [ -n "${UNITY_ACCESS_TOKEN:-}" ]; then
  auth=(--accessToken "$UNITY_ACCESS_TOKEN")
else
  read -rp "Unity ID email: " user
  read -rsp "Unity ID password: " pass; echo
  auth=(--username "$user" --password "$pass")
fi

uwi_log "Running the Windows Licensing Client under Wine"
wine "$client" "${action[@]}" "${auth[@]}" 2>/dev/null | grep -v '^\s*$' || true
wine "$client" --showEntitlements 2>/dev/null | grep -v '^\s*$' | tail -20 || true
wineserver -k 2>/dev/null || true
