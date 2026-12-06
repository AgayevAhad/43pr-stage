# 43PR Stage

An optional workspace overview and window switcher for [43PR dotfiles](https://github.com/43PR/dotfiles), running on Hyprland and Quickshell.

| Input | Action |
| --- | --- |
| Super+Tab or hover over the workspace indicator | Open the workspace rail |
| Empty area in the workspace rail | Expand to a desktop grid. Esc returns to the rail |
| Ctrl+Tab or hover over an app icon | Open the current workspace's window rail |
| Click a window card | Focus it and park the other eligible tiled windows |
| Ctrl+click a hidden window card | Bring it back alongside visible windows |
| Empty area in the window rail | Hide visible windows. Click again to restore that batch |
| Esc or the panel's shortcut | Close the rail |

Hidden applications also appear as icons inside their workspace card. Preview cards show captured frames when available and fall back to application icons.

## Install

Requires 43PR dotfiles with the supported Quickshell bar structure, Hyprland's Lua dispatcher API, Python 3 and Quickshell. Tested against the 43PR bar at commit `220b0d1` for patch compatibility. Compatibility with other layouts is checked before installation.

Download and extract the release archive or clone the repository. From the extracted project directory, run this as your normal user inside Hyprland:

```sh
./install.sh
```

The installer updates the existing bar and keybindings and saves copies for rollback. Log out and back in once to load both files. If Super+Tab was assigned to the screen lock through 43PR's lock setting, the lock moves to Super+L. Ctrl+Tab becomes a compositor shortcut, so applications no longer receive that combination while this integration is installed.

Use `./install.sh update` from a newer copy to update an installed release. The installer refuses to overwrite managed files that have been edited since the previous installation.

## Restore and uninstall

To restore any windows parked by Stage:

```sh
python3 ~/.config/quickshell/windowctl-ui.py restore
```

To restore the original bar and keybindings, run the following from the project directory, then log out and back in:

```sh
./install.sh rollback
```

## Compatibility

Window actions target numbered workspaces. A compositor that denies capturing a window may show its icon instead. If Quickshell reports a Qt ABI mismatch, use a Quickshell package built against the Qt version installed on your system.

## Credits and license

Independent add-on for [43PR dotfiles](https://github.com/43PR/dotfiles). The interaction design draws inspiration from [Omarchy Stage Manager](https://github.com/debba/omarchy-stage-manager) and KDE's Desktop Grid. The installer adapts integration points in your existing 43PR configuration. See [LICENSE](LICENSE).
