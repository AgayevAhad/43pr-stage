#!/usr/bin/env python3
"""Manage tiled Stage windows per workspace and restore hidden windows."""
from __future__ import annotations

import argparse
import base64
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
from uuid import uuid4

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
    return window.get("mapped", True) and not any(window.get(key) for key in
                   ("floating", "pinned", "fullscreen", "fullscreenClient", "grouped"))


def reconcile(state, live):
    hidden = state["hidden"]
    for address in list(hidden):
        if ws_name(live.get(address, {})) != STORAGE_NAME:
            hidden.pop(address)
    if any(ws_name(window) == STORAGE_NAME and address not in hidden
           for address, window in live.items()):
        raise StageError("Reserved workspace contains an untracked window")


def visible_windows(live, workspace):
    return {address: window for address, window in live.items()
            if ws_id(window) == workspace and window.get("mapped", True)}


def set_floating(address, enabled):
    action = "set" if enabled else "unset"
    hypr("dispatch", f'hl.dsp.window.float({{window = "address:{address}", action = "{action}"}})')


def reset_group_layout(state, live, workspace=None):
    floating = state.setdefault("group_floating", {})
    for address, identity in list(floating.items()):
        origin, pid = identity
        if workspace is not None and origin != workspace:
            continue
        window = live.get(address, {})
        if window.get("pid") == pid and window.get("floating"):
            set_floating(address, False)
        del floating[address]
        save_state(state)


def remember_group(state, live, workspace):
    pending = state.setdefault("group_pending", {})
    if not pending.pop(str(workspace), False):
        return
    members = [
        {"address": address, "pid": window["pid"], "at": window["at"], "size": window["size"]}
        for address, window in visible_windows(live, workspace).items()
        if eligible(window) and min(window.get("size", [0, 0])) > 0
    ]
    if len(members) < 2:
        return
    groups = state.setdefault("groups", {})
    addresses = {(member["address"], member["pid"]) for member in members}
    group_id = next((key for key, group in groups.items() if group["workspace"] == workspace
                     and {(member["address"], member["pid"]) for member in group["members"]}
                     == addresses), None) or uuid4().hex
    groups[group_id] = {"workspace": workspace, "members": members}
    save_state(state)


def hide_visible(state, live, workspace, keep=(), tiled_only=False):
    hidden = state["hidden"]
    for address, window in visible_windows(live, workspace).items():
        if (address in keep or window.get("pinned") or window.get("grouped")
                or (tiled_only and not eligible(window))):
            continue
        hidden[address] = workspace
        save_state(state)
        move(address, STORAGE_NAME)


def reveal(state, address, workspace):
    if state["hidden"].get(address) == workspace:
        move(address, str(workspace))
        del state["hidden"][address]
        save_state(state)


def open_group(state, group_id, workspace):
    live = clients()
    reconcile(state, live)
    group = state.get("groups", {}).get(group_id)
    if not group or group["workspace"] != workspace:
        raise StageError("The selected group is no longer available")
    members = [
        member for member in group["members"]
        if (window := live.get(member["address"])) and window.get("pid") == member["pid"]
        and window.get("mapped", True)
        and (ws_id(window) == workspace or state["hidden"].get(member["address"]) == workspace)
        and (eligible(window) or member["address"] in state.get("group_floating", {}))
    ]
    if len(members) < 2:
        raise StageError("The group no longer has two available windows")
    remember_group(state, live, workspace)
    reset_group_layout(state, live, workspace)
    hide_visible(state, live, workspace, {member["address"] for member in members})
    # Let the native layout place each window, like Ctrl+click does.
    ordered = sorted(members, key=lambda member: (member["at"][0], member["at"][1]))
    for member in ordered:
        address = member["address"]
        reveal(state, address, workspace)
        focus(address)


def apply_ui(state, mode, address, workspace):
    if not ADDRESS.fullmatch(address):
        raise StageError("Invalid window address")
    live = clients()
    reconcile(state, live)
    target = live.get(address)
    if (target is None or not target.get("mapped", True)
            or not (ws_id(target) == workspace or state["hidden"].get(address) == workspace)):
        raise StageError("The selected window is no longer on this workspace")
    if not eligible(target) and address not in state.get("group_floating", {}):
        focus(address)
        return
    if mode == "solo":
        remember_group(state, live, workspace)
    reset_group_layout(state, live, workspace)
    if mode == "solo":
        hide_visible(state, clients(), workspace, {address}, tiled_only=True)
    reveal(state, address, workspace)
    if mode == "split":
        state.setdefault("group_pending", {})[str(workspace)] = True
    save_state(state)
    focus(address)


def show_desktop(state, workspace):
    live = clients()
    reconcile(state, live)
    remember_group(state, live, workspace)
    reset_group_layout(state, live, workspace)
    hide_visible(state, live, workspace)
    state.pop("desktop", None)
    save_state(state)


def restore(state, workspace=None):
    live = clients()
    reconcile(state, live)
    reset_group_layout(state, live, workspace)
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


def monitor_bounds(monitor):
    width, height = monitor["width"], monitor["height"]
    if monitor.get("transform", 0) % 2:
        width, height = height, width
    scale = monitor.get("scale") or 1
    left, top = monitor["x"], monitor["y"]
    return left, top, left + width / scale, top + height / scale


def snapshot_region(address, pid, managed=None, output=None):
    managed = managed or {}
    def visible_box():
        live = clients()
        window = live.get(address, {})
        workspace = ws_id(window)
        stage_float = (managed.get(address) == [workspace, pid]
                       and eligible({**window, "floating": False}))
        if window.get("pid") != pid or not (eligible(window) or stage_float) or workspace is None:
            return None
        x, y = window["at"]
        width, height = window["size"]
        if output:
            monitors = query("monitors")
            monitor = next((entry for entry in monitors if entry.get("name") == output), None)
            if (not monitor or window.get("monitor") != monitor.get("id")
                    or workspace != monitor.get("activeWorkspace", {}).get("id")):
                return None
            left, top, right, bottom = monitor_bounds(monitor)
            if not (left <= x and top <= y and x + width <= right and y + height <= bottom):
                return None
            for other in monitors:
                if other.get("name") != output:
                    left, top, right, bottom = monitor_bounds(other)
                    if x < right and left < x + width and y < bottom and top < y + height:
                        return None
        elif workspace != current_ws():
            return None
        if min(width, height) < 32:
            return None
        for other_address, other in live.items():
            if (other_address == address or not other.get("mapped", True)
                    or other.get("hidden", False)
                    or (ws_id(other) != workspace and not other.get("pinned"))):
                continue
            ox, oy = other["at"]
            ow, oh = other["size"]
            if x < ox + ow and ox < x + width and y < oy + oh and oy < y + height:
                return None
        return x, y, width, height

    box = visible_box()
    if box is None:
        return
    x, y, width, height = box
    scale = min(1, 320 / max(width, height))
    try:
        capture = subprocess.run(
            ["grim", "-s", str(scale), "-g", f"{x},{y} {width}x{height}", "-"],
            capture_output=True, check=True, timeout=2,
        )
    except (OSError, subprocess.SubprocessError):
        return
    if capture.stdout.startswith(b"\x89PNG\r\n\x1a\n") and visible_box() == box:
        encoded = base64.b64encode(capture.stdout).decode("ascii")
        return {"address": address, "pid": pid, "url": "data:image/png;base64," + encoded,
                "size": f"{width},{height}", "ratio": width / height}
    return None


def preview_monitor(name):
    return next((monitor for monitor in query("monitors") if monitor.get("name") == name), None)


def recover_preview_move(state):
    pending = state.get("preview_move")
    if not pending:
        return
    address, pid, destination, origin = pending
    window = clients().get(address, {})
    monitor = preview_monitor(destination) if isinstance(destination, str) else None
    on_destination = (window.get("monitor") == monitor.get("id") if monitor
                      else not isinstance(destination, str) and ws_id(window) == destination)
    if window.get("pid") == pid and on_destination:
        if window.get("floating"):
            set_floating(address, False)
        move(address, STORAGE_NAME)
    if not isinstance(destination, str) and current_ws() == destination:
        hypr("dispatch", f"hl.dsp.focus({{workspace = {origin}}})")
    del state["preview_move"]
    save_state(state)


def clean_preview_output(state):
    recover_preview_move(state)
    output = state.get("preview_output")
    if not output:
        return
    monitor = preview_monitor(output)
    if monitor:
        if any(window.get("monitor") == monitor["id"] and window.get("mapped", True)
               for window in clients().values()):
            raise StageError("The temporary output still contains a window")
        hypr("output", "remove", output)
        if preview_monitor(output):
            raise StageError("Could not remove the temporary output")
    del state["preview_output"]
    save_state(state)


def fill_previews(state, workspace, requests):
    reconcile(state, clients())
    addresses = list(dict.fromkeys(address for address in requests
                                   if state["hidden"].get(address) == workspace))
    if not addresses:
        return
    output = "43PR-PREVIEW-" + uuid4().hex[:8]
    state["preview_output"] = output
    save_state(state)
    try:
        hypr("output", "create", "headless", output)
        monitor = None
        for _ in range(15):
            monitor = preview_monitor(output)
            if monitor and monitor.get("activeWorkspace", {}).get("id", 0) > 0:
                break
            time.sleep(0.1)
        else:
            raise StageError("Could not start the background preview output")

        captured = 0
        for address in addresses:
            if current_ws() != workspace:
                break
            window = clients().get(address, {})
            if ws_name(window) != STORAGE_NAME or not eligible(window):
                continue
            pid = window["pid"]
            state["preview_move"] = [address, pid, output, workspace]
            save_state(state)
            try:
                destination = str(monitor["activeWorkspace"]["id"])
                move(address, destination)
                time.sleep(0.35)
                if frame := snapshot_region(address, pid, output=output):
                    print(json.dumps(frame), flush=True)
                    captured += 1
            finally:
                recover_preview_move(state)
        if captured == 0 and current_ws() == workspace:
            raise StageError("No preview frame was received from the background output")
    finally:
        clean_preview_output(state)


def main():
    parser = argparse.ArgumentParser(description="Stage Window Controller")
    parser.add_argument("action", choices=["doctor", "status", "restore", "ui", "snapshot", "snapshots", "fill-previews"])
    parser.add_argument("parameters", nargs="*")
    args = parser.parse_args()
    if args.action in ("snapshot", "snapshots"):
        parameters = args.parameters
        if not parameters or len(parameters) % 2:
            parser.error("snapshots expects window address and PID pairs")
        pairs = list(zip(parameters[::2], parameters[1::2]))
        if any(not ADDRESS.fullmatch(address) or not pid.isdecimal() for address, pid in pairs):
            parser.error("snapshots expects window address and PID pairs")
        managed = load_state().get("group_floating", {})
        frames = [frame for address, pid in pairs
                  if (frame := snapshot_region(address, int(pid), managed)) is not None]
        if args.action == "snapshots":
            print(json.dumps(frames))
        elif frames:
            print(json.dumps(frames[0]))
        return
    requests = []
    if args.action == "fill-previews":
        workspace, *requests = args.parameters or [""]
        if not workspace.isdecimal() or not requests or any(not ADDRESS.fullmatch(address) for address in requests):
            parser.error("fill-previews expects a workspace and window addresses")
    elif args.action == "ui":
        values = args.parameters
        if not ((len(values) == 3 and values[0] in ("solo", "split", "group", "remove-group") and values[2].isdecimal())
                or (len(values) == 2 and values[0] in ("restore", "desktop") and values[1].isdecimal())):
            parser.error("ui expects solo|split <address>, group|remove-group <id>, restore or desktop, followed by a workspace")
    elif args.parameters:
        parser.error("This action does not accept parameters")
    if not os.environ.get("HYPRLAND_INSTANCE_SIGNATURE"):
        raise StageError("Run inside Hyprland")
    STATE_DIR.mkdir(parents=True, exist_ok=True, mode=0o700)
    with LOCK_FILE.open("a+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = load_state()
        clean_preview_output(state)
        if args.action == "fill-previews":
            workspace = int(args.parameters[0])
            if workspace <= 0 or current_ws() != workspace:
                raise StageError("The selected workspace is no longer active")
            fill_previews(state, workspace, requests)
        elif args.action in ("doctor", "status"):
            print(json.dumps(state, ensure_ascii=False, indent=2))
        elif args.action == "restore":
            restore(state)
        else:
            mode, *selection, workspace_text = args.parameters
            workspace = int(workspace_text)
            if workspace <= 0 or current_ws() != workspace:
                raise StageError("The selected workspace is no longer active")
            if mode == "restore":
                restore(state, workspace)
            elif mode == "desktop":
                show_desktop(state, workspace)
            elif mode == "group":
                open_group(state, selection[0], workspace)
            elif mode == "remove-group":
                groups = state.get("groups", {})
                group = groups.get(selection[0])
                if group and group["workspace"] == workspace:
                    del groups[selection[0]]
                    save_state(state)
            else:
                apply_ui(state, mode, selection[0], workspace)



if __name__ == "__main__":
    try:
        main()
    except (StageError, OSError, ValueError) as exc:
        print("STOP:", exc, file=sys.stderr)
        sys.exit(2)
