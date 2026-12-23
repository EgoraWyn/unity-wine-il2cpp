# Shared settings, sourced by setup.sh and build.sh.

UWI_HOME="${UWI_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/unity-wine-il2cpp}"
UWI_DOWNLOADS="$UWI_HOME/downloads"
UWI_VS_MAJOR="${UWI_VS_MAJOR:-17}"   # Visual Studio 2022

# Everything for one Unity version lives in its own Wine prefix.
uwi_prefix() { echo "$UWI_HOME/editors/$1"; }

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
    wine)       echo "Install Wine 9 or newer.";;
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
  mkdir -p "$UWI_DOWNLOADS"
  curl -fsSL --retry 3 -o "$zip" "$UWI_MINGIT_URL" || uwi_die "could not download $UWI_MINGIT_URL"
  echo "$UWI_MINGIT_SHA256  $zip" | sha256sum -c --quiet - >&2 || { rm -f "$zip"; uwi_die "checksum mismatch for $UWI_MINGIT_URL"; }
  python3 -I -m zipfile -e "$zip" "$1/git" && [ -f "$1/git/cmd/git.exe" ] || uwi_die "could not unpack $zip"
  rm -f "$zip"
}
