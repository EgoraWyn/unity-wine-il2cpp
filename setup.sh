#!/usr/bin/env bash
# One-time setup of a Wine prefix that can build Windows IL2CPP players.
#
#   ./setup.sh <unity-version> [--accept-msvc-license] [--keep-downloads]
#
# Everything is downloaded from the official sources on this machine:
# the Windows Unity Editor and its Windows IL2CPP module from Unity, and
# MSVC plus the Windows SDK from Microsoft (via msvc-wine). Nothing from
# Unity or Microsoft is shipped with this tool.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$here/common.sh"

version="${1:-}"; [ -n "$version" ] || uwi_die "usage: setup.sh <unity-version> [--accept-msvc-license] [--keep-downloads]"
shift
accept_msvc=(); keep_downloads=0
for a in "$@"; do
  case "$a" in
    --accept-msvc-license) accept_msvc=(--accept-license);;
    --keep-downloads)      keep_downloads=1;;
    *) uwi_die "unknown option: $a";;
  esac
done

uwi_need wine wineserver curl python3 git msiextract flock
uwi_lock "$version"
export WINEPREFIX; WINEPREFIX="$(uwi_prefix "$version")"
c="$WINEPREFIX/drive_c"
mkdir -p "$UWI_DOWNLOADS" "$WINEPREFIX"

# 1. Wine prefix. Skip the Mono/Gecko install prompts; Unity brings its own runtimes.
if [ ! -f "$WINEPREFIX/system.reg" ]; then
  uwi_log "Creating Wine prefix $WINEPREFIX"
  WINEARCH=win64 WINEDLLOVERRIDES="mscoree,mshtml=" wine wineboot -i >/dev/null 2>&1
  wineserver -w
fi

# Windows paths are case-insensitive; the installer writes e.g. "windowsstandalonesupport".
has_il2cpp() { [ -n "$(find "$c/Unity/Editor/Data/PlaybackEngines" -maxdepth 3 -type d -iname win64_player_nondevelopment_il2cpp 2>/dev/null | head -1)" ]; }

# 2. Official download links for this exact version.
if [ ! -f "$c/Unity/Editor/Unity.exe" ] || ! has_il2cpp; then
  uwi_log "Looking up Unity $version"
  urls="$(curl -fsSL "https://services.api.unity.com/unity/editor/release/v1/releases?version=$version&platform=WINDOWS&architecture=X86_64" |
    python3 -I -c '
import json, sys
results = json.load(sys.stdin).get("results", [])
if not results: sys.exit("no such Unity version")
dl = results[0]["downloads"][0]
mods = {m["id"]: m["url"] for m in dl.get("modules", [])}
if "windows-il2cpp" not in mods: sys.exit("this version has no windows-il2cpp module")
print(dl["url"]); print(mods["windows-il2cpp"])')" || uwi_die "could not resolve download links for Unity $version"
  editor_url="$(sed -n 1p <<<"$urls")"; il2cpp_url="$(sed -n 2p <<<"$urls")"

  fetch() { local f="$UWI_DOWNLOADS/$(basename "$1")"; uwi_log "Downloading $(basename "$1")"; curl -fL -C - --retry 3 -o "$f" "$1" >&2; echo "$f"; }
  editor_exe="$(fetch "$editor_url")"
  il2cpp_exe="$(fetch "$il2cpp_url")"

  # 3. Silent installs. Both are NSIS installers: /D must be the last argument.
  uwi_log "Installing the Windows Unity Editor (this takes a while)"
  wine "$editor_exe" /S '/D=C:\Unity' >/dev/null 2>&1 || true; wineserver -w
  [ -f "$c/Unity/Editor/Unity.exe" ] || uwi_die "Editor install failed: $c/Unity/Editor/Unity.exe is missing"
  uwi_log "Installing the Windows IL2CPP module"
  wine "$il2cpp_exe" /S '/D=C:\Unity' >/dev/null 2>&1 || true; wineserver -w
  has_il2cpp || uwi_die "IL2CPP module install failed: no win64 IL2CPP player variation found"
  [ "$keep_downloads" = 1 ] || rm -f "$editor_exe" "$il2cpp_exe"
fi

# 4. MSVC + Windows SDK, unpacked straight into C:\msvc.
if ! ls -d "$c"/msvc/VC/Tools/MSVC/*/bin >/dev/null 2>&1; then
  [ -d "$UWI_HOME/msvc-wine/.git" ] || git clone -q --depth 1 https://github.com/mstorsjo/msvc-wine "$UWI_HOME/msvc-wine"
  uwi_log "Downloading MSVC and the Windows SDK (Visual Studio $UWI_VS_MAJOR, x64 only)"
  python3 -I "$UWI_HOME/msvc-wine/vsdownload.py" "${accept_msvc[@]}" \
    --major "$UWI_VS_MAJOR" --architecture x64 --host-arch x64 --dest "$c/msvc"
fi

# 5. Make the toolchain findable the way Unity's build system looks for it:
#    - MSVC:  VS<nn>0COMNTOOLS=<install>\Common7\Tools\  (build.sh sets it)
#             -> <install>\VC\Tools\MSVC\<ver>\{bin,lib}
#    - SDK:   %ProgramFiles(x86)%\Windows Kits\10 with Platforms\**\Platform.xml
mkdir -p "$c/msvc/Common7/Tools" "$c/Program Files (x86)/Windows Kits"
kits="$(find "$c/msvc" -maxdepth 3 -type d -ipath '*kits/10' | head -1)"
[ -n "$kits" ] && [ -d "$kits/Include" ] || uwi_die "Windows SDK not found under $c/msvc"
ln -sfn "$kits" "$c/Program Files (x86)/Windows Kits/10"
if [ -z "$(find "$kits/Platforms" -name Platform.xml 2>/dev/null | head -1)" ]; then
  sdk="$(ls "$kits/Include" | sort -V | tail -1)"
  mkdir -p "$kits/Platforms/UAP/$sdk"
  printf '<?xml version="1.0" encoding="utf-8"?>\n<ApplicationPlatform name="UAP" friendlyName="Windows 10" version="%s" />\n' "$sdk" \
    > "$kits/Platforms/UAP/$sdk/Platform.xml"
fi

# 6. Git for packages that come from git URLs, and vswhere for packages that look for it.
uwi_install_git "$c"
uwi_install_vswhere "$c"

# 7. Wine workarounds (see wine-fixes/).
"$here/wine-fixes/install.sh" "$version"

uwi_log "Ready: Unity $version in $WINEPREFIX"
uwi_log "MSVC: $(basename "$(ls -d "$c"/msvc/VC/Tools/MSVC/* | sort -V | tail -1)")  SDK: $(ls "$kits/Include" | sort -V | tail -1)"
