#!/usr/bin/env python3
"""Manage tiled Stage windows per workspace and restore hidden windows."""
from __future__ import annotations

import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

STORAGE_NAME = "special:43pr_stage_pilot"
STATE_DIR = Path.home() / ".local" / "state" / "43pr-stage-pilot"
STATE_FILE = STATE_DIR / "session.json"
LOCK_FILE = STATE_DIR / ".lock"
ADDRESS = re.compile(r"0x[0-9a-fA-F]+\Z")


class StageError(RuntimeError):
    pass


def hypr(*args: str) -> str:
    try:
        p = subprocess.run(["hyprctl", *args], text=True, capture_output=True, timeout=8)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise StageError(f"hyprctl unavailable: {exc}") from exc
    if p.returncode:
        raise StageError(f"hyprctl {' '.join(args)}: {(p.stderr or p.stdout).strip()}")
    result = p.stdout.strip()
    if args and args[0] in ("dispatch", "eval") and (result.startswith("error") or "error:" in result.lower()):
        raise StageError(f"Hyprland dispatcher refused: {result}")
    return result


def query(name: str):
    try:
        return json.loads(hypr("-j", name))
    except json.JSONDecodeError as exc:
        raise StageError(f"Cannot parse hyprctl {name}: {exc}") from exc


def clients() -> dict[str, dict]:
    return {c["address"]: c for c in query("clients") if ADDRESS.fullmatch(str(c.get("address", "")))}


def ws_name(window: dict) -> str:
    return str(window.get("workspace", {}).get("name", ""))


def ws_id(window: dict):
    return window.get("workspace", {}).get("id")


def current_ws() -> int:
    return int(query("activeworkspace")["id"])


def lua_str(x: str) -> str:
    # Lua supports JSON double-quoted strings. We validate addresses as well.
    return json.dumps(x)


def move(address: str, workspace: str):
    if not ADDRESS.fullmatch(address):
        raise StageError("Invalid window address")
    lua = (
        'hl.dsp.window.move({ workspace = ' + lua_str(workspace) +
        ', window = ' + lua_str('address:' + address) + ', follow = false })'
    )
    hypr("dispatch", lua)
    for _ in range(15):
        c = clients().get(address)
        if c and ws_name(c) == workspace:
            return
        # Normal numeric workspaces can use a generated name instead of "9".
        if c and workspace.isdecimal() and ws_id(c) == int(workspace):
            return
        time.sleep(0.12)
    raise StageError(f"Move wasn't confirmed for {address} -> {workspace}; run restore")


def focus(address: str):
    if not ADDRESS.fullmatch(address):
        raise StageError("Invalid window address")
    hypr("dispatch", 'hl.dsp.focus({ window = ' + lua_str('address:' + address) + ' })')


def load_state():
    instance = os.environ["HYPRLAND_INSTANCE_SIGNATURE"]
    empty = {"schema": 2, "instance": instance, "hidden": {}}
    if not STATE_FILE.exists():
        return empty
    if STATE_FILE.is_symlink():
        raise StageError("Unsafe session file (symlink)")
    state = json.loads(STATE_FILE.read_text())
    if not isinstance(state, dict):
        raise StageError("Invalid stage session")
    if state.get("instance") != instance:
        return empty
    if state.get("schema") == 1 and state.get("storage") == STORAGE_NAME and state.get("workspace") == 9:
        live = clients()
        empty["hidden"] = {entry["address"]: 9 for entry in state["windows"]
                           if ws_name(live.get(entry["address"], {})) == STORAGE_NAME}
        return empty
    hidden = state.get("hidden")
    if (state.get("schema") != 2 or not isinstance(hidden, dict)
            or any(not ADDRESS.fullmatch(address) or type(workspace) is not int or workspace <= 0
                   for address, workspace in hidden.items())):
        raise StageError("Invalid stage session")
    return state


def save_state(state):
    fd, tmp = tempfile.mkstemp(prefix=".session-", dir=STATE_DIR)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump(state, f, ensure_ascii=False, indent=2)
            f.write("\n")
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, STATE_FILE)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def eligible(window):
    return not any(window.get(key) for key in
                   ("floating", "pinned", "fullscreen", "fullscreenClient", "grouped"))


def reconcile(state, live):
    hidden = state["hidden"]
    for address in list(hidden):
        if ws_name(live.get(address, {})) != STORAGE_NAME:
            hidden.pop(address)
    if any(ws_name(window) == STORAGE_NAME and address not in hidden
           for address, window in live.items()):
        raise StageError("Reserved workspace contains an untracked window")


def apply_ui(state, mode, address, workspace):
    if not ADDRESS.fullmatch(address) or workspace <= 0 or current_ws() != workspace:
        raise StageError("The selected workspace is no longer active")
    live = clients()
    reconcile(state, live)
    target = live.get(address)
    hidden = state["hidden"]
    if target is None or not (ws_id(target) == workspace or hidden.get(address) == workspace):
        raise StageError("The selected window is no longer on this workspace")
    if not eligible(target):
        focus(address)
        return
    # Record each intended move before applying it so restore can recover partial changes.
    if mode == "solo":
        for other, window in live.items():
            if other != address and ws_id(window) == workspace and eligible(window):
                hidden[other] = workspace
                save_state(state)
                move(other, STORAGE_NAME)
    if address in hidden:
        move(address, str(workspace))
        hidden.pop(address)
    save_state(state)
    focus(address)


def toggle_desktop(state, workspace):
    if workspace <= 0 or current_ws() != workspace:
        raise StageError("The selected workspace is no longer active")
    live = clients()
    reconcile(state, live)
    hidden = state["hidden"]
    batches = state.setdefault("desktop", {})
    key = str(workspace)
    if key in batches:
        for address in batches[key]:
            if hidden.get(address) == workspace:
                move(address, key)
                del hidden[address]
                save_state(state)
        del batches[key]
    else:
        visible = [address for address, window in live.items()
                   if ws_id(window) == workspace and window.get("mapped", True)]
        if visible:
            batches[key] = visible
            for address in visible:
                hidden[address] = workspace
                save_state(state)
                move(address, STORAGE_NAME)
    save_state(state)


def restore(state, workspace=None):
    reconcile(state, clients())
    hidden = state["hidden"]
    for address, origin in list(hidden.items()):
        if workspace is None or origin == workspace:
            current = clients().get(address, {})
            if ws_name(current) == STORAGE_NAME:
                move(address, str(origin))
            hidden.pop(address)
            save_state(state)
    batches = state.get("desktop", {})
    if workspace is None:
        batches.clear()
    else:
        batches.pop(str(workspace), None)
    save_state(state)
    print("DONE: windows restored")


def main():
    parser = argparse.ArgumentParser(description="Stage Window Controller")
    parser.add_argument("action", choices=["doctor", "status", "restore", "ui"])
    parser.add_argument("parameters", nargs="*")
    args = parser.parse_args()
    if args.action == "ui":
        values = args.parameters
        if not ((len(values) == 3 and values[0] in ("solo", "split") and values[2].isdecimal())
                or (len(values) == 2 and values[0] in ("restore", "desktop") and values[1].isdecimal())):
            parser.error("ui expects solo|split <address> <workspace> or restore|desktop <workspace>")
    elif args.parameters:
        parser.error("This action does not accept parameters")
    if not os.environ.get("HYPRLAND_INSTANCE_SIGNATURE"):
        raise StageError("Run inside Hyprland")
    STATE_DIR.mkdir(parents=True, exist_ok=True, mode=0o700)
    with LOCK_FILE.open("a+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = load_state()
        if args.action in ("doctor", "status"):
            print(json.dumps(state, ensure_ascii=False, indent=2))
        elif args.action == "restore":
            restore(state)
        elif args.parameters[0] == "restore":
            restore(state, int(args.parameters[1]))
        elif args.parameters[0] == "desktop":
            toggle_desktop(state, int(args.parameters[1]))
        else:
            apply_ui(state, args.parameters[0], args.parameters[1], int(args.parameters[2]))


if __name__ == "__main__":
    try:
        main()
    except (StageError, OSError, ValueError) as exc:
        print("STOP:", exc, file=sys.stderr)
        sys.exit(2)
