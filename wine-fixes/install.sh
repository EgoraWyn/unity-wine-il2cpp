#!/usr/bin/env bash
# Build and install the Wine workarounds (see pipe_fix.c) into a prefix.
# Safe to run repeatedly; build.sh runs it before every build because
# `wineboot -u` (after a Wine upgrade) restores system32 and removes the proxies.
#
#   wine-fixes/install.sh <unity-version>
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$here/../common.sh"

version="${1:?usage: wine-fixes/install.sh <unity-version>}"
export WINEPREFIX; WINEPREFIX="$(uwi_prefix "$version")"
c="$WINEPREFIX/drive_c"; sys32="$c/windows/system32"
src="$here/pipe_fix.c"
src_sha="$(sha1sum "$src" | cut -c1-40)"

# <dll> <program it is loaded into> <build define> <exports passed through to Wine's copy>
proxies=(
  "iphlpapi|Unity.ILPP.Trigger.exe|UWI_TRIGGER|ConvertInterfaceLuidToIndex ConvertInterfaceNameToLuidW GetNetworkParams GetPerAdapterInfo GetAdaptersAddresses"
  "version|Unity.exe|UWI_EDITOR|GetFileVersionInfoA GetFileVersionInfoExA GetFileVersionInfoExW GetFileVersionInfoSizeA GetFileVersionInfoSizeExA GetFileVersionInfoSizeExW GetFileVersionInfoSizeW GetFileVersionInfoW VerFindFileA VerFindFileW VerInstallFileA VerInstallFileW VerLanguageNameA VerLanguageNameW VerQueryValueA VerQueryValueW"
)

# A stamp per proxy holds "<source sha1> <installed dll sha1>", so we can tell our
# proxy apart from Wine's own DLL (which `wineboot -u` may put back).
is_ours()  { local s="$sys32/uwi_$1.stamp"; [ -f "$s" ] && [ "$(sha1sum "$sys32/$1.dll" 2>/dev/null | cut -c1-40)" = "$(cut -d' ' -f2 "$s")" ]; }
is_fresh() { is_ours "$1" && [ "$(cut -d' ' -f1 "$sys32/uwi_$1.stamp")" = "$src_sha" ] && [ -s "$sys32/uwi_$1.dll" ]; }

todo=()
for p in "${proxies[@]}"; do is_fresh "${p%%|*}" || todo+=("$p"); done
[ ${#todo[@]} -eq 0 ] && exit 0

# Compile with the MSVC installed by setup.sh, under Wine (case-insensitive paths,
# no extra host compiler needed).
msvc_ver="$(basename "$(ls -d "$c"/msvc/VC/Tools/MSVC/* | sort -V | tail -1)")"
sdk="$(ls "$c/Program Files (x86)/Windows Kits/10/Include" | sort -V | tail -1)"
vc='C:\msvc\VC\Tools\MSVC\'"$msvc_ver"; kit='C:\Program Files (x86)\Windows Kits\10'
tmp="$(mktemp -d "$c/uwi-build.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
cp "$src" "$tmp/"
export INCLUDE="$vc\\include;$kit\\Include\\$sdk\\ucrt;$kit\\Include\\$sdk\\um;$kit\\Include\\$sdk\\shared"
export LIB="$vc\\lib\\x64;$kit\\Lib\\$sdk\\um\\x64;$kit\\Lib\\$sdk\\ucrt\\x64"

for p in "${todo[@]}"; do
  IFS='|' read -r dll app define exports <<<"$p"

  # Keep Wine's own DLL under another name for the proxy to pass calls through to.
  is_ours "$dll" || cp "$sys32/$dll.dll" "$sys32/uwi_$dll.dll"
  [ -s "$sys32/uwi_$dll.dll" ] || uwi_die "Wine's $dll.dll is missing from $sys32"

  { echo "LIBRARY $dll"; echo "EXPORTS"; for e in $exports; do echo "  $e=uwi_$e"; done; } > "$tmp/$dll.def"
  ( cd "$tmp" && wine "$vc\\bin\\Hostx64\\x64\\cl.exe" /nologo /O2 /GS- /Zl "/D$define" "/DUWI_REAL_DLL=L\"uwi_$dll.dll\"" \
      pipe_fix.c /Fo"$dll.obj" /link /dll /machine:x64 /entry:DllMain /nodefaultlib kernel32.lib \
      "/def:$dll.def" "/out:$dll.dll" ) >"$tmp/$dll.log" 2>&1 || true
  [ -s "$tmp/$dll.dll" ] || { grep -vE 'MESA|pci id' "$tmp/$dll.log" >&2; uwi_die "building the $dll.dll Wine fix with MSVC failed"; }

  cp "$tmp/$dll.dll" "$sys32/$dll.dll"
  # Only $app loads the proxy; every other program keeps Wine's builtin DLL.
  wine reg add "HKCU\\Software\\Wine\\AppDefaults\\$app\\DllOverrides" /v "$dll" /d native,builtin /f >/dev/null 2>&1
  echo "$src_sha $(sha1sum "$sys32/$dll.dll" | cut -c1-40)" > "$sys32/uwi_$dll.stamp"
  uwi_log "Installed the Wine named-pipe fix for $app ($dll.dll)"
done
wineserver -w
