import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

ShellRoot {
    StageViews {
        id: stage
        previewOnly: true
        screen: Quickshell.screens[0] ?? null
        monitor: screen ? Hyprland.monitorFor(screen) : null
        barPosition: "top"
        barThickness: 30
        iconFor: appId => Quickshell.iconPath(DesktopEntries.byId(appId)?.icon || appId, "application-x-executable")
    }

    IpcHandler {
        target: "stage-preview"
        function windows(): void { stage.open("windows") }
        function workspaces(): void { stage.open("workspaces") }
        function close(): void { stage.close() }
    }
}
