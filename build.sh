#!/usr/bin/env bash
# Build a Windows x64 IL2CPP player from a Unity project on Linux.
#
#   ./build.sh <project-dir> <output-dir> [options]
#
#   --profile <asset>  build this Build Profile, e.g. Assets/Path/To/Profile.asset
#   --exe <name.exe>   name of the player (default: the product name)
#   --symbols <dir>    keep the debug symbols (.pdb) in this folder; do this for releases
#   --keep-debug       leave Unity's debug folders next to the player
#   --no-cache         delete the project's build cache afterwards; the next build starts over
#
# Unity writes gigabytes of debug files (generated C++, .pdb) next to every IL2CPP player.
# They are deleted after a successful build unless --symbols or --keep-debug is given.
#
# The project is mirrored into $UWI_HOME/work/ (without Library/, Temp/, .git/ ...)
# so the Windows editor gets its own Library cache, never fights the Linux editor
# for the project lock, and the original project is never modified.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$here/common.sh"

[ $# -ge 2 ] || uwi_die "usage: build.sh <project-dir> <output-dir> [--profile <asset>] [--exe <name.exe>] [--symbols <dir>] [--keep-debug] [--no-cache]"
project="$(realpath "$1")"; out="$(realpath -m "$2")"; shift 2
profile=""; exe=""; symbols=""; keep_debug=0; no_cache=0
while [ $# -gt 0 ]; do
  case "$1" in
    --profile) profile="$2"; shift 2;;
    --exe)     exe="$2"; shift 2;;
    --symbols) symbols="$(realpath -m "$2")"; shift 2;;
    --keep-debug) keep_debug=1; shift;;
    --no-cache)   no_cache=1; shift;;
    *) uwi_die "unknown option: $1";;
  esac
done
# Symbols only fit the exact build they came from, so never replace older ones.
[ -z "$symbols" ] || [ ! -e "$symbols/GameAssembly.pdb" ] || uwi_die "$symbols already has symbols of another build. Use a new folder."

uwi_need wine wineserver winepath rsync curl python3 flock
[ -f "$project/ProjectSettings/ProjectVersion.txt" ] || uwi_die "$project is not a Unity project"
version="$(sed -n 's/^m_EditorVersion: *//p' "$project/ProjectSettings/ProjectVersion.txt" | tr -d '\r')"
export WINEPREFIX; WINEPREFIX="$(uwi_prefix "$version")"
unity="$WINEPREFIX/drive_c/Unity/Editor/Unity.exe"
[ -f "$unity" ] || uwi_die "Unity $version is not set up. Run: $here/setup.sh $version"

uwi_lock "$version"

# Wine workarounds; a no-op when already installed (reinstalls after a Wine upgrade).
"$here/wine-fixes/install.sh" "$version"

# The editor runs git.exe for packages from git URLs.
uwi_install_git "$WINEPREFIX/drive_c"
uwi_install_vswhere "$WINEPREFIX/drive_c"
export WINEPATH='C:\git\cmd'

# Mirror the project. Excluded paths are kept on the mirror side (rsync never
# deletes excluded files), so the mirror's Library/ survives between builds.
work="$UWI_HOME/work/$(basename "$project")-$(printf '%s' "$project" | sha1sum | cut -c1-8)"
mkdir -p "$work" "$out"
uwi_log "Syncing project to $work"
rsync -a --delete \
  --exclude '/Library/' --exclude '/Temp/' --exclude '/Logs/' --exclude '/obj/' \
  --exclude '/UserSettings/' --exclude '/Build/' --exclude '/Builds/' --exclude '/.git/' \
  --exclude '/Assets/UwiPlaceholder.unity' --exclude '/Assets/UwiPlaceholder.unity.meta' \
  "$project/" "$work/project/"
# Asset Store packages cannot be downloaded without a Unity sign-in; reuse the project's copy.
python3 -I "$here/embed-packages.py" "$project" "$work/project" | while IFS= read -r line; do uwi_log "$line"; done
mkdir -p "$work/project/Assets/Editor/UnityWineIl2cpp"
cp "$here/WineIl2cppBuild.cs" "$work/project/Assets/Editor/UnityWineIl2cpp/"

# Unity's build system finds MSVC through VS<major><minor>COMNTOOLS -> ..\..\VC\Tools\MSVC.
export "VS${UWI_VS_MAJOR}0COMNTOOLS=C:\\msvc\\Common7\\Tools\\"

log="$work/build.log"; : > "$log"
args=(-batchmode -nographics
      -projectPath "$(winepath -w "$work/project")"
      -logFile "$(winepath -w "$log")"
      -executeMethod UnityWineIl2cpp.Build.Run
      -uwiOut "$(winepath -w "$out")")
[ -n "$profile" ] && args+=(-uwiProfile "$profile")
[ -n "$exe" ] && args+=(-uwiExe "$exe")

uwi_log "Building with Unity $version under Wine (log: $log)"
start=$SECONDS
wine "$unity" "${args[@]}" >/dev/null 2>&1 &
pid=$!
tail -n +1 -F "$log" 2>/dev/null | grep --line-buffered -E 'UWI_RESULT|error|Error|Exception|IL2CPP|il2cpp|Build ' &
tailpid=$!
trap 'kill $tailpid 2>/dev/null || true' EXIT
# Without this, Ctrl+C would leave the editor running in the background.
trap 'uwi_log "Interrupted, stopping Unity"; wineserver -k 2>/dev/null || true; exit 130' INT TERM

# The Windows editor can hang on exit under Wine, so stop it ourselves once
# the build script has reported, after giving it a chance to exit normally.
timeout_s="${UWI_TIMEOUT:-10800}"
while kill -0 "$pid" 2>/dev/null; do
  if grep -q '^UWI_RESULT=' "$log"; then
    for _ in $(seq 60); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
    break
  fi
  if [ $((SECONDS - start)) -gt "$timeout_s" ]; then uwi_log "Timed out after ${timeout_s}s"; break; fi
  sleep 2
done
wineserver -k 2>/dev/null || true
kill $tailpid 2>/dev/null || true

result="$(grep -m1 '^UWI_RESULT=' "$log" || true)"
elapsed=$((SECONDS - start))
if [[ "$result" == UWI_RESULT=Succeeded* ]] && [ -f "$out/GameAssembly.dll" ]; then
  # Unity names its debug folders after the player, e.g. MyGame_BackUpThisFolder_ButDontShipItWithYourGame.
  player="$(tr -d '\r' <<<"${result#* output=}")"; player="${player##*[\\/]}"; player="${player%.exe}"
  debug="$out/${player}_BackUpThisFolder_ButDontShipItWithYourGame"
  burst="$out/${player}_BurstDebugInformation_DoNotShip"
  if [ -n "$symbols" ]; then
    mkdir -p "$symbols"
    copy=mv; [ "$keep_debug" = 0 ] || copy=cp
    "$copy" "$debug/GameAssembly.pdb" "$symbols/"
    uwi_log "Debug symbols: $symbols/GameAssembly.pdb"
  fi
  if [ "$keep_debug" = 0 ] && [ -n "$player" ]; then
    rm -rf "$debug" "$burst"
    [ -n "$symbols" ] || uwi_log "Deleted Unity's debug files. For a release, build with --symbols <dir> to be able to read crash reports."
  fi
  if [ "$no_cache" = 1 ]; then rm -rf "$work"; uwi_log "Deleted the build cache"; fi
  uwi_log "Windows IL2CPP build succeeded in ${elapsed}s: $out"
  exit 0
fi
if [[ "$result" == UWI_RESULT=Succeeded* ]]; then
  uwi_die "Unity reported success but $out/GameAssembly.dll is missing, so this was not an IL2CPP build"
fi
if grep -q 'No valid Unity Editor license found' "$log"; then
  uwi_die "Unity found no valid license. If you never activated this version, run: $here/activate.sh $version
  If you did, your drive's serial number may not be reaching Wine; see Licensing under Known problems in README.md."
fi
uwi_log "Build failed after ${elapsed}s. ${result:-Unity exited before the build script reported.} Last log lines:"
tail -n 40 "$log" >&2
exit 1
