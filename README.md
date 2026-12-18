# 43PR Stage

An optional workspace overview and window switcher for [43PR dotfiles](https://github.com/43PR/dotfiles), running on Hyprland and Quickshell.

| Input | Action |
| --- | --- |
| Super+Tab or hover over the workspace indicator | Open the workspace rail |
| Empty area in the workspace rail | Expand to a desktop grid. Esc returns to the rail |
| Ctrl+Tab or hover over an app icon | Open the current workspace's window rail |
| Click a window card | Focus it and park the other eligible tiled windows |
| Ctrl+click a window card | Keep that window alongside the visible tiled windows |
| Click a saved group | Reopen its members in Hyprland’s native tiling layout |
| Hover over a group and click × | Remove the saved group and keep its applications open |
| Empty area in the window rail | Hide the visible windows |
| Pəncərələri bərpa et | Restore the parked windows on the current workspace |
| Esc or the panel's shortcut | Close the rail |

After Ctrl+click builds a tiled set, hiding it or selecting a single window saves the set as a group. Each member keeps its own card. The group preview shows the saved arrangement, and Hyprland chooses the live split sizes when the group is reopened.

Individual and group cards share the same per-window preview. A group places those previews in the saved proportions with a narrow gap. Visible windows can be captured with Quickshell or `grim`. When the window rail opens, Stage can fill missing previews for parked windows on a temporary headless output without explicitly switching focus. If capture is unavailable, the card shows an icon or title.

## Install

Requires 43PR dotfiles with the supported Quickshell bar structure, Hyprland's Lua dispatcher API, Python 3 and Quickshell. Install `grim` for region capture and automatic background previews. Tested against the 43PR bar at commit `220b0d1` for patch compatibility. Compatibility with other layouts is checked before installation.

Download and extract the release archive or clone the repository. From the extracted project directory, run this as your normal user inside Hyprland:

```sh
./install.sh
```

The installer updates the existing bar and keybindings and saves copies for rollback. Log out and back in once to load both files. If Super+Tab was assigned to the screen lock through 43PR's lock setting, the lock moves to Super+L. Ctrl+Tab becomes a compositor shortcut, so applications no longer receive that combination while this integration is installed.

To update an existing installation, run this from the newer project directory.

```sh
./install.sh update
```

The installer checks managed files for local edits before overwriting them. Quickshell normally reloads the updated configuration if file watching is enabled. If it does not reload, log out and back in.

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
