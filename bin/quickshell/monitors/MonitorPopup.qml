import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import "../"
import "../singletons"

Item {
    id: window
    focus: true

    readonly property var paths: Caching

    function s(val) { 
        return (typeof Scaler !== "undefined" && Scaler.s) ? Scaler.s(val) : val; 
    }

    // Custom File Logger
    function debugLog(msg) {
        let safeMsg = msg.replace(/'/g, "'\\''");
        let lDir = (paths && paths.cacheDir ? paths.cacheDir : "/tmp");
        Quickshell.execDetached(["sh", "-c", "echo '" + safeMsg + "' >> " + lDir + "/monitor_popup.log"]);
    }
    
    // -------------------------------------------------------------------------
    // COLORS (Dynamic Theme Backend Palette)
    // -------------------------------------------------------------------------
    readonly property color base: ThemeBackend.base
    readonly property color mantle: ThemeBackend.mantle
    readonly property color crust: ThemeBackend.crust
    readonly property color text: ThemeBackend.text
    readonly property color subtext0: ThemeBackend.subtext0
    readonly property color overlay0: ThemeBackend.overlay0
    readonly property color surface0: ThemeBackend.surface0
    readonly property color surface1: ThemeBackend.surface1
    readonly property color surface2: ThemeBackend.surface2
    
    readonly property color mauve: ThemeBackend.mauve
    readonly property color blue: ThemeBackend.blue
    readonly property color pink: ThemeBackend.pink
    readonly property color teal: ThemeBackend.teal
    readonly property color yellow: ThemeBackend.yellow
    readonly property color peach: ThemeBackend.peach
    readonly property color green: ThemeBackend.green
    readonly property color red: ThemeBackend.red
    readonly property color sapphire: ThemeBackend.sapphire

    // -------------------------------------------------------------------------
    // STATE & MATH
    // -------------------------------------------------------------------------
    property int activeEditIndex: 0
    property int activeFocusIndex: 0 // 0: Res, 1: Clock, 2: Frame, 3: Apply
    property real uiScale: 0.10 
    
    // Wayland Absolute Anchor tracking
    property int originalLayoutOriginX: 0
    property int originalLayoutOriginY: 0

    // Display Mode State: "extend" | "mirror" | "internal" | "external"
    property string currentDisplayMode: "extend"
    property string internalOutputName: "eDP-1"
    property string externalOutputName: "HDMI-A-1"

    function setDisplayMode(modeId) {
        window.currentDisplayMode = modeId;
        window.debugLog("Setting display mode to: " + modeId);
        let scriptPath = (paths && paths.qsDir ? paths.qsDir : "/home/khxnh/.config/niri/bin/quickshell") + "/scripts/display_mode.py";
        Quickshell.execDetached(["python3", scriptPath, "set", modeId]);
        modeRefreshTimer.restart();
    }

    Timer {
        id: modeRefreshTimer
        interval: 800
        repeat: false
        onTriggered: {
            displayPoller.running = true;
            displayModeChecker.running = true;
        }
    }

    // Display mode derived in-process from `niri msg --json outputs` instead of
    // spawning `python3 display_mode.py status` (~36 ms of interpreter start, four
    // subprocesses inside on every popup open). Only the *query* is replaced;
    // applying a mode still goes through display_mode.py, which rewrites config.kdl.
    function deriveDisplayMode(outputs) {
        let names = outputs ? Object.keys(outputs) : [];
        let internal = "";
        let external = "";
        for (let i = 0; i < names.length; i++) {
            let n = names[i];
            if (/^(eDP|LVDS|DSI)/i.test(n)) { if (!internal) internal = n; }
            else if (!external) external = n;
        }
        if (!internal && names.length > 0) internal = names[0];
        if (!external && names.length > 1) {
            for (let i = 0; i < names.length; i++) {
                if (names[i] !== internal) { external = names[i]; break; }
            }
        }
        let intOn = internal && outputs[internal] && outputs[internal].logical !== null
                    && outputs[internal].logical !== undefined;
        let extOn = external && outputs[external] && outputs[external].logical !== null
                    && outputs[external].logical !== undefined;
        let mode = "extend";
        if (intOn && !extOn) mode = "internal";
        else if (extOn && !intOn) mode = "external";
        return { mode: mode, internal: internal, external: external };
    }

    Process {
        id: displayModeChecker
        command: ["niri", "msg", "--json", "outputs"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    let derived = window.deriveDisplayMode(JSON.parse(this.text.trim()));
                    if (derived.mode) window.currentDisplayMode = derived.mode;
                    if (derived.internal) window.internalOutputName = derived.internal;
                    window.externalOutputName = derived.external;
                } catch(e) {
                    console.log("[MonitorPopup] Error deriving display mode: " + e);
                }
            }
        }
    }

    ListModel {
        id: monitorsModel
    }
    
    property var resList: [
        {w: 3840, h: 2160, l: "4K",   accent: window.pink}, 
        {w: 2560, h: 1440, l: "QHD",  accent: window.mauve},
        {w: 1920, h: 1080, l: "FHD",  accent: window.blue},
        {w: 1600, h: 900,  l: "HD+",  accent: window.teal}, 
        {w: 1366, h: 768,  l: "WXGA", accent: window.yellow}, 
        {w: 1280, h: 720,  l: "HD",   accent: window.peach}, 
        {w: 1024, h: 768,  l: "XGA",  accent: window.green}, 
        {w: 800,  h: 600,  l: "SVGA", accent: window.red} 
    ]

    property color selectedResAccent: window.mauve
    property color selectedRateAccent: window.blue

    readonly property var activeMon: (monitorsModel.count > 0 && window.activeEditIndex >= 0 && window.activeEditIndex < monitorsModel.count) ? monitorsModel.get(window.activeEditIndex) : null

    property int currentTransform: activeMon ? activeMon.transform : 0
    property bool currentIsPortrait: currentTransform === 1 || currentTransform === 3

    property real currentSimW: {
        if (!activeMon) return 1920;
        return currentIsPortrait ? activeMon.resH : activeMon.resW;
    }
    property real currentSimH: {
        if (!activeMon) return 1080;
        return currentIsPortrait ? activeMon.resW : activeMon.resH;
    }

    function updateActiveAccents() {
        if (!activeMon) return;
        for (let i = 0; i < window.resList.length; i++) {
            if (window.resList[i].w === activeMon.resW && window.resList[i].h === activeMon.resH) {
                window.selectedResAccent = window.resList[i].accent;
                break;
            }
        }
        let currentVal = parseInt(activeMon.rate) || 60;
        let closestIdx = 2;
        let minDiff = 9999;
        for (let i = 0; i < sliderContainer.rates.length; i++) {
            let diff = Math.abs(sliderContainer.rates[i] - currentVal);
            if (diff < minDiff) {
                minDiff = diff;
                closestIdx = i;
            }
        }
        window.selectedRateAccent = sliderContainer.rateColors[closestIdx];
    }

    onVisibleChanged: {
        if (visible) {
            displayPoller.running = true;
            displayModeChecker.running = true;
        }
    }

    Connections {
        target: Quickshell
        function onScreensChanged() {
            displayPoller.running = true;
            displayModeChecker.running = true;
        }
    }

    property real globalOrbitAngle: 0
    NumberAnimation on globalOrbitAngle {
        from: 0
        to: Math.PI * 2
        duration: 90000
        loops: Animation.Infinite
        running: true
    }
    
    // -------------------------------------------------------------------------
    // KEYBOARD NAVIGATION LOGIC
    // -------------------------------------------------------------------------
    Keys.onPressed: (event) => {
        if (event.key === Qt.Key_Tab) {
            if (event.modifiers & Qt.ControlModifier) {
                if (monitorsModel.count > 1) {
                    window.activeEditIndex = (window.activeEditIndex + 1) % monitorsModel.count;
                }
            } else {
                window.activeFocusIndex = (window.activeFocusIndex + 1) % 4;
            }
            event.accepted = true;
        } else if (event.key === Qt.Key_Backtab) {
            if (event.modifiers & Qt.ControlModifier) {
                if (monitorsModel.count > 1) {
                    window.activeEditIndex = (window.activeEditIndex - 1 + monitorsModel.count) % monitorsModel.count;
                }
            } else {
                window.activeFocusIndex = (window.activeFocusIndex - 1 + 4) % 4;
            }
            event.accepted = true;
        } else if (event.key === Qt.Key_Left) {
            handleArrowKey("Left"); event.accepted = true;
        } else if (event.key === Qt.Key_Right) {
            handleArrowKey("Right"); event.accepted = true;
        } else if (event.key === Qt.Key_Up) {
            handleArrowKey("Up"); event.accepted = true;
        } else if (event.key === Qt.Key_Down) {
            handleArrowKey("Down"); event.accepted = true;
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            if (activeFocusIndex === 3) {
                window.applyPressed = true;
                window.triggerApply();
            }
            event.accepted = true;
        }
    }
    
    Keys.onReleased: (event) => {
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            window.applyPressed = false;
        }
    }

    function handleArrowKey(dir) {
        if (monitorsModel.count === 0) return;
        
        if (activeFocusIndex === 0) {
            let activeMon = monitorsModel.get(window.activeEditIndex);
            let idx = 2; // Default FHD
            for (let i = 0; i < window.resList.length; i++) {
                if (window.resList[i].w === activeMon.resW && window.resList[i].h === activeMon.resH) {
                    idx = i; break;
                }
            }
            
            if (dir === "Left" && idx % 2 !== 0) idx--;
            else if (dir === "Right" && idx % 2 === 0 && idx < 7) idx++;
            else if (dir === "Up" && idx >= 2) idx -= 2;
            else if (dir === "Down" && idx <= 5) idx += 2;

            window.selectedResAccent = window.resList[idx].accent;
            monitorsModel.setProperty(window.activeEditIndex, "resW", window.resList[idx].w);
            monitorsModel.setProperty(window.activeEditIndex, "resH", window.resList[idx].h);
            delayedLayoutUpdate.restart();
            
        } else if (activeFocusIndex === 1) {
            let t = monitorsModel.get(window.activeEditIndex).transform;
            if (dir === "Up") t = 0;
            else if (dir === "Right") t = 1;
            else if (dir === "Down") t = 2;
            else if (dir === "Left") t = 3;
            monitorsModel.setProperty(window.activeEditIndex, "transform", t);
            delayedLayoutUpdate.restart();
            
        } else if (activeFocusIndex === 2) {
            let cIdx = sliderContainer.currentIndex;
            if (dir === "Left" && cIdx > 0) cIdx--;
            else if (dir === "Right" && cIdx < sliderContainer.rates.length - 1) cIdx++;
            sliderContainer.updateSelectionVisual(cIdx);
        }
    }

    // -------------------------------------------------------------------------
    // FLUID STARTUP ANIMATIONS 
    // -------------------------------------------------------------------------
    property real introProgress: 0.0
    property real monitorScale: 0.85
    property real uiYOffset: window.s(25)
    property real screenLight: 0.0

    Component.onCompleted: startupAnim.start()

    ParallelAnimation {
        id: startupAnim
        NumberAnimation { target: window; property: "introProgress"; from: 0.0; to: 1.0; duration: 900; easing.type: Easing.OutQuint }
        NumberAnimation { target: window; property: "monitorScale"; from: 0.85; to: 1.0; duration: 1200; easing.type: Easing.OutQuint }
        NumberAnimation { target: window; property: "uiYOffset"; from: window.s(25); to: 0; duration: 1800; easing.type: Easing.OutQuint }
        NumberAnimation { target: window; property: "screenLight"; from: 0.0; to: 1.0; duration: 1500; easing.type: Easing.InOutQuad }
    }
    property bool applyHovered: false
    property bool applyPressed: false

    onActiveEditIndexChanged: {
        updateActiveAccents();
        menuTransitionAnim.restart();
    }

    // -------------------------------------------------------------------------
    // MATHEMATICAL PERIMETER GLUE (Virtual Coordinates - Do not scale)
    // -------------------------------------------------------------------------
    function isOverlapping(ax, ay, aw, ah, bx, by, bw, bh) {
        return ax < bx + bw && ax + aw > bx && ay < by + bh && ay + ah > by;
    }

    function isOverlappingAny(x, y, w, h, skipIdx) {
        for (let i = 0; i < monitorsModel.count; i++) {
            if (i === skipIdx) continue;
            let m = monitorsModel.get(i);
            let isP = m.transform === 1 || m.transform === 3;
            let mW = ((isP ? m.resH : m.resW) / m.sysScale) * window.uiScale;
            let mH = ((isP ? m.resW : m.resH) / m.sysScale) * window.uiScale;
            if (isOverlapping(x, y, w, h, m.uiX, m.uiY, mW, mH)) return true;
        }
        return false;
    }

    function getPerimeterSnap(pX, pY, sX, sY, sW, sH, mW, mH, snapT) {
        let edges = [
            { x1: sX - mW, x2: sX + sW, y1: sY - mH, y2: sY - mH }, // Top Edge
            { x1: sX - mW, x2: sX + sW, y1: sY + sH, y2: sY + sH }, // Bottom Edge
            { x1: sX - mW, x2: sX - mW, y1: sY - mH, y2: sY + sH }, // Left Edge
            { x1: sX + sW, x2: sX + sW, y1: sY - mH, y2: sY + sH }  // Right Edge
        ];

        let bestX = pX;
        let bestY = pY;
        let minDist = 999999;

        for (let i = 0; i < 4; i++) {
            let e = edges[i];
            
            let cx = Math.max(e.x1, Math.min(pX, e.x2));
            let cy = Math.max(e.y1, Math.min(pY, e.y2));

            if (Math.abs(cx - sX) < snapT) cx = sX;
            if (Math.abs(cx - (sX + sW - mW)) < snapT) cx = sX + sW - mW;
            if (Math.abs(cx - (sX + sW/2 - mW/2)) < snapT) cx = sX + sW/2 - mW/2;
            
            if (Math.abs(cy - sY) < snapT) cy = sY;
            if (Math.abs(cy - (sY + sH - mH)) < snapT) cy = sY + sH - mH;
            if (Math.abs(cy - (sY + sH/2 - mH/2)) < snapT) cy = sY + sH/2 - mH/2;

            let dist = Math.hypot(pX - cx, pY - cy);
            if (dist < minDist) {
                minDist = dist;
                bestX = cx;
                bestY = cy;
            }
        }
        return { x: bestX, y: bestY };
    }

    function forceLayoutUpdate() {
        if (monitorsModel.count < 2) return;
        
        let mIdx = window.activeEditIndex;
        let mModel = monitorsModel.get(mIdx);
        let isP = mModel.transform === 1 || mModel.transform === 3;
        let mW = ((isP ? mModel.resH : mModel.resW) / mModel.sysScale) * window.uiScale;
        let mH = ((isP ? mModel.resW : mModel.resH) / mModel.sysScale) * window.uiScale;

        let bestX = mModel.uiX;
        let bestY = mModel.uiY;
        let bestDist = 999999;

        for (let i = 0; i < monitorsModel.count; i++) {
            if (i === mIdx) continue;
            let sModel = monitorsModel.get(i);
            let sIsP = sModel.transform === 1 || sModel.transform === 3;
            let sW = ((sIsP ? sModel.resH : sModel.resW) / sModel.sysScale) * window.uiScale;
            let sH = ((sIsP ? sModel.resW : sModel.resH) / sModel.sysScale) * window.uiScale;
            
            let snapped = window.getPerimeterSnap(
                mModel.uiX, mModel.uiY,
                sModel.uiX, sModel.uiY,
                sW, sH, mW, mH, window.s(20)
            );
            
            let dist = Math.hypot(snapped.x - mModel.uiX, snapped.y - mModel.uiY);
            if (dist < bestDist) {
                bestDist = dist;
                bestX = snapped.x;
                bestY = snapped.y;
            }
        }

        monitorsModel.setProperty(mIdx, "uiX", bestX);
        monitorsModel.setProperty(mIdx, "uiY", bestY);
    }

    Timer {
        id: delayedLayoutUpdate
        interval: 10
        running: false
        repeat: false
        onTriggered: window.forceLayoutUpdate()
    }

    // -------------------------------------------------------------------------
    // NATIVE SYSTEM PROCESSES 
    // -------------------------------------------------------------------------

    // Helper: convert niri transform string to int (0=Normal, 1=90, 2=180, 3=270)
    function niriTransformToInt(tfStr) {
        if (!tfStr || tfStr === "Normal") return 0;
        if (tfStr === "_90" || tfStr === "90") return 1;
        if (tfStr === "_180" || tfStr === "180") return 2;
        if (tfStr === "_270" || tfStr === "270") return 3;
        // Flipped variants — map to closest rotation
        if (tfStr === "Flipped") return 0;
        if (tfStr === "Flipped90") return 1;
        if (tfStr === "Flipped180") return 2;
        if (tfStr === "Flipped270") return 3;
        return 0;
    }

    // Helper: convert int transform back to niri string
    function intToNiriTransform(tf) {
        if (tf === 1) return "_90";
        if (tf === 2) return "_180";
        if (tf === 3) return "_270";
        return "Normal";
    }

    Process {
        id: displayPoller
        // niri msg --json outputs returns an object keyed by output name
        command: ["niri", "msg", "--json", "outputs"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    let raw = JSON.parse(this.text.trim());
                    console.log("[MonitorPopup] Received niri outputs data");
                    monitorsModel.clear();

                    // Convert from object to array
                    let data = Object.values(raw);

                    let minX = 999999, minY = 999999;
                    for (let i = 0; i < data.length; i++) {
                        let lx = data[i].logical ? data[i].logical.x : 0;
                        let ly = data[i].logical ? data[i].logical.y : 0;
                        if (lx < minX) minX = lx;
                        if (ly < minY) minY = ly;
                    }

                    window.originalLayoutOriginX = minX !== 999999 ? minX : 0;
                    window.originalLayoutOriginY = minY !== 999999 ? minY : 0;

                    for (let i = 0; i < data.length; i++) {
                        let out = data[i];

                        // Get current mode from modes array
                        let modeIdx = (out.current_mode !== null && out.current_mode !== undefined) ? out.current_mode : 0;
                        let mode = (out.modes && out.modes[modeIdx]) ? out.modes[modeIdx] : {width: 1920, height: 1080, refresh_rate: 60000};

                        let resW = mode.width;
                        let resH = mode.height;
                        // niri refresh_rate is in mHz (millihertz), divide by 1000 for Hz
                        let rateHz = Math.round(mode.refresh_rate / 1000);

                        let scl = (out.logical && out.logical.scale !== undefined) ? out.logical.scale : 1.0;
                        let tfStr = (out.logical && out.logical.transform) ? out.logical.transform : "Normal";
                        let tf = window.niriTransformToInt(tfStr);

                        let lx = out.logical ? out.logical.x : 0;
                        let ly = out.logical ? out.logical.y : 0;
                        let normalizedX = (lx - minX) * window.uiScale;
                        let normalizedY = (ly - minY) * window.uiScale;

                        // Store all available modes for this output
                        let availModes = out.modes || [];

                        console.log("[MonitorPopup] Output: " + out.name + " " + resW + "x" + resH + "@" + rateHz + "Hz transform=" + tfStr);

                        monitorsModel.append({
                            name: out.name,
                            resW: resW,
                            resH: resH,
                            sysScale: scl,
                            rate: rateHz.toString(),
                            uiX: normalizedX,
                            uiY: normalizedY,
                            transform: tf,
                            enabled: (out.logical !== null && out.logical !== undefined)
                        });
                    }

                    if (window.activeEditIndex >= monitorsModel.count) {
                        window.activeEditIndex = 0;
                    }
                    window.updateActiveAccents();
                    window.forceLayoutUpdate();
                } catch(e) {
                    console.log("[MonitorPopup] Parsing error: " + e);
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // SYSTEM APPLY FUNCTION (Niri)
    // -------------------------------------------------------------------------
    // Build a niri config.kdl output block for a single monitor
    function buildNiriOutputBlock(opts) {
        // opts: { name, resW, resH, rate, x, y, scale, transform }
        let tfStr = window.intToNiriTransform(opts.transform);
        let block = 'output "' + opts.name + '" {\n';
        block += '    mode "' + opts.resW + 'x' + opts.resH + '@' + opts.rate + '"\n';
        block += '    position x=' + opts.x + ' y=' + opts.y + '\n';
        block += '    scale ' + opts.scale.toFixed(2) + '\n';
        if (tfStr !== "Normal") {
            block += '    transform "' + tfStr + '"\n';
        }
        block += '}';
        return block;
    }

    // Escape string for use inside a bash heredoc / sed expression
    function escapeSed(s) {
        return s.replace(/\\/g, '\\\\').replace(/\//g, '\\/').replace(/&/g, '\\&').replace(/\n/g, '\\n');
    }

    function triggerApply() {
        flashRect.opacity = 0.8;
        applyFlashAnim.start();

        if (monitorsModel.count === 0) return;

        window.debugLog("================= NEW APPLY RUN (niri) =================");

        // Collect all monitors and snap positions
        let rects = [];
        let finalMinX = 999999;
        let finalMinY = 999999;

        for (let i = 0; i < monitorsModel.count; i++) {
            let m = monitorsModel.get(i);
            let isP = m.transform === 1 || m.transform === 3;
            // niri uses logical px (scale-independent) for positions
            let physW = Math.round((isP ? m.resH : m.resW) / m.sysScale);
            let physH = Math.round((isP ? m.resW : m.resH) / m.sysScale);
            let rawX = m.uiX / window.uiScale;
            let rawY = m.uiY / window.uiScale;
            rects.push({
                x: rawX, y: rawY, w: physW, h: physH,
                resW: m.resW, resH: m.resH, name: m.name,
                rate: m.rate, sysScale: m.sysScale, transform: m.transform
            });
        }

        // Snap multi-monitor positions
        function getTightSnap(pX, pY, sX, sY, sW, sH, mW, mH, t) {
            let cx = pX; let cy = pY;
            if (Math.abs(cx - (sX - mW)) < t) cx = sX - mW;
            else if (Math.abs(cx - (sX + sW)) < t) cx = sX + sW;
            else if (Math.abs(cx - sX) < t) cx = sX;
            else if (Math.abs(cx - (sX + sW - mW)) < t) cx = sX + sW - mW;
            else if (Math.abs(cx - (sX + sW/2 - mW/2)) < t) cx = sX + sW/2 - mW/2;
            if (Math.abs(cy - (sY - mH)) < t) cy = sY - mH;
            else if (Math.abs(cy - (sY + sH)) < t) cy = sY + sH;
            else if (Math.abs(cy - sY) < t) cy = sY;
            else if (Math.abs(cy - (sY + sH - mH)) < t) cy = sY + sH - mH;
            else if (Math.abs(cy - (sY + sH/2 - mH/2)) < t) cy = sY + sH/2 - mH/2;
            return {x: cx, y: cy};
        }

        for (let i = 1; i < rects.length; i++) {
            let bestX = rects[i].x, bestY = rects[i].y, bestDist = 999999;
            for (let j = 0; j < i; j++) {
                let r0 = rects[j];
                let snapped = getTightSnap(rects[i].x, rects[i].y, r0.x, r0.y, r0.w, r0.h, rects[i].w, rects[i].h, 25);
                let dist = Math.hypot(rects[i].x - snapped.x, rects[i].y - snapped.y);
                if (dist < bestDist) { bestDist = dist; bestX = Math.round(snapped.x); bestY = Math.round(snapped.y); }
            }
            rects[i].x = bestX; rects[i].y = bestY;
        }

        for (let i = 0; i < rects.length; i++) {
            if (rects[i].x < finalMinX) finalMinX = rects[i].x;
            if (rects[i].y < finalMinY) finalMinY = rects[i].y;
        }
        if (finalMinX === 999999) finalMinX = 0;
        if (finalMinY === 999999) finalMinY = 0;

        // Build niri config.kdl output blocks
        let outputBlocks = [];
        let summaryString = "";
        for (let i = 0; i < rects.length; i++) {
            let r = rects[i];
            r.x = Math.round(r.x - finalMinX);
            r.y = Math.round(r.y - finalMinY);
            outputBlocks.push(buildNiriOutputBlock({
                name: r.name,
                resW: r.resW,
                resH: r.resH,
                rate: r.rate,
                x: r.x,
                y: r.y,
                scale: r.sysScale,
                transform: r.transform
            }));
            summaryString += r.name + " ";
            window.debugLog("Output block:\n" + outputBlocks[outputBlocks.length - 1]);
        }

        if (window.currentDisplayMode !== "extend") {
            window.setDisplayMode(window.currentDisplayMode);
            return;
        }

        // Apply: backup config, strip old output blocks with perl, append new ones, reload niri
        let applyLines = [];
        applyLines.push("killall -9 wl-mirror 2>/dev/null || true");
        applyLines.push("QS_RUN=\"${XDG_RUNTIME_DIR:-/tmp}/quickshell\"; LUC_RUN=\"${XDG_RUNTIME_DIR:-/tmp}/lucretia\"; mkdir -p \"$QS_RUN\" \"$LUC_RUN\"; echo '' > \"$QS_RUN/mirror_target\" 2>/dev/null || true; echo '' > \"$LUC_RUN/mirror_target\" 2>/dev/null || true");
        applyLines.push("CONFIG=~/.config/niri/config.kdl");
        applyLines.push("cp \"$CONFIG\" \"${CONFIG}.bak\"");
        // Remove all existing output "..." { ... } blocks (single-level nesting)
        applyLines.push("perl -i -0pe 's/\\noutput \"[^\"]+\"[^}]*\\}//g' \"$CONFIG\"");

        for (let i = 0; i < outputBlocks.length; i++) {
            let block = outputBlocks[i];
            applyLines.push("printf '\\n%s\\n' '" + block.replace(/'/g, "'\\''") + "' >> \"$CONFIG\"");
        }

        applyLines.push("[ -f /home/khxnh/orca/workspaces/niri/nuckelavee/config.kdl ] && cp \"$CONFIG\" /home/khxnh/orca/workspaces/niri/nuckelavee/config.kdl 2>/dev/null || true");
        applyLines.push("niri msg action load-config-file");

        let fullCmd = applyLines.join(" && ");
        Quickshell.execDetached(["sh", "-c", fullCmd]);
        Quickshell.execDetached(["notify-send", "Display Update", "Applied & Saved: " + summaryString.trim()]);

        window.debugLog("Executed niri apply for: " + summaryString);
    }


    // -------------------------------------------------------------------------
    // UI LAYOUT
    // -------------------------------------------------------------------------
    Item {
        anchors.fill: parent
        scale: 0.95 + (0.05 * window.introProgress)
        opacity: window.introProgress

        Rectangle {
            anchors.fill: parent
            radius: window.s(30)
            color: window.base
            border.color: window.surface0
            border.width: 1
            clip: true

            Rectangle {
                width: parent.width * 0.8
                height: width
                radius: width / 2
                x: (parent.width / 2 - width / 2) + Math.cos(window.globalOrbitAngle * 2) * window.s(150)
                y: (parent.height / 2 - height / 2) + Math.sin(window.globalOrbitAngle * 2) * window.s(100)
                opacity: 0.04
                color: window.selectedResAccent
                Behavior on color { ColorAnimation { duration: 1000 } }
            }
            Rectangle {
                width: parent.width * 0.9
                height: width
                radius: width / 2
                x: (parent.width / 2 - width / 2) + Math.sin(window.globalOrbitAngle * 1.5) * window.s(-150)
                y: (parent.height / 2 - height / 2) + Math.cos(window.globalOrbitAngle * 1.5) * window.s(-100)
                opacity: 0.04
                color: window.selectedRateAccent
                Behavior on color { ColorAnimation { duration: 1000 } }
            }

            // ==========================================
            // LEFT SIDE VISUAL AREA
            // ==========================================
            Item {
                id: leftVisualArea
                width: window.s(410)
                height: window.s(360)
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: window.s(25)

                // --------------------------------------------------
                // MODE 1: SINGLE MONITOR
                // --------------------------------------------------
                Item {
                    anchors.fill: parent
                    visible: monitorsModel.count === 1

                    Item {
                        id: singleMonitorZoom
                        anchors.centerIn: parent
                        width: window.s(410)
                        height: window.s(340)
                        
                        property real baseScale: Math.min(1.0, Math.min(2200 / window.currentSimW, 1400 / Math.max(1, window.currentSimH)))
                        scale: baseScale * window.monitorScale
                        opacity: window.introProgress
                        Behavior on baseScale { NumberAnimation { duration: 600; easing.type: Easing.OutQuint } }

                        Rectangle {
                            id: deskSurface
                            width: window.s(1000)
                            height: window.s(14)
                            radius: window.s(6)
                            anchors.top: standBase.bottom
                            anchors.horizontalCenter: parent.horizontalCenter
                            color: window.mantle
                            border.color: window.surface0
                            border.width: 1

                            Rectangle { 
                                width: window.s(24)
                                height: window.s(350)
                                radius: window.s(4)
                                color: window.crust
                                anchors.top: parent.bottom
                                anchors.topMargin: window.s(-5)
                                anchors.left: parent.left
                                anchors.leftMargin: window.s(100)
                                z: -1 
                            }
                            Rectangle { 
                                width: window.s(24)
                                height: window.s(350)
                                radius: window.s(4)
                                color: window.crust
                                anchors.top: parent.bottom
                                anchors.topMargin: window.s(-5)
                                anchors.right: parent.right
                                anchors.rightMargin: window.s(100)
                                z: -1 
                            }
                        }

                        Rectangle {
                            id: standBase
                            width: window.s(130)
                            height: window.s(8)
                            radius: window.s(4)
                            anchors.bottom: parent.bottom
                            anchors.bottomMargin: window.s(20)
                            anchors.horizontalCenter: parent.horizontalCenter
                            color: window.surface1
                        }
                        
                        Rectangle {
                            id: standNeck
                            width: window.s(34)
                            height: window.s(70)
                            anchors.bottom: standBase.top
                            anchors.horizontalCenter: parent.horizontalCenter
                            color: window.surface0
                            Rectangle { 
                                width: window.s(10)
                                height: window.s(30)
                                radius: window.s(5)
                                anchors.centerIn: parent
                                color: window.base 
                            }
                        }

                        Rectangle {
                            id: screenBezel
                            
                            // Perfect aspect ratio AND scales up physically on the desk at higher resolutions
                            width: window.s(320) * (window.currentSimW / 1920.0)
                            height: window.s(320) * (window.currentSimH / 1920.0)

                            anchors.bottom: standNeck.top
                            anchors.bottomMargin: window.s(-10)
                            anchors.horizontalCenter: parent.horizontalCenter
                            radius: window.s(12)
                            color: window.crust
                            border.color: window.surface2
                            border.width: window.s(2)
                            
                            Behavior on width { NumberAnimation { duration: 600; easing.type: Easing.OutQuint } }
                            Behavior on height { NumberAnimation { duration: 600; easing.type: Easing.OutQuint } }

                            Rectangle {
                                anchors.fill: parent
                                anchors.margins: window.s(10)
                                radius: window.s(6)
                                color: window.surface0
                                clip: true

                                Rectangle {
                                    anchors.fill: parent
                                    color: "transparent"
                                    opacity: window.screenLight
                                    
                                    gradient: Gradient {
                                        orientation: Gradient.Vertical
                                        GradientStop { 
                                            position: 0.0
                                            color: Qt.tint(window.surface0, Qt.alpha(window.selectedResAccent, 0.15))
                                            Behavior on color { ColorAnimation { duration: 400 } } 
                                        }
                                        GradientStop { 
                                            position: 1.0
                                            color: Qt.tint(window.surface0, Qt.alpha(window.selectedRateAccent, 0.1))
                                            Behavior on color { ColorAnimation { duration: 400 } } 
                                        }
                                    }
                                    
                                    Grid { 
                                        anchors.centerIn: parent
                                        rows: 10
                                        columns: 15
                                        spacing: window.s(20)
                                        Repeater { 
                                            model: 150
                                            Rectangle { width: window.s(2); height: window.s(2); radius: window.s(1); color: Qt.alpha(window.text, 0.1) } 
                                        } 
                                    }
                                }

                                Item {
                                    anchors.centerIn: parent
                                    width: window.s(160)
                                    height: window.s(100)
                                    
                                    // 1. Counteract the environmental zoom factor
                                    property real counterScale: 1.0 / singleMonitorZoom.scale
                                    
                                    // 2. Compute a safe physical boundary based on current visual rotation
                                    // If rotated (portrait), we compare the wrapper's height to the screen's width, etc.
                                    property real maxPhysicalScale: window.currentIsPortrait 
                                        ? Math.min((parent.width * 0.9) / height, (parent.height * 0.9) / width)
                                        : Math.min((parent.width * 0.9) / width, (parent.height * 0.9) / height)
                                    
                                    scale: Math.min(counterScale, maxPhysicalScale)
                                    
                                    ColumnLayout {
                                        anchors.centerIn: parent
                                        spacing: window.s(4)

                                        // Restored Rotation: Acts as a pointer to the monitor's physical bottom
                                        rotation: window.currentTransform * 90
                                        Behavior on rotation { NumberAnimation { duration: 400; easing.type: Easing.OutQuint } }

                                        Text { 
                                            Layout.alignment: Qt.AlignHCenter
                                            font.family: "Iosevka Nerd Font"
                                            font.pixelSize: window.s(38)
                                            color: window.selectedResAccent
                                            text: "󰍹"
                                            Behavior on color { ColorAnimation { duration: 400 } } 
                                        }
                                        Text {
                                            Layout.alignment: Qt.AlignHCenter
                                            font.family: "JetBrains Mono"
                                            font.weight: Font.Bold
                                            font.pixelSize: window.s(16)
                                            color: window.text
                                            text: monitorsModel.count > 0 ? monitorsModel.get(0).name : (typeof I18n !== "undefined" ? I18n.t("monitors.unknown") : "Unknown")
                                        }
                                        Text { 
                                            Layout.alignment: Qt.AlignHCenter
                                            font.family: "JetBrains Mono"
                                            font.pixelSize: window.s(12)
                                            color: window.subtext0
                                            text: window.currentSimW + "x" + window.currentSimH + " @ " + (monitorsModel.count > 0 ? monitorsModel.get(0).rate : "60") + "Hz" 
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // --------------------------------------------------
                // MODE 2: MULTI-MONITOR (3+ Supported)
                // --------------------------------------------------
                Item {
                    anchors.fill: parent
                    visible: monitorsModel.count > 1

                    Item {
                        id: multiMonitorView
                        width: window.s(410)
                        height: window.s(340)
                        anchors.centerIn: parent
                        clip: true

                        // Display Mode Status Banner
                        Rectangle {
                            anchors.top: parent.top
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.topMargin: window.s(8)
                            height: window.s(24)
                            width: modeBannerRow.implicitWidth + window.s(20)
                            radius: window.s(12)
                            color: Qt.alpha(window.crust, 0.85)
                            border.color: {
                                if (window.currentDisplayMode === "mirror") return window.mauve;
                                if (window.currentDisplayMode === "internal") return window.teal;
                                if (window.currentDisplayMode === "external") return window.peach;
                                return window.surface1;
                            }
                            border.width: 1
                            z: 30

                            RowLayout {
                                id: modeBannerRow
                                anchors.centerIn: parent
                                spacing: window.s(6)

                                Text {
                                    font.family: "Iosevka Nerd Font"
                                    font.pixelSize: window.s(12)
                                    color: {
                                        if (window.currentDisplayMode === "mirror") return window.mauve;
                                        if (window.currentDisplayMode === "internal") return window.teal;
                                        if (window.currentDisplayMode === "external") return window.peach;
                                        return window.blue;
                                    }
                                    text: {
                                        if (window.currentDisplayMode === "mirror") return "󰍹";
                                        if (window.currentDisplayMode === "internal") return "󰌢";
                                        if (window.currentDisplayMode === "external") return "󰵟";
                                        return "󰍺";
                                    }
                                }

                                Text {
                                    font.family: "JetBrains Mono"
                                    font.pixelSize: window.s(10)
                                    font.weight: Font.Bold
                                    color: window.text
                                    text: {
                                        if (window.currentDisplayMode === "mirror") {
                                            return typeof I18n !== "undefined"
                                                ? I18n.t("monitors.info.mirror", { from: window.internalOutputName, to: window.externalOutputName })
                                                : ("Mirror (" + window.internalOutputName + " ➔ " + window.externalOutputName + ")");
                                        }
                                        if (window.currentDisplayMode === "internal") {
                                            return typeof I18n !== "undefined"
                                                ? I18n.t("monitors.info.internal", { external: window.externalOutputName })
                                                : ("PC Only (" + window.externalOutputName + " Off)");
                                        }
                                        if (window.currentDisplayMode === "external") {
                                            return typeof I18n !== "undefined"
                                                ? I18n.t("monitors.info.external", { internal: window.internalOutputName })
                                                : ("Second Only (" + window.internalOutputName + " Off)");
                                        }
                                        return typeof I18n !== "undefined" ? I18n.t("monitors.info.extend") : "Extend Mode";
                                    }
                                }
                            }
                        }

                        Grid {
                            anchors.centerIn: parent
                            rows: 25
                            columns: 34
                            spacing: window.s(18)
                            Repeater { 
                                model: 850
                                Rectangle { width: window.s(2); height: window.s(2); radius: window.s(1); color: Qt.alpha(window.text, 0.1) } 
                            }
                        }

                        property real targetScale: {
                            if (monitorsModel.count < 2) return 1.0;
                            let minX = 999999, minY = 999999, maxX = -999999, maxY = -999999;
                            
                            for (let i = 0; i < monitorsModel.count; i++) {
                                let m = monitorsModel.get(i);
                                let isP = m.transform === 1 || m.transform === 3;
                                let w = ((isP ? m.resH : m.resW) / m.sysScale) * window.uiScale;
                                let h = ((isP ? m.resW : m.resH) / m.sysScale) * window.uiScale;
                                
                                minX = Math.min(minX, m.uiX);
                                minY = Math.min(minY, m.uiY);
                                maxX = Math.max(maxX, m.uiX + w);
                                maxY = Math.max(maxY, m.uiY + h);
                            }
                            
                            let requiredW = (maxX - minX) + window.s(80);
                            let requiredH = (maxY - minY) + window.s(80);

                            let sScale = (typeof Scaler !== "undefined" && Scaler.baseScale) ? Scaler.baseScale : 1.0;
                            return Math.min(1.8 * sScale, Math.min(window.s(370) / requiredW, window.s(290) / requiredH));
                        }

                        property real offsetX: {
                            if (monitorsModel.count < 2) return 0;
                            let minX = 999999, maxX = -999999;
                            
                            for (let i = 0; i < monitorsModel.count; i++) {
                                let m = monitorsModel.get(i);
                                let isP = m.transform === 1 || m.transform === 3;
                                let w = ((isP ? m.resH : m.resW) / m.sysScale) * window.uiScale;
                                
                                minX = Math.min(minX, m.uiX);
                                maxX = Math.max(maxX, m.uiX + w);
                            }
                            
                            let centerX = minX + (maxX - minX) / 2;
                            return window.s(190) - (centerX * targetScale);
                        }

                        property real offsetY: {
                            if (monitorsModel.count < 2) return 0;
                            let minY = 999999, maxY = -999999;
                            
                            for (let i = 0; i < monitorsModel.count; i++) {
                                let m = monitorsModel.get(i);
                                let isP = m.transform === 1 || m.transform === 3;
                                let h = ((isP ? m.resW : m.resH) / m.sysScale) * window.uiScale;
                                
                                minY = Math.min(minY, m.uiY);
                                maxY = Math.max(maxY, m.uiY + h);
                            }
                            
                            let centerY = minY + (maxY - minY) / 2;
                            return window.s(140) - (centerY * targetScale);
                        }

                        Item {
                            id: transformNode
                            x: multiMonitorView.offsetX
                            y: multiMonitorView.offsetY
                            scale: multiMonitorView.targetScale
                            transformOrigin: Item.TopLeft

                            Behavior on x { NumberAnimation { duration: 400; easing.type: Easing.OutQuint } }
                            Behavior on y { NumberAnimation { duration: 400; easing.type: Easing.OutQuint } }
                            Behavior on scale { NumberAnimation { duration: 400; easing.type: Easing.OutQuint } }

                            Repeater {
                                id: monitorRepeater
                                model: monitorsModel

                                Item {
                                    property bool isActive: window.activeEditIndex === index
                                    property bool isPortrait: model.transform === 1 || model.transform === 3

                                    // THE VISIBLE SNAPPED MONITOR CARD
                                    Rectangle {
                                        id: monitorCard
                                        x: model.uiX
                                        y: model.uiY
                                        
                                        width: (isPortrait ? model.resH : model.resW) / model.sysScale * window.uiScale
                                        height: (isPortrait ? model.resW : model.resH) / model.sysScale * window.uiScale
                                        
                                        radius: window.s(8)
                                        color: isActive ? window.surface1 : window.crust
                                        border.color: isActive ? window.selectedResAccent : window.surface2
                                        border.width: isActive ? window.s(2) : window.s(1)
                                        z: isActive ? 5 : 0
                                        opacity: (model.enabled === false) ? 0.45 : 1.0

                                        Behavior on x { NumberAnimation { duration: 300; easing.type: Easing.OutQuint } }
                                        Behavior on y { NumberAnimation { duration: 300; easing.type: Easing.OutQuint } }
                                        
                                        Behavior on border.color { ColorAnimation { duration: 300 } }
                                        Behavior on color { ColorAnimation { duration: 300 } }
                                        Behavior on width { NumberAnimation { duration: 400; easing.type: Easing.OutQuint } }
                                        Behavior on height { NumberAnimation { duration: 400; easing.type: Easing.OutQuint } }

                                        Item {
                                            anchors.centerIn: parent
                                            width: window.s(110)
                                            height: window.s(80)
                                            
                                            property real idealScale: 1.2 / transformNode.scale
                                            // Ensure the bounded box checks against the correct axis when visually rotated
                                            property real maxPhysicalScale: isPortrait 
                                                ? Math.min((parent.width * 0.9) / height, (parent.height * 0.9) / width) 
                                                : Math.min((parent.width * 0.9) / width, (parent.height * 0.9) / height)
                                            
                                            scale: Math.min(idealScale, maxPhysicalScale)
                                            
                                            ColumnLayout {
                                                anchors.centerIn: parent
                                                spacing: window.s(2)
                                                
                                                // Restored Rotation for Multi-Monitor cards
                                                rotation: model.transform * 90
                                                Behavior on rotation { NumberAnimation { duration: 400; easing.type: Easing.OutQuint } }

                                                Text { 
                                                    Layout.alignment: Qt.AlignHCenter
                                                    font.family: "Iosevka Nerd Font"
                                                    font.pixelSize: window.s(32)
                                                    color: isActive ? window.selectedResAccent : window.text
                                                    text: "󰍹"
                                                    Behavior on color { ColorAnimation { duration: 300 } } 
                                                }
                                                Text {
                                                    Layout.alignment: Qt.AlignHCenter
                                                    font.family: "JetBrains Mono"
                                                    font.weight: Font.Black
                                                    font.pixelSize: window.s(13)
                                                    color: (model.enabled === false) ? window.overlay0 : window.text
                                                    text: model.name + ((model.enabled === false) ? (" [" + (typeof I18n !== "undefined" ? I18n.t("monitors.off") : "OFF") + "]") : "")
                                                }
                                                Text { 
                                                    Layout.alignment: Qt.AlignHCenter
                                                    font.family: "JetBrains Mono"
                                                    font.pixelSize: window.s(10)
                                                    color: window.subtext0
                                                    text: model.resW + "x" + model.resH + " @ " + model.rate + "Hz" 
                                                }
                                            }
                                        }
                                    }

                                    // THE INVISIBLE GHOST DRAGGER
                                    Item {
                                        id: ghostDrag
                                        x: model.uiX
                                        y: model.uiY
                                        width: monitorCard.width
                                        height: monitorCard.height
                                        z: isActive ? 10 : 1

                                        MouseArea {
                                            id: ghostMa
                                            anchors.fill: parent
                                            drag.target: ghostDrag
                                            drag.axis: Drag.XAndYAxis
                                            
                                            onPressed: {
                                                window.activeEditIndex = index;
                                                ghostDrag.x = model.uiX;
                                                ghostDrag.y = model.uiY;
                                            }

                                            onPositionChanged: {
                                                if (drag.active && monitorsModel.count >= 2) {
                                                    let mW = monitorCard.width;
                                                    let mH = monitorCard.height;

                                                    let padding = window.s(40);
                                                    let boundMinX = 999999, boundMinY = 999999;
                                                    let boundMaxX = -999999, boundMaxY = -999999;
                                                    
                                                    for (let j = 0; j < monitorsModel.count; j++) {
                                                        if (j === index) continue;
                                                        let sModel = monitorsModel.get(j);
                                                        let sIsP = sModel.transform === 1 || sModel.transform === 3;
                                                        let sW = ((sIsP ? sModel.resH : sModel.resW) / sModel.sysScale) * window.uiScale;
                                                        let sH = ((sIsP ? sModel.resW : sModel.resH) / sModel.sysScale) * window.uiScale;
                                                        
                                                        boundMinX = Math.min(boundMinX, sModel.uiX - mW - padding);
                                                        boundMinY = Math.min(boundMinY, sModel.uiY - mH - padding);
                                                        boundMaxX = Math.max(boundMaxX, sModel.uiX + sW + padding);
                                                        boundMaxY = Math.max(boundMaxY, sModel.uiY + sH + padding);
                                                    }

                                                    ghostDrag.x = Math.max(boundMinX, Math.min(ghostDrag.x, boundMaxX));
                                                    ghostDrag.y = Math.max(boundMinY, Math.min(ghostDrag.y, boundMaxY));

                                                    let bestX = ghostDrag.x;
                                                    let bestY = ghostDrag.y;
                                                    let bestDist = 999999;
                                                    
                                                    for (let j = 0; j < monitorsModel.count; j++) {
                                                        if (j === index) continue;
                                                        let sModel = monitorsModel.get(j);
                                                        let sIsP = sModel.transform === 1 || sModel.transform === 3;
                                                        let sW = ((sIsP ? sModel.resH : sModel.resW) / sModel.sysScale) * window.uiScale;
                                                        let sH = ((sIsP ? sModel.resW : sModel.resH) / sModel.sysScale) * window.uiScale;
                                                        
                                                        let snapped = window.getPerimeterSnap(
                                                            ghostDrag.x, ghostDrag.y,
                                                            sModel.uiX, sModel.uiY,
                                                            sW, sH, mW, mH, window.s(20)
                                                        );
                                                        
                                                        let dist = Math.hypot(ghostDrag.x - snapped.x, ghostDrag.y - snapped.y);
                                                        if (dist < bestDist) {
                                                            bestDist = dist;
                                                            bestX = snapped.x;
                                                            bestY = snapped.y;
                                                        }
                                                    }

                                                    if (!window.isOverlappingAny(bestX, bestY, mW, mH, index)) {
                                                        monitorsModel.setProperty(index, "uiX", bestX);
                                                        monitorsModel.setProperty(index, "uiY", bestY);
                                                    }
                                                }
                                            }

                                            onReleased: {
                                                ghostDrag.x = model.uiX;
                                                ghostDrag.y = model.uiY;
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ==========================================
            // INTERACTIVE SELECTION GRIDS
            // ==========================================
            Item {
                anchors.left: leftVisualArea.right
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: window.s(15)
                anchors.rightMargin: window.s(25)
                height: rightSideContainer.implicitHeight 

                opacity: window.introProgress
                transform: Translate { y: window.uiYOffset }

                SequentialAnimation {
                    id: menuTransitionAnim
                    ParallelAnimation {
                        ScaleAnimator { 
                            target: rightSideContainer
                            from: 0.99
                            to: 1.0
                            duration: 200
                            easing.type: Easing.OutSine 
                        }
                        NumberAnimation { 
                            target: highlightFlash
                            property: "opacity"
                            from: 0.05
                            to: 0.0
                            duration: 250
                            easing.type: Easing.OutQuad 
                        }
                    }
                }

                Rectangle {
                    id: highlightFlash
                    anchors.fill: rightSideContainer
                    anchors.margins: window.s(-10)
                    color: window.selectedResAccent
                    opacity: 0.0
                    radius: window.s(12)
                }

                ColumnLayout {
                    id: rightSideContainer
                    anchors.fill: parent
                    spacing: window.s(8)

                    // --- DISPLAY MODE SELECTOR TABS ---
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.preferredHeight: window.s(36)
                        spacing: window.s(6)
                        visible: monitorsModel.count > 1 || window.currentDisplayMode !== "extend"

                        Repeater {
                            model: [
                                { id: "extend",   label: (typeof I18n !== "undefined" ? I18n.t("monitors.modes.extend") : "Extend"),      icon: "󰍺", accent: window.blue },
                                { id: "mirror",   label: (typeof I18n !== "undefined" ? I18n.t("monitors.modes.mirror") : "Mirror"),      icon: "󰍹", accent: window.mauve },
                                { id: "internal", label: (typeof I18n !== "undefined" ? I18n.t("monitors.modes.internal") : "PC Only"),     icon: "󰌢", accent: window.teal },
                                { id: "external", label: (typeof I18n !== "undefined" ? I18n.t("monitors.modes.external") : "Second Only"), icon: "󰵟", accent: window.peach }
                            ]

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: window.s(36)
                                radius: window.s(10)
                                property bool isCur: window.currentDisplayMode === modelData.id

                                color: isCur ? Qt.alpha(modelData.accent, 0.22) : (modeMa.containsMouse ? window.surface0 : window.mantle)
                                border.color: isCur ? modelData.accent : (modeMa.containsMouse ? window.surface1 : window.crust)
                                border.width: isCur ? window.s(2) : 1

                                Behavior on color { ColorAnimation { duration: 180 } }
                                Behavior on border.color { ColorAnimation { duration: 180 } }

                                RowLayout {
                                    anchors.centerIn: parent
                                    spacing: window.s(6)

                                    Text {
                                        font.family: "Iosevka Nerd Font"
                                        font.pixelSize: window.s(15)
                                        text: modelData.icon
                                        color: isCur ? modelData.accent : window.overlay0
                                    }

                                    Text {
                                        font.family: "JetBrains Mono"
                                        font.weight: isCur ? Font.Black : Font.Bold
                                        font.pixelSize: window.s(11)
                                        text: modelData.label
                                        color: isCur ? window.text : window.subtext0
                                    }
                                }

                                MouseArea {
                                    id: modeMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        window.setDisplayMode(modelData.id);
                                    }
                                }
                            }
                        }
                    }

                    // --- MONITOR SELECTOR TABS (Multi-Monitor) ---
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.preferredHeight: window.s(32)
                        spacing: window.s(8)
                        visible: monitorsModel.count > 1

                        Repeater {
                            model: monitorsModel

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: window.s(32)
                                radius: window.s(10)
                                property bool isCur: window.activeEditIndex === index

                                color: isCur ? Qt.alpha(window.selectedResAccent, 0.18) : (tabMa.containsMouse ? window.surface0 : window.mantle)
                                border.color: isCur ? window.selectedResAccent : (tabMa.containsMouse ? window.surface1 : window.crust)
                                border.width: isCur ? window.s(2) : 1

                                Behavior on color { ColorAnimation { duration: 150 } }
                                Behavior on border.color { ColorAnimation { duration: 150 } }

                                RowLayout {
                                    anchors.centerIn: parent
                                    spacing: window.s(6)

                                    Text {
                                        font.family: "Iosevka Nerd Font"
                                        font.pixelSize: window.s(14)
                                        text: "󰍹"
                                        color: isCur ? window.selectedResAccent : window.overlay0
                                    }

                                    Text {
                                        font.family: "JetBrains Mono"
                                        font.weight: isCur ? Font.Black : Font.Bold
                                        font.pixelSize: window.s(12)
                                        text: model.name
                                        color: isCur ? window.text : window.subtext0
                                    }

                                    Text {
                                        font.family: "JetBrains Mono"
                                        font.pixelSize: window.s(10)
                                        text: (model.enabled === false) ? ("[" + (typeof I18n !== "undefined" ? I18n.t("monitors.off") : "OFF") + "]") : (model.resW + "x" + model.resH + "@" + model.rate + "Hz")
                                        color: (model.enabled === false) ? window.red : (isCur ? window.selectedResAccent : window.overlay0)
                                        opacity: 0.8
                                    }
                                }

                                MouseArea {
                                    id: tabMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        window.activeEditIndex = index;
                                    }
                                }
                            }
                        }
                    }

                    // --- RESOLUTION CARDS SECTION ---
                    GridLayout {
                        id: resGrid
                        Layout.fillWidth: true
                        columns: 2
                        columnSpacing: window.s(10)
                        rowSpacing: window.s(10)

                        Repeater {
                            model: window.resList

                            delegate: Rectangle {
                                property var modelData: window.resList[index]
                                Layout.fillWidth: true
                                Layout.preferredHeight: window.s(45)
                                radius: window.s(12)
                                
                                property bool isSel: {
                                    if (!window.activeMon) return false;
                                    return window.activeMon.resW === modelData.w && window.activeMon.resH === modelData.h;
                                }
                                property color accentColor: modelData.accent
                                
                                color: isSel ? Qt.alpha(accentColor, 0.15) : (resMa.containsMouse ? window.surface0 : window.mantle)
                                border.color: isSel ? accentColor : (resMa.containsMouse ? window.surface1 : "transparent")
                                border.width: isSel ? window.s(2) : window.s(1)
                                
                                Behavior on color { ColorAnimation { duration: 200 } }
                                Behavior on border.color { ColorAnimation { duration: 200 } }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.margins: window.s(12)
                                    spacing: window.s(8)
                                    
                                    Text { 
                                        font.family: "JetBrains Mono"
                                        font.weight: isSel ? Font.Black : Font.Bold
                                        font.pixelSize: window.s(15)
                                        color: isSel ? accentColor : window.text
                                        text: modelData.l
                                        Behavior on color { ColorAnimation { duration: 200 } } 
                                    }
                                    
                                    Item { Layout.fillWidth: true } 
                                    
                                    Text { 
                                        font.family: "JetBrains Mono"
                                        font.pixelSize: window.s(11)
                                        color: isSel ? window.text : window.overlay0
                                        text: modelData.w + "x" + modelData.h
                                        Behavior on color { ColorAnimation { duration: 200 } } 
                                    }
                                }

                                scale: resMa.pressed ? 0.96 : 1.0
                                Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutSine } }

                                MouseArea {
                                    id: resMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        window.activeFocusIndex = 0;
                                        if (monitorsModel.count > 0) {
                                            window.selectedResAccent = accentColor;
                                            monitorsModel.setProperty(window.activeEditIndex, "resW", modelData.w);
                                            monitorsModel.setProperty(window.activeEditIndex, "resH", modelData.h);
                                            delayedLayoutUpdate.restart();
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Item { Layout.preferredHeight: window.s(2) } 

                    // --- ROTATION DIAL (CLOCK-STYLE) SECTION ---
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.preferredHeight: window.s(120)
                        
                        Item { Layout.fillWidth: true }

                        Rectangle {
                            id: clockDial
                            // Use Layout properties instead of standard width/height to prevent 
                            // the layout engine from breaking your dimensions during resize
                            Layout.preferredWidth: window.s(120)
                            Layout.preferredHeight: window.s(120)
                            Layout.alignment: Qt.AlignCenter
                            
                            radius: width / 2
                            color: window.surface0 
                            
                            border.color: window.activeFocusIndex === 1 ? window.selectedResAccent : window.surface1 
                            border.width: window.activeFocusIndex === 1 ? window.s(3) : window.s(2)
                            Behavior on border.color { ColorAnimation { duration: 200 } }
                            Behavior on border.width { NumberAnimation { duration: 200 } }

                            // 12-Hour Clock Tick Marks
                            Repeater {
                                model: 12
                                Item {
                                    anchors.fill: parent
                                    rotation: index * 30
                                    Rectangle {
                                        width: index % 3 === 0 ? window.s(4) : window.s(2)
                                        height: index % 3 === 0 ? window.s(8) : window.s(4)
                                        radius: width / 2
                                        color: index % 3 === 0 ? window.subtext0 : window.surface2 
                                        anchors.top: parent.top
                                        anchors.topMargin: window.s(4)
                                        anchors.horizontalCenter: parent.horizontalCenter
                                    }
                                }
                            }

                            // The Interactive Pointer
                            Item {
                                id: dialPointer
                                anchors.fill: parent
                                property int activeTransform: window.activeMon ? window.activeMon.transform : 0
                                rotation: activeTransform * 90
                                Behavior on rotation { NumberAnimation { duration: 400; easing.type: Easing.OutBack;} }

                                // Pointer Line
                                Rectangle {
                                    width: window.s(5)
                                    height: parent.height / 2 - window.s(20)
                                    radius: window.s(2.5)
                                    color: window.selectedResAccent
                                    anchors.bottom: parent.verticalCenter
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    Behavior on color { ColorAnimation { duration: 300 } }
                                }
                                
                                // Center Dot
                                Rectangle {
                                    width: window.s(18)
                                    height: window.s(18) // Replaced height: width binding
                                    radius: width / 2
                                    color: window.base
                                    border.color: window.selectedResAccent
                                    border.width: window.s(4)
                                    anchors.centerIn: parent
                                    Behavior on border.color { ColorAnimation { duration: 300 } }
                                }
                            }

                            MouseArea {
                                id: dialMa
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor

                                function updateAngle(mouse) {
                                    if (monitorsModel.count === 0) return;
                                    window.activeFocusIndex = 1;
                                    
                                    let dx = mouse.x - width / 2;
                                    let dy = mouse.y - height / 2;

                                    if (Math.hypot(dx, dy) < window.s(20)) return;

                                    let snap = 0;
                                    if (Math.abs(dx) > Math.abs(dy)) {
                                        snap = dx > 0 ? 1 : 3;
                                    } else {
                                        snap = dy > 0 ? 2 : 0;
                                    }
                                    
                                    monitorsModel.setProperty(window.activeEditIndex, "transform", snap);
                                    delayedLayoutUpdate.restart();
                                }

                                onPressed: (mouse) => updateAngle(mouse)
                                onPositionChanged: (mouse) => { if (pressed) updateAngle(mouse) }
                            }
                        }

                        Item { Layout.fillWidth: true }
                    }

                    Item { Layout.preferredHeight: window.s(2) }

                    // --- MULTI-MONITOR INFO BADGE (niri: extend only) ---
                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: window.s(30)
                        visible: monitorsModel.count > 1 && window.currentDisplayMode === "extend"

                        Rectangle {
                            anchors.fill: parent
                            radius: window.s(10)
                            color: Qt.alpha(window.blue, 0.08)
                            border.color: Qt.alpha(window.blue, 0.25)
                            border.width: 1

                            RowLayout {
                                anchors.centerIn: parent
                                spacing: window.s(6)

                                Text {
                                    font.family: "Iosevka Nerd Font"
                                    font.pixelSize: window.s(14)
                                    color: window.blue
                                    text: "󰍺"
                                }
                                Text {
                                    font.family: "JetBrains Mono"
                                    font.pixelSize: window.s(10)
                                    color: window.subtext0
                                    text: typeof I18n !== "undefined" ? I18n.t("monitors.info.extend_hint") : "Extend mode  ·  drag to reposition"
                                }
                            }
                        }
                    }

                    // --- REFRESH RATE SLIDER SECTION ---
                    Item {
                        id: sliderContainer
                        Layout.fillWidth: true
                        Layout.preferredHeight: window.s(45)
                        Layout.leftMargin: window.s(6)
                        Layout.rightMargin: window.s(6)
                        
                        property var rates: [30, 50, 60, 75, 100, 120, 144, 165, 240]
                        property var rateColors: [window.peach, window.yellow, window.red, window.mauve, window.blue, window.sapphire, window.teal, window.pink, window.green]

                        property int currentIndex: {
                            if (!window.activeMon) return 2;
                            let currentVal = parseInt(window.activeMon.rate) || 60;
                            let closestIdx = 2;
                            let minDiff = 9999;
                            for (let i = 0; i < rates.length; i++) {
                                let diff = Math.abs(rates[i] - currentVal);
                                if (diff < minDiff) {
                                    minDiff = diff;
                                    closestIdx = i;
                                }
                            }
                            return closestIdx;
                        }

                        property real visualPct: currentIndex / (rates.length - 1)

                        onCurrentIndexChanged: { 
                            if (!sliderMa.pressed) visualPct = currentIndex / (rates.length - 1); 
                        }
                        
                        function updateSelectionVisual(idx) {
                            if (!window.activeMon) return;
                            visualPct = idx / (rates.length - 1);
                            monitorsModel.setProperty(window.activeEditIndex, "rate", rates[idx].toString());
                            window.selectedRateAccent = rateColors[idx];
                        }

                        Rectangle {
                            id: track
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.leftMargin: window.s(15)
                            anchors.rightMargin: window.s(15)
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.verticalCenterOffset: window.s(-10)
                            height: window.s(12)
                            radius: window.s(6)
                            color: window.mantle
                            border.color: window.crust
                            border.width: 1
                            
                            Rectangle { 
                                id: trackFill
                                width: Math.max(0, knob.x + knob.width / 2)
                                height: parent.height
                                radius: parent.radius
                                color: window.selectedRateAccent
                                Behavior on color { ColorAnimation { duration: 200 } } 
                            }

                            Rectangle {
                                id: knob
                                width: window.s(24)
                                height: window.s(24)
                                radius: window.s(12)
                                color: sliderMa.containsPress ? window.selectedRateAccent : window.text
                                anchors.verticalCenter: parent.verticalCenter
                                x: (sliderContainer.visualPct * parent.width) - width / 2
                                
                                Behavior on x { 
                                    enabled: !sliderMa.pressed
                                    NumberAnimation { duration: 250; easing.type: Easing.OutCubic } 
                                }
                                Behavior on color { ColorAnimation { duration: 150 } }
                                
                                border.width: (sliderMa.containsMouse || window.activeFocusIndex === 2) ? window.s(4) : 0
                                border.color: Qt.alpha(window.selectedRateAccent, 0.4)
                                Behavior on border.width { NumberAnimation { duration: 150 } }
                            }
                        }

                        Repeater {
                            model: sliderContainer.rates.length
                            Item {
                                x: track.x + (index / (sliderContainer.rates.length - 1)) * track.width
                                y: track.y + window.s(20)
                                
                                Text { 
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: sliderContainer.rates[index]
                                    font.family: "JetBrains Mono"
                                    font.pixelSize: window.s(11)
                                    font.weight: sliderContainer.currentIndex === index ? Font.Bold : Font.Normal
                                    color: sliderContainer.currentIndex === index ? window.selectedRateAccent : window.overlay0
                                    Behavior on color { ColorAnimation { duration: 200 } } 
                                }
                            }
                        }

                        MouseArea {
                            id: sliderMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor

                            function updateSelection(mouseX, snapToGrid) {
                                if (!window.activeMon) return;
                                window.activeFocusIndex = 2;
                                
                                let pct = (mouseX - track.x) / track.width;
                                pct = Math.max(0, Math.min(1, pct));
                                let idx = Math.round(pct * (sliderContainer.rates.length - 1));
                                
                                if (snapToGrid) {
                                    sliderContainer.visualPct = idx / (sliderContainer.rates.length - 1);
                                } else {
                                    sliderContainer.visualPct = pct;
                                }

                                monitorsModel.setProperty(window.activeEditIndex, "rate", sliderContainer.rates[idx].toString());
                                window.selectedRateAccent = sliderContainer.rateColors[idx];
                            }

                            onPressed: (mouse) => updateSelection(mouse.x, false)
                            onPositionChanged: (mouse) => { if (pressed) updateSelection(mouse.x, false) }
                            onReleased: (mouse) => updateSelection(mouse.x, true)
                            onCanceled: () => sliderContainer.visualPct = sliderContainer.currentIndex / (sliderContainer.rates.length - 1)
                        }
                    }

                    Item { Layout.preferredHeight: window.s(15) } 

                    // ==========================================
                    // FLOATING APPLY BUTTON 
                    // ==========================================
                    Item {
                        id: applyButtonContainer
                        Layout.alignment: Qt.AlignRight
                        Layout.preferredWidth: window.s(170)
                        Layout.preferredHeight: window.s(50)

                        MultiEffect {
                            source: applyBtn
                            anchors.fill: applyBtn
                            shadowEnabled: true
                            shadowColor: window.selectedRateAccent
                            shadowBlur: window.applyHovered || window.activeFocusIndex === 3 ? 1.2 : 0.6
                            shadowOpacity: window.applyHovered || window.activeFocusIndex === 3 ? 0.6 : 0.2
                            shadowVerticalOffset: window.s(4)
                            z: -1
                            Behavior on shadowBlur { NumberAnimation { duration: 300 } } 
                            Behavior on shadowOpacity { NumberAnimation { duration: 300 } } 
                            Behavior on shadowColor { ColorAnimation { duration: 400 } }
                        }

                        Rectangle {
                            id: applyBtn
                            anchors.fill: parent
                            radius: window.s(25)
                            
                            gradient: Gradient { 
                                orientation: Gradient.Horizontal
                                GradientStop { 
                                    position: 0.0
                                    color: window.selectedResAccent
                                    Behavior on color { ColorAnimation { duration: 400 } } 
                                } 
                                GradientStop { 
                                    position: 1.0
                                    color: window.selectedRateAccent
                                    Behavior on color { ColorAnimation { duration: 400 } } 
                                } 
                            }
                            
                            border.color: window.activeFocusIndex === 3 ? window.crust : "transparent"
                            border.width: window.activeFocusIndex === 3 ? window.s(2) : 0
                            
                            scale: window.applyPressed ? 0.94 : (window.applyHovered || window.activeFocusIndex === 3 ? 1.04 : 1.0)
                            Behavior on scale { NumberAnimation { duration: 300; easing.type: Easing.OutBack } }

                            Rectangle {
                                id: flashRect
                                anchors.fill: parent
                                radius: window.s(25)
                                color: window.text
                                opacity: 0.0
                                PropertyAnimation on opacity { 
                                    id: applyFlashAnim
                                    to: 0.0
                                    duration: 400
                                    easing.type: Easing.OutExpo 
                                }
                            }

                            RowLayout {
                                anchors.centerIn: parent
                                spacing: window.s(8)
                                
                                Text { 
                                    font.family: "Iosevka Nerd Font"
                                    font.pixelSize: window.s(20)
                                    color: window.crust
                                    text: "󰸵" 
                                }
                                
                                Text {
                                    font.family: "JetBrains Mono"
                                    font.weight: Font.Black
                                    font.pixelSize: window.s(14)
                                    color: window.crust
                                    text: {
                                        if (window.currentDisplayMode === "mirror") return typeof I18n !== "undefined" ? I18n.t("monitors.mirror_mode") : "Mirror Mode";
                                        if (window.currentDisplayMode === "internal") return typeof I18n !== "undefined" ? I18n.t("monitors.pc_only") : "PC Only";
                                        if (window.currentDisplayMode === "external") return typeof I18n !== "undefined" ? I18n.t("monitors.second_only") : "Second Only";
                                        return (monitorsModel.count > 1
                                            ? (typeof I18n !== "undefined" ? I18n.t("monitors.apply_all") : "Apply All")
                                            : (typeof I18n !== "undefined" ? I18n.t("monitors.apply") : "Apply"));
                                    }
                                }
                            }
                        }

                        MouseArea {
                            id: applyMa
                            anchors.fill: parent
                            z: 10
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            
                            onEntered: { window.applyHovered = true; window.activeFocusIndex = 3; }
                            onExited: window.applyHovered = false
                            onPressed: window.applyPressed = true
                            onReleased: window.applyPressed = false
                            onCanceled: window.applyPressed = false

                            onClicked: window.triggerApply()
                        }
                    }
                }
            }
        }
    }
}
