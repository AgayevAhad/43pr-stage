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
    property bool autoCaptureStarted: false
    property var session: null
    property var windows: []
    property var workspaces: []
    property var clientGeometry: ({})
    property var previews: ({})
    property var currentWindowAddresses: []
    property var windowsByAddress: ({})
    readonly property int current: monitor?.activeWorkspace?.id ?? 0
    readonly property var currentWindows: windows.filter(window => window.workspace === current)
    readonly property var tasks: currentWindows.filter((window, index, list) => index === list.findIndex(other => other.appId === window.appId))

    onCurrentChanged: refresh.restart()
    onCurrentWindowsChanged: {
        const addresses = currentWindows.map(window => window.address);
        if (addresses.join(",") !== currentWindowAddresses.join(","))
            currentWindowAddresses = addresses;
    }

    function previewKind(window) {
        if (!window || window.hidden)
            return "";
        const visible = windows.filter(other => other.workspace === window.workspace && !other.hidden && other.tiled);
        return window.tiled && visible.length === 1 ? "solo" : "split";
    }

    function rememberPreview(address, pid, result, ratio, kind, size) {
        const window = windowsByAddress[address];
        if (!window || window.pid !== pid || previewKind(window) !== kind
            || String(window.size) !== size || result.url.toString() === "")
            return;
        const windowRatio = window.size[0] / window.size[1];
        if (!Number.isFinite(windowRatio) || !Number.isFinite(ratio)
            || Math.abs(ratio / windowRatio - 1) > 0.05)
            return;
        storePreview(address, pid, result, ratio, kind);
    }

    function storePreview(address, pid, result, ratio, kind) {
        const frame = { result, ratio, pid };
        const previous = previews[address] ?? {};
        previews = Object.assign({}, previews, {
            [address]: Object.assign({}, previous, { [kind]: frame, latest: frame, pid })
        });
    }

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
        if (changed) {
            errorText = "";
            autoCaptureStarted = false;
        }
        gridExpanded = false;
        lastView = view;
        mode = view;
        if (changed)
            refresh.restart();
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
        const toplevelByAddress = ({});
        for (let index = 0; index < toplevels.length; index++) {
            const toplevel = toplevels[index];
            const address = String(toplevel.lastIpcObject?.address ?? toplevel.address ?? "").replace(/^(?!0x)(?=[0-9a-f]+$)/i, "0x");
            toplevelByAddress[address] = toplevel;
        }
        // Match the controller's client list. Toplevels supply preview handles.
        for (const address of Object.keys(clientGeometry)) {
            const ipc = clientGeometry[address];
            const toplevel = toplevelByAddress[address];
            const hidden = ipc.workspace?.name === "special:43pr_stage_pilot" && Number(tracked[address]) > 0;
            const workspace = hidden ? Number(tracked[address]) : Number(ipc.workspace?.id);
            if (ipc.mapped === false || !(workspace > 0))
                continue;
            const appId = toplevel?.wayland?.appId || ipc.initialClass || ipc.class || address;
            nextWindows.push({
                address,
                pid: ipc.pid,
                workspace,
                appId,
                hidden,
                title: ipc.title || toplevel?.title || appId,
                wayland: toplevel?.wayland ?? null,
                at: ipc.at,
                size: ipc.size,
                tiled: !ipc.floating && !ipc.pinned && !(ipc.grouped?.length),
                active: toplevel != null && toplevel === Hyprland.activeToplevel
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
            return old.address !== window.address || old.pid !== window.pid || old.workspace !== window.workspace || old.wayland !== window.wayland || old.hidden !== window.hidden || old.tiled !== window.tiled || old.appId !== window.appId || old.title !== window.title || String(old.at) !== String(window.at) || String(old.size) !== String(window.size);
        })) {
            const byAddress = ({});
            for (const window of nextWindows)
                byAddress[window.address] = window;
            windowsByAddress = byAddress;
            windows = nextWindows;
        }

        nextWorkspaces.sort((left, right) => left.id - right.id);
        if (workspaces.length !== nextWorkspaces.length || nextWorkspaces.some((workspace, index) => workspace !== workspaces[index]))
            workspaces = nextWorkspaces;
    }

    readonly property var currentGroups: {
        const result = [];
        const groups = session?.groups ?? {};
        for (const id of Object.keys(groups)) {
            const group = groups[id];
            if (group.workspace !== current)
                continue;
            const members = group.members.filter(member => {
                const window = windowsByAddress[member.address];
                return window?.pid === member.pid && window.workspace === current;
            });
            if (members.length < 2)
                continue;
            const left = Math.min(...members.map(member => member.at[0]));
            const top = Math.min(...members.map(member => member.at[1]));
            const right = Math.max(...members.map(member => member.at[0] + member.size[0]));
            const bottom = Math.max(...members.map(member => member.at[1] + member.size[1]));
            result.push({ id, members, left, top, width: right - left, height: bottom - top });
        }
        return result;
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

    readonly property string controllerPath: decodeURIComponent(
        Qt.resolvedUrl("windowctl-ui.py").toString().replace(/^file:\/\//, ""))

    function canCaptureRegion(window) {
        return window != null && (window.tiled || session?.group_floating?.[window.address]?.[1] === window.pid);
    }

    function run(args) {
        if (previewOnly || action.running || beforeMove.running || fillPreviews.running)
            return;
        errorText = "";
        const command = ["python3", controllerPath].concat(args);
        const captureModes = ["desktop", "solo", "split", "group"];
        const candidates = args[0] === "ui" && captureModes.includes(args[1])
            ? currentWindows.filter(window => !window.hidden && canCaptureRegion(window)
                && !previews[window.address]?.[previewKind(window)]) : [];
        if (candidates.length === 0) {
            action.exec(command);
            return;
        }
        beforeMove.commandAfterCapture = command;
        const captureCommand = ["python3", controllerPath, "snapshots"];
        for (const window of candidates)
            captureCommand.push(window.address, String(window.pid));
        beforeMove.exec(captureCommand);
    }

    Process {
        id: beforeMove
        property var commandAfterCapture: []
        stdout: StdioCollector { id: capturedFrames }
        onExited: function (code) {
            if (code === 0) {
                try {
                    for (const frame of JSON.parse(capturedFrames.text)) {
                        const kind = stage.previewKind(stage.windowsByAddress[frame.address]);
                        if (kind !== "")
                            stage.rememberPreview(frame.address, frame.pid, frame, frame.ratio, kind, frame.size);
                    }
                } catch (_) {
                    // Moving windows still works if the compositor cannot capture them.
                }
            }
            action.exec(commandAfterCapture);
        }
    }

    readonly property var missingPreviews: currentWindows
        .filter(window => window.hidden && window.tiled && !previews[window.address]?.solo)
        .map(window => window.address)

    Timer {
        interval: 450
        running: stage.mode === "windows" && !stage.previewOnly && !stage.autoCaptureStarted
            && stage.missingPreviews.length > 0 && !fillPreviews.running && !action.running && !beforeMove.running
        onTriggered: {
            stage.autoCaptureStarted = true;
            fillPreviews.exec(["python3", stage.controllerPath, "fill-previews",
                               String(stage.current)].concat(stage.missingPreviews));
        }
    }

    Process {
        id: fillPreviews
        stderr: StdioCollector { id: fillErrors }
        stdout: StdioCollector {
            onStreamFinished: {
                for (const line of text.trim().split("\n")) {
                    if (line === "")
                        continue;
                    try {
                        const frame = JSON.parse(line);
                        if (stage.clientGeometry[frame.address]?.pid === frame.pid)
                            stage.storePreview(frame.address, frame.pid, frame, frame.ratio, "solo");
                    } catch (_) {
                        // Ignore incomplete output from a stopped capture.
                    }
                }
            }
        }
        onExited: function (code) {
            sessionFile.reload();
            refresh.restart();
            if (code !== 0) {
                const message = fillErrors.text.trim() || "Önizləmə çəkilişi tamamlanmadı.";
                console.warn("Stage preview capture:", message);
                stage.errorText = message;
            }
        }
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
        onTriggered: {
            if (geometryQuery.running)
                restart();
            else
                geometryQuery.running = true;
        }
    }
    Process {
        id: geometryQuery
        command: ["hyprctl", "-j", "clients"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const entries = JSON.parse(text);
                    if (!Array.isArray(entries))
                        return;
                    const geometry = ({});
                    for (const client of entries) {
                        if (/^0x[0-9a-f]+$/i.test(client?.address ?? ""))
                            geometry[client.address] = client;
                    }
                    const retained = Object.assign({}, stage.previews);
                    let removed = false;
                    for (const address of Object.keys(retained)) {
                        if (!geometry[address] || geometry[address].pid !== retained[address].pid) {
                            delete retained[address];
                            removed = true;
                        }
                    }
                    if (removed)
                        stage.previews = retained;
                    stage.clientGeometry = geometry;
                    stage.rebuild();
                } catch (_) {
                    // Keep the last valid client list if the IPC query fails.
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

    readonly property real standardPreviewRatio: 145 / 100

    function previewWidth(cardWidth, ratio) {
        return Math.min(cardWidth - 26, 112 * ratio) * 1.05;
    }

    component PreviewFrame: Rectangle {
        id: frame
        required property real railCenter
        x: 15
        y: 6
        radius: 16
        antialiasing: true
        color: "#d51c2530"
        readonly property real depth: 0.10 / Math.max(1, width)
        readonly property real vanishingY: railCenter - parent.y - y
        transform: Matrix4x4 {
            matrix: Qt.matrix4x4(1, 0, 0, 0, frame.depth * frame.vanishingY, 1, 0, 0,
                                 0, 0, 1, 0, frame.depth, 0, 0, 1)
        }
    }

    component SnapshotView: Item {
        id: snapshot
        required property var window
        required property bool captureRequested
        property bool cropToFill: false
        property string previewVariant: "latest"
        clip: cropToFill
        readonly property var cached: stage.previews[window?.address]?.[previewVariant]
        readonly property bool showLive: capture.hasContent && readyKey !== "" && readyKey === captureKey
            && (previewVariant === "latest" || (captureKind === previewVariant && saved.status !== Image.Ready))
        readonly property bool hasContent: showLive || saved.status === Image.Ready
        readonly property string captureKind: stage.previewKind(window)
        readonly property string captureKey: captureRequested && captureKind !== ""
            ? [window?.address, window?.pid, window?.size, captureKind].join(":") : ""
        property string readyKey: ""

        onCaptureKeyChanged: {
            readyKey = "";
            if (captureKey !== "")
                settleCapture.restart();
        }

        Timer {
            id: settleCapture
            interval: 150
            onTriggered: snapshot.readyKey = snapshot.captureKey
        }

        Timer {
            interval: 360
            running: snapshot.readyKey !== ""
                && stage.previews[snapshot.window?.address]?.[snapshot.captureKind] === undefined
            onTriggered: {
                if (regionCapture.running || !stage.canCaptureRegion(snapshot.window))
                    return;
                regionCapture.address = snapshot.window.address;
                regionCapture.pid = snapshot.window.pid;
                regionCapture.kind = snapshot.captureKind;
                regionCapture.key = snapshot.readyKey;
                regionCapture.exec(["python3", stage.controllerPath, "snapshot", regionCapture.address, String(regionCapture.pid)]);
            }
        }

        Process {
            id: regionCapture
            property string address: ""
            property int pid: 0
            property string kind: ""
            property string key: ""
            stdout: StdioCollector {
                onStreamFinished: {
                    if (!text || regionCapture.key !== snapshot.readyKey
                        || stage.previews[regionCapture.address]?.[regionCapture.kind])
                        return;
                    try {
                        const frame = JSON.parse(text);
                        stage.rememberPreview(regionCapture.address, regionCapture.pid, frame, frame.ratio,
                                              regionCapture.kind, frame.size);
                    } catch (_) {
                        // A missing frame leaves the existing preview in place.
                    }
                }
            }
        }

        Image {
            id: saved
            anchors.fill: parent
            source: snapshot.cached?.result.url ?? ""
            fillMode: snapshot.cropToFill ? Image.PreserveAspectCrop : Image.PreserveAspectFit
            cache: false
            z: 1
            visible: !snapshot.showLive
        }

        Item {
            anchors.fill: parent
            opacity: snapshot.showLive ? 1 : 0

            ScreencopyView {
                id: capture
                anchors.centerIn: parent
                readonly property real aspect: sourceSize.height > 0 ? sourceSize.width / sourceSize.height : 0
                width: aspect > 0 ? Math.min(snapshot.width, snapshot.height * aspect) : snapshot.width
                height: aspect > 0 ? width / aspect : snapshot.height
                captureSource: snapshot.readyKey !== "" ? (snapshot.window?.wayland ?? null) : null
                paintCursor: false
                live: false
                property int attempts: 0

                onCaptureSourceChanged: attempts = 0
                onHasContentChanged: {
                    if (!hasContent || snapshot.readyKey === "" || !snapshot.window
                        || width <= 0 || height <= 0)
                        return;
                    const address = snapshot.window.address;
                    const pid = snapshot.window.pid;
                    const kind = snapshot.captureKind;
                    const size = String(snapshot.window.size);
                    const ratio = aspect;
                    const scale = Math.min(2, 320 / Math.max(width, height));
                    grabToImage(result => stage.rememberPreview(address, pid, result, ratio, kind, size),
                                Qt.size(Math.max(1, Math.round(width * scale)),
                                        Math.max(1, Math.round(height * scale))));
                }

                Timer {
                    interval: 240
                    repeat: true
                    running: capture.captureSource != null && !capture.hasContent && capture.attempts < 4
                    onTriggered: {
                        capture.attempts++;
                        capture.captureFrame();
                    }
                }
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
                        model: stage.lastView === "windows" ? stage.currentGroups : []
                        delegate: Item {
                            id: groupCard
                            readonly property bool stageClickable: true
                            required property var modelData
                            width: cards.width
                            height: groupPreview.height + 16
                            Accessible.name: modelData.members.map(member =>
                                stage.windowsByAddress[member.address]?.title ?? "").join(" · ")

                            PreviewFrame {
                                id: groupPreview
                                railCenter: cards.height / 2
                                width: stage.previewWidth(groupCard.width, stage.standardPreviewRatio)
                                height: width / stage.standardPreviewRatio

                                color: "transparent"

                                Rectangle {
                                    id: groupMask
                                    anchors.fill: parent
                                    radius: groupPreview.radius
                                    antialiasing: true
                                    visible: false
                                    layer.enabled: true
                                }

                                Item {
                                    id: groupScreen
                                    anchors.fill: parent
                                    readonly property real horizontalScale: width / groupCard.modelData.width
                                    readonly property real verticalScale: height / groupCard.modelData.height
                                    layer.enabled: true
                                    layer.effect: MultiEffect {
                                        maskEnabled: true
                                        maskSource: groupMask
                                        autoPaddingEnabled: false
                                    }

                                    Repeater {
                                        model: groupCard.modelData.members
                                        delegate: Rectangle {
                                            id: groupTile
                                            required property var modelData
                                            readonly property var window: stage.windowsByAddress[modelData.address]
                                            readonly property real gapInset: 2
                                            readonly property real tileLeft: modelData.at[0] - groupCard.modelData.left
                                            readonly property real tileTop: modelData.at[1] - groupCard.modelData.top
                                            readonly property real tileRight: tileLeft + modelData.size[0]
                                            readonly property real tileBottom: tileTop + modelData.size[1]
                                            readonly property real insetLeft: tileLeft > 0 ? gapInset : 0
                                            readonly property real insetTop: tileTop > 0 ? gapInset : 0
                                            x: tileLeft * groupScreen.horizontalScale + insetLeft
                                            y: tileTop * groupScreen.verticalScale + insetTop
                                            width: Math.max(0, modelData.size[0] * groupScreen.horizontalScale
                                                - insetLeft - (tileRight < groupCard.modelData.width ? gapInset : 0))
                                            height: Math.max(0, modelData.size[1] * groupScreen.verticalScale
                                                - insetTop - (tileBottom < groupCard.modelData.height ? gapInset : 0))
                                            color: groupSnapshot.hasContent ? "transparent" : "#25303d"
                                            clip: true

                                            SnapshotView {
                                                id: groupSnapshot
                                                anchors.fill: parent
                                                window: groupTile.window
                                                cropToFill: true
                                                previewVariant: "solo"
                                                captureRequested: false
                                            }
                                            Image {
                                                anchors.left: parent.left
                                                anchors.bottom: parent.bottom
                                                anchors.leftMargin: 7
                                                anchors.bottomMargin: 3
                                                width: Math.max(0, Math.min(parent.width - 10, parent.height - 6, 18))
                                                height: width
                                                source: stage.iconFor(groupTile.window?.appId ?? "application-x-executable")
                                            }
                                        }
                                    }
                                }
                            }

                            HoverHandler { id: groupHover }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: stage.run(["ui", "group", groupCard.modelData.id, String(stage.current)])
                            }
                            Rectangle {
                                x: 4
                                y: 2
                                width: 23
                                height: 23
                                radius: width / 2
                                visible: groupHover.hovered
                                color: removeGroup.containsMouse ? "#475469" : "#e2242c38"
                                Accessible.name: "Qrupu sil"
                                Text {
                                    anchors.centerIn: parent
                                    text: "×"
                                    color: "#ffffff"
                                    font.pixelSize: 17
                                }
                                MouseArea {
                                    id: removeGroup
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: stage.run(["ui", "remove-group", groupCard.modelData.id, String(stage.current)])
                                }
                            }
                        }
                    }
                    Repeater {
                        model: stage.lastView === "windows" ? stage.currentWindowAddresses : []
                        delegate: Item {
                            id: windowCard
                            readonly property bool stageClickable: true
                            required property string modelData
                            readonly property var window: stage.windowsByAddress[modelData]
                            readonly property real previewWidth: stage.previewWidth(width, stage.standardPreviewRatio)
                            readonly property real previewHeight: previewWidth / stage.standardPreviewRatio
                            width: cards.width
                            height: previewHeight + 16

                            Rectangle {
                                id: roundedMask
                                width: surface.width
                                height: surface.height
                                radius: surface.radius
                                antialiasing: true
                                visible: false
                                layer.enabled: true
                            }

                            PreviewFrame {
                                id: surface
                                railCenter: cards.height / 2
                                width: windowCard.previewWidth
                                height: windowCard.previewHeight

                                SnapshotView {
                                    id: capture
                                    anchors.fill: parent
                                    window: windowCard.window
                                    previewVariant: "solo"
                                    layer.enabled: hasContent
                                    layer.effect: MultiEffect {
                                        maskEnabled: true
                                        maskSource: roundedMask
                                        autoPaddingEnabled: false
                                    }
                                    captureRequested: stage.mode === "windows" && window != null && !window.hidden
                                }
                                Text {
                                    anchors.centerIn: parent
                                    width: parent.width - 14
                                    horizontalAlignment: Text.AlignHCenter
                                    color: "#e2eaf2"
                                    font.pixelSize: 11
                                    elide: Text.ElideRight
                                    visible: !capture.hasContent
                                    text: windowCard.window?.title ?? ""
                                }
                            }

                            Image {
                                x: 1
                                y: surface.y + surface.height - height + 6
                                width: 30
                                height: 30
                                source: stage.iconFor(windowCard.window?.appId ?? "application-x-executable")
                            }
                            Accessible.name: window?.title ?? ""
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: mouse => {
                                    if (windowCard.window)
                                        stage.select(windowCard.window, (mouse.modifiers & Qt.ControlModifier) !== 0);
                                }
                            }
                        }
                    }
                    Grid {
                        id: workspaceGrid
                        visible: stage.lastView === "workspaces"
                        width: cards.width
                        columns: stage.gridExpanded ? Math.max(1, Math.ceil(Math.sqrt(stage.workspaces.length))) : 1
                        spacing: 14
                        readonly property int workspaceRows: Math.max(1, Math.ceil(stage.workspaces.length / columns))
                        readonly property real cellWidth: (width - (columns - 1) * spacing) / columns
                        readonly property real cellHeight: stage.gridExpanded ? Math.max(90, (layout.height - 60 - (workspaceRows - 1) * spacing) / workspaceRows) : 124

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
                                                window: rectangle.modelData
                                                captureRequested: stage.mode === "workspaces"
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
                                                Accessible.name: (modelData.title ?? "") + " (gizli)"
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
                        visible: stage.mode === "windows" && fillPreviews.running
                        text: "Önizləmələr çəkilir…"
                        horizontalAlignment: Text.AlignHCenter
                        color: "#eef3fc"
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
