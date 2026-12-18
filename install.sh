#!/usr/bin/env sh
set -eu

if [ "$(id -u)" -eq 0 ]; then
    printf '%s\n' 'Run this from your Hyprland user session without sudo.' >&2
    exit 1
fi
if ! command -v python3 >/dev/null || ! command -v qs >/dev/null ||
   ! command -v hyprctl >/dev/null; then
    printf '%s\n' 'Required: Python 3, Quickshell (qs), and Hyprland (hyprctl).' >&2
    exit 1
fi
root=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
if [ "$#" -eq 0 ]; then set -- install; fi
exec python3 "$root/install.py" "$@"
