# Shared settings, sourced by setup.sh and build.sh.

UWI_HOME="${UWI_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/unity-wine-il2cpp}"
UWI_DOWNLOADS="$UWI_HOME/downloads"
UWI_VS_MAJOR="${UWI_VS_MAJOR:-17}"   # Visual Studio 2022

# Everything for one Unity version lives in its own Wine prefix.
uwi_prefix() { echo "$UWI_HOME/editors/$1"; }

# One script at a time per Unity version: they end by stopping everything in the Wine prefix,
# which would kill another build. The lock goes away with the script.
uwi_lock() {   # <version>
  mkdir -p "$UWI_HOME/locks"
  exec 9>"$UWI_HOME/locks/$1.lock"
  flock -n 9 || uwi_die "Unity $1 is already in use by another setup, activation or build. Wait for it to finish."
}

# Optional locally unpacked tools (e.g. msitools without root) in $UWI_HOME/deps.
if [ -d "$UWI_HOME/deps/usr/bin" ]; then
  export PATH="$UWI_HOME/deps/usr/bin:$PATH"
  export LD_LIBRARY_PATH="$UWI_HOME/deps/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi

export WINEDEBUG="${WINEDEBUG:--all}"

uwi_log()  { printf '\033[1;34m[uwi]\033[0m %s\n' "$*" >&2; }
uwi_die()  { printf '\033[1;31m[uwi] error:\033[0m %s\n' "$*" >&2; exit 1; }
uwi_need() { for c in "$@"; do command -v "$c" >/dev/null || uwi_die "'$c' not found. $(uwi_hint "$c")"; done; }
uwi_hint() {
  case "$1" in
    msiextract) echo "Install msitools (Arch: pacman -S msitools, Debian/Ubuntu: apt install msitools, Fedora: dnf install msitools).";;
    wine)       echo "Install Wine (11.23 is the tested version).";;
    *)          echo "Install it with your package manager.";;
  esac
}

# Portable Git for Windows in C:\git, which the editor needs for packages from git URLs.
# The BusyBox flavour avoids MSYS2, whose fork emulation is fragile under Wine.
UWI_MINGIT_URL="https://github.com/git-for-windows/git/releases/download/v2.56.1.windows.2/MinGit-2.56.1.2-busybox-64-bit.zip"
UWI_MINGIT_SHA256="5384d777e7254568dc79a137e7d04e2b6070076af399d574bff06c3f3ffa53f0"
uwi_install_git() {   # <drive_c>
  [ -f "$1/git/cmd/git.exe" ] && return 0
  local zip="$UWI_DOWNLOADS/$(basename "$UWI_MINGIT_URL")"
  uwi_log "Downloading portable Git for Windows"
  uwi_fetch_pinned "$UWI_MINGIT_URL" "$UWI_MINGIT_SHA256" "$zip"
  python3 -I -m zipfile -e "$zip" "$1/git" && [ -f "$1/git/cmd/git.exe" ] || uwi_die "could not unpack $zip"
  rm -f "$zip"
}

# Microsoft's vswhere (MIT) at its fixed location. Some packages run it before a build and
# fail without it (EOS, for example). It reports no Visual Studio, which they accept; Unity
# itself finds MSVC through VS<nn>0COMNTOOLS.
UWI_VSWHERE_URL="https://github.com/microsoft/vswhere/releases/download/3.1.7/vswhere.exe"
UWI_VSWHERE_SHA256="c54f3b7c9164ea9a0db8641e81ecdda80c2664ef5a47c4191406f848cc07c662"
uwi_install_vswhere() {   # <drive_c>
  local dir="$1/Program Files (x86)/Microsoft Visual Studio/Installer"
  [ -f "$dir/vswhere.exe" ] && return 0
  uwi_log "Downloading vswhere"
  mkdir -p "$dir"
  uwi_fetch_pinned "$UWI_VSWHERE_URL" "$UWI_VSWHERE_SHA256" "$UWI_DOWNLOADS/vswhere.exe"
  mv "$UWI_DOWNLOADS/vswhere.exe" "$dir/vswhere.exe"
}

uwi_fetch_pinned() {   # <url> <sha256> <file>
  mkdir -p "$UWI_DOWNLOADS"
  curl -fsSL --retry 3 -o "$3" "$1" || uwi_die "could not download $1"
  echo "$2  $3" | sha256sum -c --quiet - >&2 || { rm -f "$3"; uwi_die "checksum mismatch for $1"; }
}
