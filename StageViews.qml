import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Wayland

Scope {
    id: stage
    required property var monitor
    required property var screen
    required property string barPosition
    required property int barThickness
    required property var iconFor
    property bool previewOnly: false
    property string mode: ""
    property bool gridExpanded: false
    property string lastView: ""
    property string errorText: ""
    property var session: null
    property var windows: []
    property var workspaces: []
    property var clientGeometry: ({})
    readonly property int current: monitor?.activeWorkspace?.id ?? 0
    readonly property var currentWindows: windows.filter(window => window.workspace === current)
    readonly property var tasks: currentWindows.filter((window, index, list) => index === list.findIndex(other => other.appId === window.appId))

    onCurrentChanged: refresh.restart()

    function hoverOpen(view) {
        if (mode === "")
            open(view);
    }

    function toggle(view) {
        if (mode === view)
            close();
        else
            open(view);
    }

    function open(view) {
        const changed = mode !== view;
        if (changed)
            errorText = "";
        gridExpanded = false;
        lastView = view;
        mode = view;
        if (changed && !geometryQuery.running)
            geometryQuery.running = true;
    }

    function close() {
        gridExpanded = false;
        mode = "";
    }

    function dismissCurrentView() {
        if (gridExpanded)
            gridExpanded = false;
        else
            close();
    }

    function rebuild() {
        try {
            const candidate = JSON.parse(sessionFile.text());
            session = candidate.schema === 2 && candidate.instance === Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE") && candidate.hidden ? candidate : null;
        } catch (_) {
            session = null;
        }

        const tracked = session?.hidden ?? {};
        const nextWindows = [];
        const toplevels = Hyprland.toplevels.values;
        for (let index = 0; index < toplevels.length; index++) {
            const toplevel = toplevels[index];
            const raw = toplevel.lastIpcObject ?? {};
            const address = String(raw.address ?? toplevel.address ?? "").replace(/^(?!0x)(?=[0-9a-f]+$)/i, "0x");
            const ipc = clientGeometry[address] ?? raw;
            const hidden = (raw.workspace?.name ?? toplevel.workspace?.name ?? ipc.workspace?.name) === "special:43pr_stage_pilot" && Number(tracked[address]) > 0;
            const workspace = hidden ? Number(tracked[address]) : Number(toplevel.workspace?.id ?? ipc.workspace?.id);
            if (ipc.mapped === false || !(workspace > 0))
                continue;
            const appId = toplevel.wayland?.appId || ipc.initialClass || ipc.class || address;
            nextWindows.push({
                address,
                workspace,
                appId,
                hidden,
                title: toplevel.title || ipc.title || appId,
                wayland: toplevel.wayland,
                at: ipc.at,
                size: ipc.size,
                active: toplevel === Hyprland.activeToplevel
            });
        }
        for (const address of Object.keys(tracked)) {
            if (nextWindows.some(window => window.address === address))
                continue;
            const cached = windows.find(window => window.address === address);
            const ipc = clientGeometry[address] ?? {};
            const appId = ipc.initialClass || ipc.class || cached?.appId || "application-x-executable";
            nextWindows.push({
                address,
                workspace: Number(tracked[address]),
                appId,
                title: ipc.title || cached?.title || appId,
                hidden: true,
                wayland: null
            });
        }
        const nextWorkspaces = [];
        const entries = Hyprland.workspaces.values;
        for (let index = 0; index < entries.length; index++) {
            if (entries[index].id > 0)
                nextWorkspaces.push(entries[index]);
        }
        nextWindows.sort((left, right) => left.address.localeCompare(right.address));
        if (windows.length !== nextWindows.length || nextWindows.some((window, index) => {
            const old = windows[index];
            return old.address !== window.address || old.workspace !== window.workspace || old.wayland !== window.wayland || old.hidden !== window.hidden || old.appId !== window.appId || old.title !== window.title || String(old.at) !== String(window.at) || String(old.size) !== String(window.size);
        }))
            windows = nextWindows;

        nextWorkspaces.sort((left, right) => left.id - right.id);
        if (workspaces.length !== nextWorkspaces.length || nextWorkspaces.some((workspace, index) => workspace !== workspaces[index]))
            workspaces = nextWorkspaces;
    }

    function select(window, split) {
        if (previewOnly || action.running || window.workspace !== current)
            return;
        run(["ui", split ? "split" : "solo", window.address, String(current)]);
    }

    function switchWorkspace(id) {
        if (previewOnly || !Number.isSafeInteger(id) || id <= 0)
            return;
        Hyprland.dispatch("hl.dsp.focus({ workspace = " + id + " })");
    }

    function newWorkspace() {
        const highest = workspaces.reduce((id, workspace) => Math.max(id, workspace.id), 0);
        switchWorkspace(highest + 1);
    }

    function run(args) {
        if (previewOnly || action.running)
            return;
        errorText = "";
        action.exec(["python3", decodeURIComponent(Qt.resolvedUrl("windowctl-ui.py").toString().replace(/^file:\/\//, ""))].concat(args));
    }

    FileView {
        id: sessionFile
        path: Quickshell.env("HOME") + "/.local/state/43pr-stage-pilot/session.json"
        watchChanges: true
        blockLoading: true
        printErrors: false
        onFileChanged: {
            reload();
            refresh.restart();
        }
        onLoaded: refresh.restart()
        onLoadFailed: refresh.restart()
    }
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (/^(workspace|focusedmon|openwindow|closewindow|movewindow|activewindow|windowtitle|changefloatingmode|fullscreen|monitor|createworkspace|destroyworkspace)/.test(event.name))
                refresh.restart();
        }
    }
    Connections {
        target: Hyprland.toplevels
        function onValuesChanged() {
            refresh.restart();
        }
    }
    Component.onCompleted: refresh.restart()
    Timer {
        id: refresh
        interval: 100
        onTriggered: stage.rebuild()
    }
    Process {
        id: geometryQuery
        command: ["hyprctl", "-j", "clients"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const entries = JSON.parse(text);
                    const geometry = ({});
                    for (const client of entries)
                        geometry[client.address] = client;
                    stage.clientGeometry = geometry;
                    stage.rebuild();
                } catch (_) {
                    stage.clientGeometry = ({});
                }
            }
        }
    }
    Process {
        id: action
        stderr: StdioCollector {
            id: errors
        }
        onExited: function (code) {
            sessionFile.reload();
            refresh.restart();
            if (code !== 0)
                stage.errorText = errors.text.trim() || "Pəncərə əməliyyatı baş tutmadı.";
        }
    }

    component SnapshotView: ScreencopyView {
        id: snapshot
        required property bool captureRequested
        property int attempts: 0
        live: false

        onCaptureRequestedChanged: {
            if (captureRequested)
                attempts = 0;
        }
        onCaptureSourceChanged: attempts = 0

        Timer {
            interval: 240
            repeat: true
            running: snapshot.captureRequested && snapshot.captureSource != null && !snapshot.hasContent && snapshot.attempts < 4
            onTriggered: {
                snapshot.attempts++;
                snapshot.captureFrame();
            }
        }
    }

    PanelWindow {
        id: panel
        screen: stage.screen
        visible: stage.mode !== ""
        color: stage.gridExpanded ? "#df101720" : "transparent"
        exclusionMode: stage.gridExpanded ? ExclusionMode.Ignore : ExclusionMode.Normal
        exclusiveZone: stage.gridExpanded ? 0 : implicitWidth
        mask: Region {
            item: rail
        }
        anchors {
            left: stage.gridExpanded || stage.barPosition !== "right"
            right: stage.gridExpanded || stage.barPosition === "right"
            top: true
            bottom: true
        }
        margins {
            top: stage.barPosition === "top" ? stage.barThickness : 0
            bottom: stage.barPosition === "bottom" ? stage.barThickness : 0
            left: stage.barPosition === "left" ? stage.barThickness : 0
            right: stage.barPosition === "right" ? stage.barThickness : 0
        }
        implicitWidth: Math.min(194, stage.screen?.width ?? 194)
        WlrLayershell.layer: WlrLayer.Top
        WlrLayershell.namespace: "43pr-stage"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand

        Item {
            id: rail
            width: parent.width
            height: parent.height
            focus: true
            transform: Translate {
                x: panel.visible ? 0 : (stage.barPosition === "right" ? 22 : -22)
                Behavior on x {
                    NumberAnimation {
                        duration: 180
                        easing.type: Easing.OutCubic
                    }
                }
            }
            Keys.onEscapePressed: event => {
                if (stage.previewOnly)
                    stage.dismissCurrentView();
                else
                    event.accepted = false;
            }
            Flickable {
                id: layout
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: 8
                anchors.rightMargin: 8
                anchors.verticalCenter: parent.verticalCenter
                height: stage.gridExpanded ? parent.height - 16
                    : Math.min(parent.height - 16, Math.max(54, contentHeight + 20))
                contentHeight: cards.implicitHeight
                topMargin: stage.gridExpanded ? 0 : 8
                clip: true

                Column {
                    id: cards
                    width: layout.width
                    spacing: 14
                    Repeater {
                        model: stage.lastView === "windows" ? stage.currentWindows : []
                        delegate: Item {
                            id: windowCard
                            readonly property bool stageClickable: true
                            required property var modelData
                            readonly property real sourceWidth: capture.sourceSize.width > 0 ? capture.sourceSize.width : (Number(modelData.size?.[0]) || 145)
                            readonly property real sourceHeight: capture.sourceSize.height > 0 ? capture.sourceSize.height : (Number(modelData.size?.[1]) || 100)
                            readonly property real sourceRatio: sourceWidth / sourceHeight
                            readonly property real previewWidth: Math.min(width - 26, 112 * sourceRatio) * 1.05
                            readonly property real previewHeight: previewWidth / sourceRatio
                            width: cards.width
                            height: previewHeight + 16

                            Rectangle {
                                id: roundedMask
                                width: surface.width
                                height: surface.height
                                radius: 9
                                antialiasing: true
                                visible: false
                                layer.enabled: true
                            }

                            Rectangle {
                                id: surface
                                x: 15
                                y: 6
                                readonly property real vanishingY: cards.height / 2 - windowCard.y - y
                                readonly property real depth: 0.10 / Math.max(1, width)
                                transform: Matrix4x4 {
                                    matrix: Qt.matrix4x4(1, 0, 0, 0, surface.depth * surface.vanishingY, 1, 0, 0, 0, 0, 1, 0, surface.depth, 0, 0, 1)
                                }
                                width: windowCard.previewWidth
                                height: windowCard.previewHeight
                                color: "#d51c2530"
                                clip: true
                                layer.enabled: true
                                layer.effect: MultiEffect {
                                    maskEnabled: true
                                    maskSource: roundedMask
                                    shadowEnabled: true
                                    shadowColor: "#68071119"
                                    shadowBlur: 0.65
                                    shadowVerticalOffset: 2
                                }

                                SnapshotView {
                                    id: capture
                                    anchors.fill: parent
                                    captureSource: windowCard.modelData.wayland
                                    paintCursor: false
                                    captureRequested: stage.mode === "windows" && !windowCard.modelData.hidden
                                    opacity: hasContent ? 1 : 0
                                }
                                Text {
                                    anchors.centerIn: parent
                                    width: parent.width - 14
                                    horizontalAlignment: Text.AlignHCenter
                                    color: "#e2eaf2"
                                    font.pixelSize: 11
                                    elide: Text.ElideRight
                                    visible: !capture.hasContent
                                    text: windowCard.modelData.title
                                }
                            }

                            Image {
                                x: 1
                                y: surface.y + surface.height - height + 6
                                width: 30
                                height: 30
                                source: stage.iconFor(windowCard.modelData.appId)
                            }
                            Accessible.name: modelData.title
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: mouse => stage.select(windowCard.modelData, (mouse.modifiers & Qt.ControlModifier) !== 0)
                            }
                        }
                    }
                    Grid {
                        id: workspaceGrid
                        visible: stage.lastView === "workspaces"
                        width: cards.width
                        columns: stage.gridExpanded ? Math.max(1, Math.ceil(Math.sqrt(stage.workspaces.length))) : 1
                        spacing: 14
                        readonly property int rows: Math.max(1, Math.ceil(stage.workspaces.length / columns))
                        readonly property real cellWidth: (width - (columns - 1) * spacing) / columns
                        readonly property real cellHeight: stage.gridExpanded ? Math.max(90, (layout.height - 60 - (rows - 1) * spacing) / rows) : 124

                        Repeater {
                            model: stage.lastView === "workspaces" ? stage.workspaces : []
                            delegate: Rectangle {
                                id: workspaceCard
                                readonly property bool stageClickable: true
                                required property var modelData
                                readonly property var output: modelData.monitor?.lastIpcObject ?? {}
                                readonly property var visibleWindows: stage.windows.filter(window => window.workspace === modelData.id && !window.hidden)
                                readonly property real outputScale: Number(output.scale) || 1
                                readonly property real outputWidth: ((Number(output.transform) % 2 === 1 ? Number(output.height) : Number(output.width)) || stage.screen?.width || 1920) / outputScale
                                readonly property real outputHeight: ((Number(output.transform) % 2 === 1 ? Number(output.width) : Number(output.height)) || stage.screen?.height || 1080) / outputScale
                                width: workspaceGrid.cellWidth
                                height: workspaceGrid.cellHeight
                                radius: 8
                                color: "transparent"
                                border.width: 0
                                Item {
                                    id: map
                                    readonly property real heightLimit: stage.gridExpanded ? parent.height - 30 : 95
                                    width: Math.min(parent.width - 12, heightLimit * workspaceCard.outputWidth / workspaceCard.outputHeight)
                                    height: width * workspaceCard.outputHeight / workspaceCard.outputWidth
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    anchors.top: parent.top
                                    anchors.topMargin: 5
                                    clip: true
                                    Rectangle {
                                        anchors.fill: parent
                                        color: "#d51c2530"
                                        radius: 6
                                        border.color: workspaceCard.modelData.id === stage.current ? "#9ec6ff" : "transparent"
                                    }
                                    Repeater {
                                        model: workspaceCard.visibleWindows
                                        delegate: Rectangle {
                                            id: rectangle
                                            required property var modelData
                                            required property int index
                                            readonly property real sourceX: Number(modelData.at?.[0]) - (Number(workspaceCard.output.x) || 0)
                                            readonly property real sourceY: Number(modelData.at?.[1]) - (Number(workspaceCard.output.y) || 0)
                                            readonly property real sourceWidth: Number(modelData.size?.[0])
                                            readonly property real sourceHeight: Number(modelData.size?.[1])
                                            readonly property bool hasGeometry: sourceWidth > 0 && sourceHeight > 0 && sourceX < workspaceCard.outputWidth && sourceY < workspaceCard.outputHeight && sourceX + sourceWidth > 0 && sourceY + sourceHeight > 0
                                            readonly property int columns: Math.ceil(Math.sqrt(workspaceCard.visibleWindows.length))
                                            readonly property int rows: Math.ceil(workspaceCard.visibleWindows.length / columns)
                                            x: hasGeometry ? sourceX * map.width / workspaceCard.outputWidth : (index % columns) * map.width / columns + 2
                                            y: hasGeometry ? sourceY * map.height / workspaceCard.outputHeight : Math.floor(index / columns) * map.height / rows + 2
                                            width: hasGeometry ? Math.max(1, sourceWidth * map.width / workspaceCard.outputWidth) : Math.max(1, map.width / columns - 4)
                                            height: hasGeometry ? Math.max(1, sourceHeight * map.height / workspaceCard.outputHeight) : Math.max(1, map.height / rows - 4)
                                            color: "#51647a"
                                            border.color: "#8da5bd"
                                            z: modelData.active ? 1 : 0
                                            SnapshotView {
                                                id: tileCapture
                                                anchors.fill: parent
                                                captureSource: rectangle.modelData.wayland ?? null
                                                captureRequested: stage.mode === "workspaces"
                                                paintCursor: false
                                                opacity: hasContent ? 1 : 0
                                            }
                                            Image {
                                                anchors.centerIn: parent
                                                width: Math.min(parent.width, parent.height, 18)
                                                height: width
                                                visible: !tileCapture.hasContent
                                                source: stage.iconFor(rectangle.modelData.appId)
                                            }
                                        }
                                    }
                                }
                                Flickable {
                                    width: Math.min(map.width - 12, hiddenIcons.width)
                                    height: 21
                                    anchors.left: map.left
                                    anchors.leftMargin: 6
                                    anchors.bottom: map.bottom
                                    anchors.bottomMargin: 6
                                    contentWidth: hiddenIcons.width
                                    clip: true
                                    Row {
                                        id: hiddenIcons
                                        spacing: 5
                                        Repeater {
                                            model: stage.windows.filter(window => window.workspace === workspaceCard.modelData.id && window.hidden)
                                            delegate: Image {
                                                required property var modelData
                                                width: 21
                                                height: 21
                                                source: stage.iconFor(modelData.appId)
                                                Accessible.name: modelData.title + " (gizli)"
                                            }
                                        }
                                    }
                                }
                                Text {
                                    anchors.bottom: parent.bottom
                                    anchors.left: parent.left
                                    anchors.margins: 6
                                    color: "#eef3fc"
                                    text: "Workspace " + workspaceCard.modelData.id
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: stage.switchWorkspace(workspaceCard.modelData.id)
                                }
                            }
                        }
                    }
                    Rectangle {
                        readonly property bool stageClickable: true
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: stage.gridExpanded ? Math.min(220, cards.width) : cards.width
                        height: 32
                        radius: 6
                        color: "#a8273341"
                        visible: stage.mode === "workspaces" || (stage.mode === "windows" && Object.values(stage.session?.hidden ?? {}).includes(stage.current))
                        Text {
                            anchors.centerIn: parent
                            color: "#eef3fc"
                            text: stage.mode === "workspaces" ? "+ Yeni workspace" : "Pəncərələri bərpa et"
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: stage.mode === "workspaces" ? stage.newWorkspace() : stage.run(["ui", "restore", String(stage.current)])
                        }
                    }
                    Text {
                        width: cards.width
                        visible: stage.errorText !== ""
                        text: stage.errorText
                        wrapMode: Text.Wrap
                        color: "#ffc1bd"
                    }
                }
            }

            MouseArea {
                id: backgroundClick
                anchors.fill: parent
                enabled: !stage.gridExpanded && !stage.previewOnly
                acceptedButtons: Qt.LeftButton
                onPressed: mouse => {
                    const insideList = layout.mapFromItem(backgroundClick, mouse.x, mouse.y);
                    if (!layout.contains(insideList)) return;
                    const pos = cards.mapFromItem(backgroundClick, mouse.x, mouse.y);
                    const item = cards.childAt(pos.x, pos.y);
                    if (item?.stageClickable) mouse.accepted = false;
                    else if (item === workspaceGrid) {
                        const gridPos = workspaceGrid.mapFromItem(backgroundClick, mouse.x, mouse.y);
                        if (workspaceGrid.childAt(gridPos.x, gridPos.y)?.stageClickable)
                            mouse.accepted = false;
                    }
                }
                onClicked: {
                    if (stage.mode === "windows") stage.run(["ui", "desktop", String(stage.current)]);
                    else if (stage.mode === "workspaces") stage.gridExpanded = true;
                }
            }
        }
    }
}
