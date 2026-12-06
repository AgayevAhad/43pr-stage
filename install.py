#!/usr/bin/env python3
"""Prepare or opt in to the 43PR Stage pilot for the installed Bar.qml."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
FILES = ("StageViews.qml", "windowctl-ui.py")
CONFIG = Path.home() / ".config/quickshell"
STATE = Path.home() / ".local/state/43pr-stage-pilot-install"
KEYBINDS = Path.home() / ".config/hypr/keybinds.lua"


def replace_once(text, old, new):
    if text.count(old) != 1:
        raise SystemExit(f"43PR variant not supported: {old[:90]!r}")
    return text.replace(old, new, 1)


def patch(text):
    text = replace_once(text, "            id: bar\n            required property var modelData\n            screen: modelData\n            anchors {",
        """            id: bar
            required property var modelData
            screen: modelData
            property alias stageViews: stageIntegration
            StageViews {
                id: stageIntegration
                screen: bar.screen
                monitor: Hyprland.monitorFor(bar.screen)
                barPosition: cfg.position
                barThickness: root.panelThick + root.effEdge
                iconFor: appId => root.iconFor(appId)
            }
            anchors {""")
    text = replace_once(text, "    Variants {\n        model: root.barLive"
                        "\n            ? (cfg.allScreens ? Quickshell.screens : Quickshell.screens.slice(0, 1))"
                        "\n            : []\n        PanelWindow {\n            id: bar",
        """    IpcHandler {
        target: "stage"
        function toggle(view: string): void {
            if (view !== "windows" && view !== "workspaces") return;
            const bars = stageBars.instances;
            if (!bars.length) return;
            let selected = bars[0].stageViews;
            for (let i = 0; i < bars.length; i++) {
                const stage = bars[i].stageViews;
                if (stage.monitor && stage.monitor === Hyprland.focusedMonitor) selected = stage;
            }
            for (let i = 0; i < bars.length; i++) {
                const stage = bars[i].stageViews;
                if (stage !== selected) stage.close();
            }
            selected.toggle(view);
        }
        function close(): void {
            const bars = stageBars.instances;
            for (let i = 0; i < bars.length; i++) bars[i].stageViews.dismissCurrentView();
        }
    }

    Variants {
        id: stageBars
        model: root.barLive
            ? (cfg.allScreens ? Quickshell.screens : Quickshell.screens.slice(0, 1))
            : []
        PanelWindow {
            id: bar""")
    text = replace_once(text, "case \"tasks\":   return ToplevelManager.toplevels.values.length > 0;",
                        'case "tasks":   return true;')
    text = replace_once(text, "readonly property int count: ToplevelManager.toplevels.values.length",
        """readonly property var stage: QsWindow.window?.stageViews
            readonly property int count: stage?.tasks.length ?? 0""")
    text = replace_once(text, "model: ToplevelManager.toplevels\n                    delegate: Interactive",
                        "model: tk.stage?.tasks ?? []\n                    delegate: Interactive")
    text = replace_once(text, 'mid: "tasks"; active: modelData.activated; tip: root.appName(modelData.appId); noHints: true',
        """mid: "tasks"; active: modelData.active; noTip: true
                        onHoveredChanged: if (hovered) tk.stage?.hoverOpen("windows")""")
    text = replace_once(text,
        'primaryHint: "Focus window"; tertiaryHint: "Close window"; onPrimary: modelData.activate()\n                        onTertiary: modelData.close()',
        'primaryHint: "Show windows"; onPrimary: tk.stage?.open("windows")')
    text = text.replace("task.modelData.activated", "task.modelData.active")
    for mouse_id, spaces in (("dotMa", 28), ("wmMa", 12)):
        old = f"id: {mouse_id}; anchors.fill: parent; hoverEnabled: true"
        if mouse_id == "dotMa":
            old += "; cursorShape: Qt.PointingHandCursor"
        handler = (
            'onContainsMouseChanged: {',
            '    const views = QsWindow.window?.stageViews',
            '    if (containsMouse) views?.hoverOpen("workspaces")',
            '}',
        )
        new = old + "".join("\n" + " " * spaces + line for line in handler)
        text = replace_once(text, old, new)
    return text


def patch_keys(text):
    legacy = ('bind(mainMod .. " + Tab", '
              'hl.dsp.exec_cmd(os.getenv("HOME") .. "/.local/bin/stage-manager-toggle"))')
    bindings = (
        'bind(mainMod .. " + Tab", hl.dsp.exec_cmd("qs ipc call stage toggle workspaces"))\n'
        'bind("CTRL + Tab", hl.dsp.exec_cmd("qs ipc call stage toggle windows"))\n'
        'bind("Escape", hl.dsp.exec_cmd("qs ipc call stage close"), { non_consuming = true })'
    )
    if legacy in text:
        text = replace_once(text, legacy, bindings)
    else:
        if 'local function bind(' not in text or 'mainMod .. " + Tab"' in text:
            raise SystemExit("Unsupported or conflicting Super+Tab binding in keybinds.lua")
        text = text.rstrip() + "\n\n-- 43PR Stage\n" + bindings + "\n"
    return replace_once(text, 'mainMod .. " + " .. lock_key,',
        'mainMod .. " + " .. (lock_key:lower() == "tab" and "L" or lock_key),')


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def atomic_copy(source, target, mode=0o644):
    fd, temp = tempfile.mkstemp(dir=target.parent, prefix=".stage-")
    try:
        with os.fdopen(fd, "wb") as output, source.open("rb") as data:
            shutil.copyfileobj(data, output)
            os.fchmod(output.fileno(), mode)
        os.replace(temp, target)
    finally:
        Path(temp).unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["preview", "install", "update", "rollback"])
    parser.add_argument("--config", type=Path, default=CONFIG)
    parser.add_argument("--output", type=Path, default=HERE / "preview")
    args = parser.parse_args()
    config = args.config.resolve(strict=True)
    bar = (config / "Bar.qml").resolve(strict=True)
    if args.action == "preview":
        args.output.mkdir(parents=True, exist_ok=True)
        (args.output / "Bar.qml").write_text(patch(bar.read_text()))
        for name in FILES:
            shutil.copyfile(HERE / name, args.output / name)
        print(args.output)
        return

    state = STATE
    files = [config / name for name in FILES]
    if args.action == "install":
        old_session = Path.home() / ".local/state/stage-window-controller/session.json"
        if old_session.exists():
            raise SystemExit("Phase 02B sessiyası açıqdır. Əvvəl köhnə controller ilə restore et.")
        if state.exists() or any(os.path.lexists(file) for file in files):
            raise SystemExit("Pilot faylları artıq mövcuddur. Əvvəl mövcud vəziyyəti yoxla.")
        replacement = patch(bar.read_text())
        key_path = KEYBINDS.resolve(strict=True)
        new_keys = patch_keys(key_path.read_text())
        result = subprocess.run(["hyprctl", "-j", "activeworkspace"],
                                capture_output=True, text=True, timeout=5)
        if result.returncode or not result.stdout.lstrip().startswith("{"):
            raise SystemExit("Hyprland soketi əlçatan deyil. Bar dəyişdirilmədi.")
        state.mkdir(parents=True, mode=0o700)
        shutil.copy2(bar, state / "original")
        shutil.copy2(key_path, state / "keybinds-original")
        (state / "keybinds-patched").write_text(new_keys)
        (state / "patched").write_text(replacement)
        (state / "bar-path").write_text(str(bar))
        for name, dest in zip(FILES, files, strict=True):
            atomic_copy(HERE / name, dest)
            shutil.copyfile(HERE / name, state / name)
        atomic_copy(state / "patched", bar, stat.S_IMODE(bar.stat().st_mode))
        atomic_copy(state / "keybinds-patched", key_path, stat.S_IMODE(key_path.stat().st_mode))
        print("43PR Stage installed. Log out and back in to load the configuration.")
        return

    if not state.is_dir() or (state / "bar-path").read_text() != str(bar):
        raise SystemExit("Bu bar üçün bərpa nöqtəsi tapılmadı.")
    if digest(bar) != digest(state / "patched"):
        raise SystemExit("Bar sonradan dəyişib. Əl ilə birləşdirmək üçün orijinal fayl: " + str(state / "original"))
    for dest in files:
        if dest.is_symlink() or not dest.is_file() or digest(dest) != digest(state / dest.name):
            raise SystemExit("Pilot faylı dəyişib: " + str(dest))
    key_original = state / "keybinds-original"
    key_patched = state / "keybinds-patched"
    key_path = None
    if args.action == "update" or key_original.exists():
        key_path = KEYBINDS.resolve(strict=True)
        if key_original.exists() and digest(key_path) != digest(key_patched):
            raise SystemExit("Qısayol faylı sonradan dəyişib: " + str(key_path))

    if args.action == "update":
        replacement = patch((state / "original").read_text())
        if not key_original.exists():
            new_keys = patch_keys(key_path.read_text())
            shutil.copy2(key_path, key_original)
            key_patched.write_text(new_keys)
        (state / "patched").write_text(replacement)
        for name, dest in zip(FILES, files, strict=True):
            atomic_copy(HERE / name, dest)
            shutil.copyfile(HERE / name, state / name)
        atomic_copy(state / "patched", bar, stat.S_IMODE(bar.stat().st_mode))
        atomic_copy(key_patched, key_path, stat.S_IMODE(key_original.stat().st_mode))
        print("Stage paneli və qısayollar yeniləndi.")
        return

    pilot_session = Path.home() / ".local/state/43pr-stage-pilot/session.json"
    if pilot_session.exists():
        subprocess.run(["python3", str(config / FILES[1]), "restore"], check=True)
    atomic_copy(state / "original", bar, stat.S_IMODE((state / "original").stat().st_mode))
    if key_original.exists():
        atomic_copy(key_original, key_path, stat.S_IMODE(key_original.stat().st_mode))
    for file in files:
        file.unlink()
    for file in state.iterdir():
        file.unlink()
    state.rmdir()
    print("43PR barı bərpa edildi.")


if __name__ == "__main__":
    main()
