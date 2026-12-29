#!/usr/bin/env bash
#
# deploy/install.sh — ONE command to install Looma on any machine. It looks at
# the OS and the CPU and runs the right installer, which then installs
# everything UNATTENDED (no questions):
#
#   macOS, Apple Silicon (arm64) or Intel (x86_64) -> deploy/macos/looma-installer.sh
#   ODROID board (arm64)                           -> deploy/odroid/looma-installer.sh
#   any other Linux, amd64 or arm64                -> deploy/linux/looma-installer.sh
#   Windows, amd64 or arm64                        -> double-click deploy\windows\install-looma.cmd
#
#       ./deploy/install.sh [flags]      # flags go to the chosen installer
#
# Run it from the install disk (the repo next to content/). On macOS run it as
# the desktop user (no sudo); on Linux it asks for sudo itself when needed.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
die() { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }
say() { printf '\033[1;36m[looma]\033[0m %s\n' "$*"; }

arch="$(uname -m)"
case "$(uname -s)" in
  Darwin)
    case "$arch" in arm64|x86_64) ;; *) die "unsupported Mac CPU: $arch" ;; esac
    say "macOS ($arch) -> deploy/macos/looma-installer.sh"
    [ "$(id -u)" -ne 0 ] || die "on macOS run this as the desktop user, NOT with sudo"
    exec /bin/bash "$HERE/macos/looma-installer.sh" install "$@" ;;
  Linux)
    case "$arch" in x86_64|amd64|aarch64|arm64) ;; *) die "unsupported CPU: $arch (Looma needs a 64-bit amd64 or arm64 system)" ;; esac
    model="$(tr -d '\0' < /proc/device-tree/model 2>/dev/null || true)"
    sudo=(); [ "$(id -u)" -eq 0 ] || sudo=(sudo)
    case "$model" in
      *ODROID*|*Odroid*|*odroid*)
        say "ODROID ($model) -> deploy/odroid/looma-installer.sh"
        exec "${sudo[@]+"${sudo[@]}"}" /bin/bash "$HERE/odroid/looma-installer.sh" install "$@" ;;
      *)
        say "Linux ($arch) -> deploy/linux/looma-installer.sh"
        exec "${sudo[@]+"${sudo[@]}"}" /bin/bash "$HERE/linux/looma-installer.sh" install "$@" ;;
    esac ;;
  MINGW*|MSYS*|CYGWIN*)
    say "Windows -> deploy/windows/install-looma.cmd"
    exec cmd.exe //c "$(cygpath -w "$HERE/windows/install-looma.cmd" 2>/dev/null || echo "$HERE\\windows\\install-looma.cmd")" "$@" ;;
  *) die "unsupported OS: $(uname -s)" ;;
esac
