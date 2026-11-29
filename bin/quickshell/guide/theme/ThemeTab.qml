import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import "../../"
import "../../reusables"
import "../../components"

Item {
    id: themeTabRoot
    required property var rootObj
    required property int tabIndex

    anchors.fill: parent
    visible: rootObj.currentTab === tabIndex
    opacity: visible ? 1.0 : 0.0
    property real slideY: visible ? 0 : rootObj.s(10)

    Behavior on slideY { NumberAnimation { duration: 250; easing.type: Easing.OutQuart } }
    transform: Translate { y: themeTabRoot.slideY }
    Behavior on opacity { NumberAnimation { duration: 250 } }

    property var defaultThemeSettings: {
        "fontFamily": ThemeBackend.fontFamily,
        "borderRadius": ThemeBackend.borderRadius,
        "activePreset": "Matugen",
        "matugen": true,
        "colors": {}
    }

    property var themeSettings: Config.getSetting("theme", defaultThemeSettings)
    property string currentFontFamily: themeSettings.fontFamily !== undefined ? themeSettings.fontFamily : ThemeBackend.fontFamily
    property int currentBorderRadius: themeSettings.borderRadius !== undefined ? themeSettings.borderRadius : ThemeBackend.borderRadius
    property string currentPreset: themeSettings.activePreset !== undefined ? themeSettings.activePreset : "Matugen"
    property bool useMatugen: themeSettings.matugen !== undefined ? themeSettings.matugen : true

    property string currentWallpaperDir: Config.getSetting("wallpaperDir", "") || Config.getSetting("wallpaper_dir", "") || Quickshell.env("WALLPAPER_DIR") || (Quickshell.env("HOME") + "/Pictures/Wallpapers")
    property var availableWallpaperDirs: []

    property var curatedFonts: ThemeBackend.bundledNames
    property var blockedFontPatterns: [".notdef", "cursor", "emoji", "symbol", "pcf"]
    property var availableFonts: []

    function loadAvailableFonts() {
        if (availableFonts.length > 0) return;
        let curated = themeTabRoot.curatedFonts;
        let dedupedCurated = [];
        let seen = new Set();

        for (let i = 0; i < curated.length; i++) {
            let key = curated[i].toLowerCase().trim();
            if (!seen.has(key)) {
                seen.add(key);
                dedupedCurated.push(curated[i]);
            }
        }

        let rest = [];
        let raw = Qt.fontFamilies();
        for (let i = 0; i < raw.length; i++) {
            let name = raw[i];
            let key = name.toLowerCase().trim();

            if (seen.has(key)) continue;

            let blocked = false;
            for (let j = 0; j < themeTabRoot.blockedFontPatterns.length; j++) {
                if (key.indexOf(themeTabRoot.blockedFontPatterns[j]) !== -1) {
                    blocked = true;
                    break;
                }
            }
            if (blocked) continue;

            seen.add(key);
            rest.push(name);
        }
        rest.sort(function(a, b) { return a.localeCompare(b); });
        let combined = dedupedCurated.concat(rest);
        if (themeTabRoot.currentFontFamily && combined.indexOf(themeTabRoot.currentFontFamily) === -1) {
            combined.push(themeTabRoot.currentFontFamily);
        }
        themeTabRoot.availableFonts = combined;
    }

    property var systemPresets: []
    property var userPresets: []
    property string themeSearchText: ""
    property string _lastPresetsStr: ""
    property bool _needsReload: true

    property var filteredUserPresets: {
        let txt = themeSearchText.trim().toLowerCase();
        if (txt === "") return themeTabRoot.userPresets;
        let res = [];
        for (let i = 0; i < themeTabRoot.userPresets.length; i++) {
            let p = themeTabRoot.userPresets[i];
            if (p && p.name && p.name.toLowerCase().indexOf(txt) !== -1) {
                res.push(p);
            }
        }
        return res;
    }

    property var filteredSystemPresets: {
        let txt = themeSearchText.trim().toLowerCase();
        let result = [];
        let pendingDivider = false;
        for (let i = 0; i < themeTabRoot.systemPresets.length; i++) {
            let p = themeTabRoot.systemPresets[i];
            if (p.isDivider) {
                pendingDivider = true;
            } else {
                if (txt === "" || (p.name && p.name.toLowerCase().indexOf(txt) !== -1)) {
                    if (pendingDivider) {
                        result.push({ isDivider: true });
                        pendingDivider = false;
                    }
                    result.push(p);
                }
            }
        }
        return result;
    }

    property var matugenColors: ({})
    property color prevMatugenBase: ThemeBackend.base
    property color prevMatugenText: ThemeBackend.text
    property color prevMatugenBlue: ThemeBackend.blue
    property color prevMatugenMauve: ThemeBackend.mauve
    property color prevMatugenPeach: ThemeBackend.peach
    property color prevMatugenGreen: ThemeBackend.green
    property color prevMatugenRed: ThemeBackend.red

    property string activeScreenName: (Quickshell.screens && Quickshell.screens.length > 0 && Quickshell.screens[0].name) ? Quickshell.screens[0].name : ""
    property string currentWallpaperPath: ""
    property int wallpaperRevision: 0
    property bool isWallpaperVideo: {
        let lp = currentWallpaperPath.toLowerCase();
        return lp.endsWith(".mp4") || lp.endsWith(".mkv") || lp.endsWith(".mov") || lp.endsWith(".webm") || lp.indexOf("000_") !== -1;
    }

    // ── Solid color wallpaper ──────────────────────────────────────────
    // A solid color goes through the same pipeline as a picked image: a
    // generated PNG in the wallpaper cache is set via awww and fed to
    // Matugen, so the preview, per-screen state and theme generation
    // keep working exactly as with a photo wallpaper.
    property var solidColorPresets: ["#f2f2f7", "#c7c7cc", "#ffd60a", "#ff9f0a", "#ff453a", "#ff2d55", "#bf5af2", "#5e5ce6", "#0a84ff", "#64d2ff", "#30d158", "#40c9c0",
                                     "#000000", "#636366", "#8f7200", "#c24e00", "#9e1b1b", "#a4133c", "#6d28a8", "#3730a3", "#1d4ed8", "#0369a1", "#15803d", "#0f766e"]
    property string customSolidHex: ""
    readonly property string appliedSolidHex: {
        let m = (currentWallpaperPath || "").match(/solid-([0-9a-fA-F]{6})\.png$/);
        return m ? ("#" + m[1].toLowerCase()) : "";
    }

    function normalizeHexColor(str) {
        let h = String(str || "").trim().toLowerCase();
        if (h.charAt(0) !== "#") h = "#" + h;
        return /^#[0-9a-f]{6}$/.test(h) ? h : "";
    }

    function applySolidColor(rawHex) {
        let hex = themeTabRoot.normalizeHexColor(rawHex);
        if (hex === "") return;
        let bare = hex.substring(1);
        let stateDir = Caching.getCacheDir("wallpaper");
        // Deliberately NOT in the state/cache dir: ~/.cache is disposable,
        // so the generated PNGs live in ~/.local/share where a cache wipe
        // cannot delete the only copy of the current wallpaper.
        let solidDir = (Quickshell.env("HOME") || "") + "/.local/share/lucretia/solid-wallpapers";
        let file = solidDir + "/solid-" + bare + ".png";
        let name = "solid-" + bare + ".png";

        let writeScreenFiles = "";
        let screens = Quickshell.screens;
        for (let i = 0; i < screens.length; i++) {
            let sn = screens[i] ? screens[i].name : "";
            if (!sn) continue;
            writeScreenFiles += "printf '%s' '" + file + "' > '" + stateDir + "/current_" + sn + "'\n";
            writeScreenFiles += "printf '%s' '" + name + "' > '" + stateDir + "/current_" + sn + "_name'\n";
            writeScreenFiles += "cp -f '" + file + "' '" + stateDir + "/current_wallpaper_" + sn + ".png' 2>/dev/null || true\n";
        }

        let script =
            "mkdir -p '" + solidDir + "' '" + stateDir + "' '" + stateDir + "_picker'\n" +
            "if [ ! -f '" + file + "' ]; then\n" +
            "  magick -size 1920x1080 xc:'" + hex + "' '" + file + "' 2>/dev/null || convert -size 1920x1080 xc:'" + hex + "' '" + file + "' 2>/dev/null || ffmpeg -y -hide_banner -loglevel error -f lavfi -i color=c=0x" + bare + ":s=1920x1080 -frames:v 1 '" + file + "' 2>/dev/null\n" +
            "fi\n" +
            "[ -f '" + file + "' ] || exit 1\n" +
            "rm -f '" + stateDir + "/current_video.path' '" + stateDir + "_picker/current_video.path' 2>/dev/null || true\n" +
            "printf '%s' '" + file + "' > '" + stateDir + "/current_wallpaper.path'\n" +
            "printf '%s' '" + file + "' > '" + stateDir + "_picker/current_wallpaper.path' 2>/dev/null || true\n" +
            "cp -f '" + file + "' '" + stateDir + "/current_wallpaper.png' 2>/dev/null || true\n" +
            "cp -f '" + file + "' '" + stateDir + "_picker/current_wallpaper.png' 2>/dev/null || true\n" +
            writeScreenFiles +
            "pkill -x mpvpaper 2>/dev/null || true\n" +
            "if ! pgrep -x awww-daemon >/dev/null; then\n" +
            "  awww-daemon &\n" +
            "  for _i in {1..30}; do awww query >/dev/null 2>&1 && break; sleep 0.1; done\n" +
            "fi\n" +
            "awww img '" + file + "' --transition-type fade --transition-fps 144 --transition-duration 1 >/dev/null 2>&1 &\n";

        Quickshell.execDetached(["bash", "-c", script]);
        themeTabRoot.currentWallpaperPath = file;
        themeTabRoot.wallpaperRevision++;
        if (typeof Matugen !== "undefined" && typeof Matugen.generate === "function") {
            Matugen.generate(file);
        }
    }

    property real tileWidth: Math.max(0, (themeTabRoot.width - rootObj.s(52)) / 3)

    Timer {
        id: borderRadiusDebounceTimer
        interval: 250
        repeat: false
        onTriggered: {
            themeTabRoot.updateBorderRadiusSetting();
        }
    }

    Timer {
        id: snapshotDebounceTimer
        interval: 200
        repeat: false
        onTriggered: {
            themeTabRoot.wallpaperRevision++;
        }
    }

    function getSnappedRadius(rawVal) {
        let snapPoints = [0, 2, 4, 8, 10, 16, 24, 32, 48, 52, 58, 64];
        let rounded = Math.round(rawVal);
        let closest = snapPoints[0];
        let minDiff = Math.abs(rounded - snapPoints[0]);
        for (let i = 1; i < snapPoints.length; i++) {
            let diff = Math.abs(rounded - snapPoints[i]);
            if (diff < minDiff) {
                minDiff = diff;
                closest = snapPoints[i];
            }
        }
        if (minDiff <= 2) {
            return closest;
        }
        return rounded;
    }

    FileView {
        id: wpStateWatcher
        path: themeTabRoot.activeScreenName !== "" ? (Caching.getCacheDir("wallpaper") + "/current_" + themeTabRoot.activeScreenName) : ""
        watchChanges: true
        onFileChanged: reload()
        onLoaded: {
            let res = text().trim();
            if (res !== "" && res !== themeTabRoot.currentWallpaperPath) {
                themeTabRoot.currentWallpaperPath = res;
                themeTabRoot.wallpaperRevision++;
            }
        }
    }

    FileView {
        id: wpSnapshotWatcher
        path: Caching.getCacheDir("wallpaper") + "/current_wallpaper.png"
        watchChanges: true
        onFileChanged: snapshotDebounceTimer.restart()
        onLoaded: snapshotDebounceTimer.restart()
    }

    Process {
        id: wallFetcher
        running: false
        command: {
            let screen = themeTabRoot.activeScreenName || "";
            let cacheDir = Caching.getCacheDir("wallpaper");
            let curDir = themeTabRoot.currentWallpaperDir || "";
            // Read from cache files directly (no IPC needed):
            // 1. current_<screen>  — written by WallpaperEngine
            // 2. current_wallpaper.path — written by awww via WallpaperPicker
            let script =
                "CACHE='" + cacheDir + "'\n" +
                "SCREEN='" + screen + "'\n" +
                "CUR_DIR='" + curDir + "'\n" +
                "val=''\n" +
                "[ -n \"$SCREEN\" ] && val=$(cat \"$CACHE/current_$SCREEN\" 2>/dev/null || echo '')\n" +
                "[ -z \"$val\" ] && val=$(cat \"$CACHE/current_wallpaper.path\" 2>/dev/null || echo '')\n" +
                "[ -z \"$val\" ] && { echo ''; exit 0; }\n" +
                "[ -f \"$val\" ] && { echo \"$val\"; exit 0; }\n" +
                // val might be just basename — search in srcDir then common dirs
                "base=$(basename \"$val\")\n" +
                "found=''\n" +
                "for d in \"$CUR_DIR\" \"$HOME/Pictures/Wallpapers\" \"$HOME/Wallpapers\" \"$HOME/Pictures\" \"$HOME/Videos/Wallpapers\" \"$HOME/.local/share/wallpapers\" /usr/share/backgrounds /usr/share/wallpapers; do\n" +
                "  [ -z \"$d\" ] && continue\n" +
                "  [ -f \"$d/$base\" ] && found=\"$d/$base\" && break\n" +
                "done\n" +
                "echo \"$found\"\n";
            return ["bash", "-c", script];
        }
        stdout: StdioCollector {
            onStreamFinished: {
                let res = this.text.trim();
                if (res !== "" && res !== themeTabRoot.currentWallpaperPath) {
                    themeTabRoot.currentWallpaperPath = res;
                    themeTabRoot.wallpaperRevision++;
                }
            }
        }
    }

    Process {
        id: wallpaperDirScanner
        running: false
        command: [
            "bash", "-c",
            "python3 -c '\n" +
            "import os\n" +
            "home = os.path.expanduser(\"~\")\n" +
            "exts = {\".jpg\", \".jpeg\", \".png\", \".webp\", \".bmp\", \".mp4\", \".mkv\", \".mov\", \".webm\"}\n" +
            "dirs = set()\n" +
            "candidates = [\n" +
            "    os.path.join(home, \"Pictures\"),\n" +
            "    os.path.join(home, \"Pictures\", \"Wallpapers\"),\n" +
            "    os.path.join(home, \"Wallpapers\"),\n" +
            "    os.path.join(home, \"Videos\"),\n" +
            "    os.path.join(home, \"Videos\", \"Wallpapers\"),\n" +
            "    os.path.join(home, \".local/share/wallpapers\"),\n" +
            "    \"/usr/share/backgrounds\",\n" +
            "    \"/usr/share/wallpapers\"\n" +
            "]\n" +
            "for c in candidates:\n" +
            "    if not os.path.isdir(c):\n" +
            "        continue\n" +
            "    dirs.add(c)\n" +
            "    for root, subdirs, files in os.walk(c, followlinks=True):\n" +
            "        depth = root[len(c):].count(os.sep)\n" +
            "        if depth > 3:\n" +
            "            subdirs[:] = []\n" +
            "            continue\n" +
            "        subdirs[:] = [d for d in subdirs if not d.startswith(\".\")]\n" +
            "        if any(os.path.splitext(f)[1].lower() in exts for f in files):\n" +
            "            dirs.add(root)\n" +
            "sorted_dirs = sorted(list(dirs), key=lambda x: (x.count(os.sep), x.lower()))\n" +
            "print(\"\\n\".join(sorted_dirs))\n" +
            "'"
        ]
        stdout: StdioCollector {
            onStreamFinished: {
                let lines = this.text.trim().split("\n").map(s => s.trim()).filter(s => s.length > 0);
                if (themeTabRoot.currentWallpaperDir && lines.indexOf(themeTabRoot.currentWallpaperDir) === -1) {
                    lines.unshift(themeTabRoot.currentWallpaperDir);
                }
                themeTabRoot.availableWallpaperDirs = lines;
            }
        }
    }

    Connections {
        target: typeof QsDaemonClient !== "undefined" ? QsDaemonClient : null
        function onIsConnectedChanged() {
            if (QsDaemonClient && QsDaemonClient.isConnected) {
                themeTabRoot.reloadThemes();
            }
        }
    }

    function activateTab() {
        let ts = Config.getSetting("theme", themeTabRoot.defaultThemeSettings);
        themeTabRoot.themeSettings = ts;
        themeTabRoot.currentFontFamily = ts.fontFamily !== undefined ? ts.fontFamily : ThemeBackend.fontFamily;
        themeTabRoot.currentBorderRadius = ts.borderRadius !== undefined ? ts.borderRadius : ThemeBackend.borderRadius;
        themeTabRoot.currentPreset = ts.activePreset !== undefined ? ts.activePreset : "Matugen";
        themeTabRoot.useMatugen = ts.matugen !== undefined ? ts.matugen : true;

        let wpDir = Config.getSetting("wallpaperDir", "") || Config.getSetting("wallpaper_dir", "");
        if (wpDir && wpDir !== "") {
            themeTabRoot.currentWallpaperDir = wpDir;
        }

        themeTabRoot.loadAvailableFonts();
        wallpaperDirScanner.running = false;
        wallpaperDirScanner.running = true;
        wallFetcher.running = false;
        wallFetcher.running = true;
        themeTabRoot.reloadThemes();
    }

    onVisibleChanged: {
        if (visible) {
            activateTab();
        } else {
            if (fontDropdown.isOpen) fontDropdown.closePopup();
            if (wpDirDropdown.isOpen) wpDirDropdown.closePopup();
            themeEditorPopup.close();
        }
    }

    onMatugenColorsChanged: {
        prevMatugenBase = matugenColors.base || ThemeBackend.base;
        prevMatugenText = matugenColors.text || ThemeBackend.text;
        prevMatugenBlue = matugenColors.blue || ThemeBackend.blue;
        prevMatugenMauve = matugenColors.mauve || ThemeBackend.mauve;
        prevMatugenPeach = matugenColors.peach || ThemeBackend.peach;
        prevMatugenGreen = matugenColors.green || ThemeBackend.green;
        prevMatugenRed = matugenColors.red || ThemeBackend.red;
    }

    function getCardBase(m) {
        if (!m) return ThemeBackend.base;
        if (m.isMatugen) return themeTabRoot.prevMatugenBase;
        let c = (m.colors && m.colors.colors) ? m.colors.colors : m.colors;
        return (c && c.base) ? c.base : ThemeBackend.base;
    }
    function getCardText(m) {
        if (!m) return ThemeBackend.text;
        if (m.isMatugen) return themeTabRoot.prevMatugenText;
        let c = (m.colors && m.colors.colors) ? m.colors.colors : m.colors;
        return (c && c.text) ? c.text : ThemeBackend.text;
    }
    function getCardDots(m) {
        if (!m) return [];
        if (m.isMatugen) return [themeTabRoot.prevMatugenBase, themeTabRoot.prevMatugenBlue, themeTabRoot.prevMatugenMauve, themeTabRoot.prevMatugenPeach, themeTabRoot.prevMatugenGreen, themeTabRoot.prevMatugenRed];
        let c = (m.colors && m.colors.colors) ? m.colors.colors : m.colors;
        if (c) return [c.text || ThemeBackend.text, c.blue || ThemeBackend.blue, c.mauve || ThemeBackend.mauve, c.peach || ThemeBackend.peach, c.green || ThemeBackend.green, c.red || ThemeBackend.red];
        return [];
    }

    FileView {
        id: matugenColorsWatcher
        path: (typeof Caching !== "undefined" && Caching.stateDir ? Caching.stateDir : ((Quickshell.env("HOME") ?? "") + "/.local/state/lucretia")) + "/qs_matugen_colors.json"
        watchChanges: true
        onFileChanged: reload()
        onLoaded: {
            try {
                let data = JSON.parse(text().trim());
                themeTabRoot.matugenColors = data.colors || data;
            } catch(e) {}
        }
    }

    function reloadThemes() {
        QsDaemonClient.sendRequest("theme", "list", {}, function(data) {
            let sys = [{ name: "Matugen", isMatugen: true, isCustom: false }];
            let usr = [];
            if (Array.isArray(data) && data.length > 0) {
                for (let i = 0; i < data.length; i++) {
                    let item = data[i];
                    if (item.name === "Matugen" || item.isMatugen === true) continue;
                    if (item.isCustom === true) {
                        usr.push(item);
                    } else {
                        sys.push(item);
                    }
                }
            }
            themeTabRoot.systemPresets = sys;
            themeTabRoot.userPresets = usr;
        });
    }

    Timer {
        id: reloadThemesTimer
        interval: 150
        repeat: false
        onTriggered: themeTabRoot.reloadThemes()
    }

    Component.onCompleted: {
        activateTab();
    }

    function saveCustomTheme(themeObj) {
        let userPath = Caching.stateDir ? (Caching.stateDir + "/themes") : (Caching.home + "/.local/state/lucretia/themes");
        let sanitizeName = themeObj.name.replace(/[^a-zA-Z0-9_\- ]/g, "").trim();
        if (sanitizeName === "") sanitizeName = "CustomTheme";
        themeObj.name = sanitizeName;
        themeObj.isCustom = true;
        themeObj.category = "user";
        let jsonStr = JSON.stringify(themeObj, null, 2);
        let escapeBash = function(str) { return String(str).replace(/(["\\$`])/g, '\\$1'); };
        let filePath = userPath + "/" + sanitizeName + ".json";
        let cmd = "mkdir -p \"" + escapeBash(userPath) + "\" && echo \"" + escapeBash(jsonStr) + "\" > \"" + escapeBash(filePath) + "\"";
        Quickshell.execDetached(["bash", "-c", cmd]);

        let arr = themeTabRoot.userPresets.filter(t => t.name !== themeObj.name);
        arr.push(themeObj);
        themeTabRoot.userPresets = arr;
    }

    function deleteCustomTheme(themeName) {
        let userPath = Caching.stateDir ? (Caching.stateDir + "/themes") : (Caching.home + "/.local/state/lucretia/themes");
        let sanitizeName = themeName.replace(/[^a-zA-Z0-9_\- ]/g, "").trim();
        let filePath = userPath + "/" + sanitizeName + ".json";
        let escapeBash = function(str) { return String(str).replace(/(["\\$`])/g, '\\$1'); };
        let cmd = "rm -f \"" + escapeBash(filePath) + "\"";
        Quickshell.execDetached(["bash", "-c", cmd]);

        themeTabRoot.userPresets = themeTabRoot.userPresets.filter(t => t.name !== themeName);
    }

    Connections {
        target: Config
        function onSettingsLoaded() {
            let ts = Config.getSetting("theme", themeTabRoot.defaultThemeSettings);
            themeTabRoot.currentFontFamily = ts.fontFamily !== undefined ? ts.fontFamily : ThemeBackend.fontFamily;
            themeTabRoot.currentBorderRadius = ts.borderRadius !== undefined ? ts.borderRadius : ThemeBackend.borderRadius;
            themeTabRoot.currentPreset = ts.activePreset !== undefined ? ts.activePreset : "Matugen";
            themeTabRoot.useMatugen = ts.matugen !== undefined ? ts.matugen : true;
            themeTabRoot.themeSettings = ts;

            let wpDir = Config.getSetting("wallpaperDir", "") || Config.getSetting("wallpaper_dir", "");
            if (wpDir && wpDir !== "") {
                themeTabRoot.currentWallpaperDir = wpDir;
            }
        }
    }

    function updateWallpaperDirSetting() {
        Config.setSetting("wallpaperDir", themeTabRoot.currentWallpaperDir);
    }

    function updateFontSetting() {
        let current = Object.assign({}, Config.getSetting("theme", themeTabRoot.defaultThemeSettings));
        current.fontFamily = themeTabRoot.currentFontFamily;
        themeTabRoot.themeSettings = current;
        Config.setSetting("theme", current);
    }

    function updateBorderRadiusSetting() {
        let current = Object.assign({}, Config.getSetting("theme", themeTabRoot.defaultThemeSettings));
        current.borderRadius = themeTabRoot.currentBorderRadius;
        themeTabRoot.themeSettings = current;
        Config.setSetting("theme", current);
        if (typeof ThemeBackend !== "undefined") {
            ThemeBackend.reloadColors();
        }
    }

    function applyPreset(modelData) {
        themeTabRoot.currentPreset = modelData.name;
        themeTabRoot.useMatugen = modelData.isMatugen === true;

        let rawColors = (modelData.colors && modelData.colors.colors) ? modelData.colors.colors : (modelData.colors || {});
        let current = Object.assign({}, Config.getSetting("theme", themeTabRoot.defaultThemeSettings));
        current.activePreset = modelData.name;
        current.matugen = modelData.isMatugen === true;
        if (!modelData.isMatugen) {
            current.colors = rawColors;
        }
        themeTabRoot.themeSettings = current;

        Config.setSetting("theme", current);

        if (modelData.isMatugen) {
            let wp = themeTabRoot.currentWallpaperPath || Config.getSetting("wallpaper", "") || (Quickshell.env("HOME") + "/.cache/lucretia/wallpaper/current_wallpaper.path");
            if (typeof Matugen !== "undefined" && typeof Matugen.generate === "function") {
                Matugen.generate(wp, current.mode, current.schemeType);
            }
            if (typeof ThemeBackend !== "undefined") {
                ThemeBackend.applyMatugenColors();
            }
        } else {
            if (typeof ThemeBackend !== "undefined" && typeof ThemeBackend.applyColorObject === "function") {
                ThemeBackend.applyColorObject(rawColors);
            }
            if (typeof Matugen !== "undefined" && typeof Matugen.generateFromStatic === "function") {
                Matugen.generateFromStatic(rawColors, current.mode);
            }
        }
    }

    Component {
        id: presetDelegateComp
        Loader {
            id: delegateLoader
            asynchronous: true
            Layout.columnSpan: modelData.isDivider === true ? 3 : 1
            Layout.fillWidth: modelData.isDivider === true
            Layout.preferredWidth: modelData.isDivider === true ? -1 : themeTabRoot.tileWidth
            Layout.maximumWidth: modelData.isDivider === true ? -1 : themeTabRoot.tileWidth
            Layout.preferredHeight: modelData.isDivider === true ? rootObj.s(17) : rootObj.s(44)
            sourceComponent: modelData.isDivider === true ? dividerComp : tileComp
            property var themeData: modelData
            property int itemIndex: index
        }
    }

    Component {
        id: dividerComp
        Item {
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                height: 1
                color: Qt.alpha(ThemeBackend.surface1, 0.4)
            }
        }
    }

    Component {
        id: tileComp
        Rectangle {
            id: delegateContainer
            property var modelData: parent.themeData
            property int itemIndex: parent.itemIndex

            radius: ThemeBackend.borderRadius
            color: delegateContainer.baseC
            opacity: 1.0
            scale: (presetMouse.pressed ? 0.96 : (delegateContainer.isHovered ? 1.03 : 1.0)) * popScale

            property bool isSelected: themeTabRoot.currentPreset === modelData.name
            property real flashOpacity: 0.0
            property real popScale: 1.0

            property color baseC: themeTabRoot.getCardBase(modelData)
            property color textC: themeTabRoot.getCardText(modelData)

            HoverHandler {
                id: delegateHover
            }

            property bool isHovered: delegateHover.hovered

            Component.onCompleted: {
                popInTimer.start();
            }

            Timer {
                id: popInTimer
                interval: Math.min(delegateContainer.itemIndex * 10, 200)
                onTriggered: delegateContainer.opacity = 1.0
            }

            Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutQuint } }
            Behavior on scale { NumberAnimation { duration: 200; easing.type: Easing.OutQuint } }

            Loader {
                anchors.fill: parent
                active: modelData.isMatugen === true && themeTabRoot.currentWallpaperPath !== ""
                sourceComponent: Item {
                    anchors.fill: parent

                    Rectangle {
                        id: matugenMask
                        anchors.fill: parent
                        radius: ThemeBackend.borderRadius
                        color: "black"
                        visible: false
                        layer.enabled: true
                    }

                    Item {
                        id: matugenContent
                        anchors.fill: parent
                        visible: false
                        layer.enabled: true

                        Image {
                            id: matugenWall
                            anchors.fill: parent
                            source: themeTabRoot.isWallpaperVideo ? ("file://" + Caching.getCacheDir("wallpaper") + "/current_wallpaper.png?rev=" + themeTabRoot.wallpaperRevision) : ("file://" + themeTabRoot.currentWallpaperPath)
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            smooth: true
                            mipmap: true
                            cache: false
                            sourceSize.width: delegateContainer.width
                            sourceSize.height: delegateContainer.height
                        }

                        MultiEffect {
                            anchors.fill: parent
                            source: matugenWall
                            blurEnabled: true
                            blurMax: 4
                            blur: 0.4
                            colorizationColor: delegateContainer.baseC
                            colorization: 0.35
                            opacity: 0.85
                        }

                        Rectangle {
                            anchors.fill: parent
                            radius: ThemeBackend.borderRadius
                            gradient: Gradient {
                                GradientStop { position: 0.0; color: "transparent" }
                                GradientStop { position: 0.35; color: "transparent" }
                                GradientStop { position: 1.0; color: Qt.alpha(delegateContainer.baseC, 0.55) }
                            }
                        }
                    }

                    MultiEffect {
                        anchors.fill: parent
                        source: matugenContent
                        maskEnabled: true
                        maskSource: matugenMask
                    }
                }
            }

            Rectangle {
                anchors.fill: parent
                radius: ThemeBackend.borderRadius
                color: delegateContainer.textC
                opacity: delegateContainer.isSelected ? 0.15 : (delegateContainer.isHovered ? 0.08 : 0.0)
                Behavior on opacity { NumberAnimation { duration: 150 } }
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: rootObj.s(12)
                anchors.rightMargin: rootObj.s(12)
                spacing: rootObj.s(6)

                Text {
                    text: modelData.name
                    font.family: ThemeBackend.fontFamily
                    font.pixelSize: rootObj.s(11)
                    font.weight: delegateContainer.isSelected ? Font.Bold : Font.Medium
                    color: delegateContainer.textC
                    Layout.alignment: Qt.AlignVCenter
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                Item { Layout.fillWidth: true }

                Row {
                    Layout.alignment: Qt.AlignVCenter
                    spacing: rootObj.s(4)
                    opacity: (delegateContainer.isHovered && modelData.isCustom === true) ? 0.0 : 1.0
                    Behavior on opacity { NumberAnimation { duration: 150 } }

                    Repeater {
                        model: themeTabRoot.getCardDots(delegateContainer.modelData)
                        Rectangle {
                            width: rootObj.s(10)
                            height: rootObj.s(10)
                            radius: rootObj.s(5)
                            color: modelData
                        }
                    }
                }
            }

            Rectangle {
                anchors.fill: parent
                radius: ThemeBackend.borderRadius
                color: "#ffffff"
                opacity: delegateContainer.flashOpacity
                PropertyAnimation on opacity { id: btnFlashAnim; to: 0; duration: 350; easing.type: Easing.OutExpo }
            }

            Rectangle {
                anchors.fill: parent
                radius: ThemeBackend.borderRadius
                color: "transparent"
                border.color: delegateContainer.isSelected ? delegateContainer.textC : Qt.alpha(delegateContainer.textC, 0.2)
                border.width: delegateContainer.isSelected ? 2 : 1
                Behavior on border.color { ColorAnimation { duration: 150 } }
            }

            SequentialAnimation {
                id: btnPopAnim
                NumberAnimation { target: delegateContainer; property: "popScale"; to: 1.04; duration: 100; easing.type: Easing.OutQuad }
                NumberAnimation { target: delegateContainer; property: "popScale"; to: 1.0; duration: 350; easing.type: Easing.OutQuint }
            }

            MouseArea {
                id: presetMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    btnPopAnim.start();
                    delegateContainer.flashOpacity = 0.15;
                    btnFlashAnim.start();
                    if (typeof Sounds !== "undefined") {
                        Sounds.playSfx("reusables/clickbutton/click.wav");
                    }
                    themeTabRoot.applyPreset(delegateContainer.modelData);
                }
            }

            Loader {
                id: deleteBtnLoader
                z: 2
                anchors.right: parent.right
                anchors.rightMargin: rootObj.s(6)
                anchors.verticalCenter: parent.verticalCenter
                active: modelData.isCustom === true
                sourceComponent: Rectangle {
                    width: deleteText.implicitWidth + rootObj.s(14)
                    height: rootObj.s(26)
                    radius: ThemeBackend.borderRadius
                    color: deleteMa.containsMouse ? Qt.lighter(ThemeBackend.red, 1.15) : ThemeBackend.red
                    opacity: delegateContainer.isHovered ? 1.0 : 0.0

                    property real slideX: delegateContainer.isHovered ? 0 : rootObj.s(16)
                    transform: Translate { x: slideX }

                    Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutQuint } }
                    Behavior on slideX { NumberAnimation { duration: 220; easing.type: Easing.OutQuart } }
                    Behavior on color { ColorAnimation { duration: 150 } }

                    Text {
                        id: deleteText
                        anchors.centerIn: parent
                        text: I18n.t("guide.theme.delete_theme")
                        font.family: ThemeBackend.fontFamily
                        font.pixelSize: rootObj.s(11)
                        font.weight: Font.Medium
                        color: ThemeBackend.crust
                    }

                    MouseArea {
                        id: deleteMa
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            themeTabRoot.deleteCustomTheme(delegateContainer.modelData.name);
                        }
                    }
                }
            }
        }
    }

    ThemeEditor {
        id: themeEditorPopup
        rootObj: themeTabRoot.rootObj
        tileWidth: themeTabRoot.tileWidth
        onSaveRequested: function(themeObj) {
            themeTabRoot.saveCustomTheme(themeObj);
            themeTabRoot.applyPreset(themeObj);
        }
    }

    property var currentPreviewLoader: null

    Component {
        id: dynamicFontLoaderComp
        FontLoader {}
    }

    Timer {
        id: fontLoadDelay
        interval: 100
        property string targetPath: ""
        onTriggered: {
            if (themeTabRoot.currentPreviewLoader) {
                themeTabRoot.currentPreviewLoader.destroy();
                themeTabRoot.currentPreviewLoader = null;
            }

            if (targetPath !== "") {
                themeTabRoot.currentPreviewLoader = dynamicFontLoaderComp.createObject(themeTabRoot, { source: "file://" + targetPath });
            }

            fontPickerPopup.close();
        }
    }

    Process {
        id: fontInstallProcess
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                let out = this.text.trim();
                if (out !== "") {
                    let idx = out.indexOf('|');
                    if (idx !== -1) {
                        let fName = out.substring(0, idx).trim();
                        let fPath = out.substring(idx + 1).trim();

                        let mainQmlPath = Caching.mainQml;
                        if (mainQmlPath !== "") {
                            let escapeBash = function(str) { return String(str).replace(/(["\\$`])/g, '\\$1'); }
                            Quickshell.execDetached(["bash", "-c", "quickshell -p \"" + escapeBash(mainQmlPath) + "\" ipc call fonts rescan"]);
                        }

                        themeTabRoot.currentFontFamily = fName;
                        themeTabRoot.updateFontSetting();

                        if (themeTabRoot.availableFonts.indexOf(fName) === -1) {
                            let arr = themeTabRoot.availableFonts.slice();
                            arr.push(fName);
                            themeTabRoot.availableFonts = arr;
                        }

                        fontLoadDelay.targetPath = fPath;
                        fontLoadDelay.start();
                    }
                }
            }
        }
    }

    function installFont(filePath, fileName) {
        if (!filePath || filePath.trim() === "" || !fileName || fileName.trim() === "") {
            return;
        }

        let userFontsPath = Caching.stateDir ? (Caching.stateDir + "/fonts") : (Caching.home + "/.local/state/lucretia/fonts");
        let escapeBash = function(str) { return String(str).replace(/(["\\$`])/g, '\\$1'); };

        let script = 
            "D=\"" + escapeBash(userFontsPath) + "\"; " +
            "B=\"" + escapeBash(fileName) + "\"; " +
            "S=\"" + escapeBash(filePath) + "\"; " +
            "mkdir -p \"$D\"; " +
            "if [ ! -f \"$D/$B\" ]; then cp \"$S\" \"$D/$B\"; fi; " +
            "F=\"$D/$B\"; " +
            "FAM=$(fc-query -f \"%{family}\" \"$F\" 2>/dev/null | cut -d, -f1); " +
            "if [ -z \"$FAM\" ]; then FAM=$(basename \"$F\" | sed 's/\\.[^.]*$//'); fi; " +
            "STL=$(fc-query -f \"%{style}\" \"$F\" 2>/dev/null | cut -d, -f1); " +
            "if [ -n \"$STL\" ] && [ \"$STL\" != \"Regular\" ]; then " +
                "echo \"$FAM $STL|$F\"; " +
            "else " +
                "echo \"$FAM|$F\"; " +
            "fi;";

        fontInstallProcess.command = ["bash", "-c", script];
        fontInstallProcess.running = true;
    }

    FontPicker {
        id: fontPickerPopup
        rootObj: themeTabRoot.rootObj
        onFontSelected: function(filePath, fileName) {
            if (filePath && filePath.trim() !== "" && fileName && fileName.trim() !== "") {
                themeTabRoot.installFont(filePath, fileName);
            }
        }
    }

    Flickable {
        anchors.fill: parent
        anchors.topMargin: rootObj.s(4)
        anchors.leftMargin: rootObj.s(8)
        anchors.rightMargin: rootObj.s(8)
        anchors.bottomMargin: rootObj.s(4)
        contentHeight: settingsCol.implicitHeight
        contentWidth: width
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: settingsCol
            x: rootObj.s(6)
            width: parent.width - rootObj.s(12)
            spacing: 0

            Item {
                id: wpPreviewContainer
                Layout.alignment: Qt.AlignHCenter
                Layout.fillWidth: true
                Layout.preferredHeight: rootObj.s(220)
                Layout.topMargin: rootObj.s(6)
                Layout.bottomMargin: rootObj.s(10)

                Rectangle {
                    id: wpCardMask
                    anchors.fill: parent
                    radius: ThemeBackend.borderRadius
                    color: "black"
                    visible: false
                    layer.enabled: true
                }

                Item {
                    id: wpCardContent
                    anchors.fill: parent
                    visible: false
                    layer.enabled: true

                    Rectangle {
                        id: wpCardBg
                        anchors.fill: parent
                        radius: ThemeBackend.borderRadius
                        color: ThemeBackend.surface0
                    }

                    Image {
                        id: wpCardImage
                        anchors.fill: parent
                        source: themeTabRoot.isWallpaperVideo ? ("file://" + Caching.getCacheDir("wallpaper") + "/current_wallpaper.png?rev=" + themeTabRoot.wallpaperRevision) : (themeTabRoot.currentWallpaperPath ? "file://" + themeTabRoot.currentWallpaperPath : "")
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        smooth: true
                        mipmap: true
                        cache: false
                        visible: source !== ""
                    }

                    Rectangle {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        height: rootObj.s(64)
                        radius: ThemeBackend.borderRadius
                        gradient: Gradient {
                            GradientStop { position: 0.0; color: "transparent" }
                            GradientStop { position: 0.25; color: Qt.rgba(0, 0, 0, 0.35) }
                            GradientStop { position: 1.0; color: Qt.rgba(0, 0, 0, 0.8) }
                        }
                    }
                }

                MultiEffect {
                    anchors.fill: parent
                    source: wpCardContent
                    maskEnabled: true
                    maskSource: wpCardMask
                }

                IconButton {
                    id: videoIndicator
                    visible: themeTabRoot.isWallpaperVideo
                    anchors.centerIn: parent
                    size: rootObj.s(50)
                    cornerRadius: rootObj.s(16)
                    iconFontSize: rootObj.s(20)
                    buttonIcon: "󰐊"
                    accentColor: ThemeBackend.surface0
                    textColor: ThemeBackend.text
                    opacity: 1.0
                    enabled: false
                }

                RowLayout {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.margins: rootObj.s(12)
                    spacing: rootObj.s(12)

                    ClickButton {
                        id: wpSelectBtn
                        Layout.preferredHeight: rootObj.s(32)
                        cornerRadius: ThemeBackend.borderRadius
                        horizontalPadding: rootObj.s(14)
                        buttonIcon: "󰸉"
                        iconFontSize: rootObj.s(15)
                        buttonText: I18n.t("guide.theme.wallpaper.select_wallpaper")
                        textFontSize: rootObj.s(11)
                        accentColor: ThemeBackend.mauve
                        textColor: ThemeBackend.base
                        contentAlignment: Qt.AlignHCenter
                        onClicked: {
                            Quickshell.execDetached(["bash", Quickshell.env("HOME") + "/.config/niri/bin/qs_manager.sh", "toggle", "wallpaper"]);
                        }
                    }

                    Item { Layout.fillWidth: true }

                    MouseArea {
                        id: wpPathMa
                        Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                        implicitWidth: wpPathCol.implicitWidth
                        implicitHeight: wpPathCol.implicitHeight
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (themeTabRoot.currentWallpaperPath && themeTabRoot.currentWallpaperPath !== "") {
                                let escapeBash = function(str) { return String(str).replace(/(["\\$`])/g, '\\$1'); };
                                Quickshell.execDetached(["bash", "-c", "xdg-open \"$(dirname \"" + escapeBash(themeTabRoot.currentWallpaperPath) + "\")\""]);
                            }
                        }

                        ColumnLayout {
                            id: wpPathCol
                            anchors.right: parent.right
                            spacing: rootObj.s(1)

                            Text {
                                text: {
                                    if (!themeTabRoot.currentWallpaperPath) return "No Wallpaper Selected";
                                    let fn = themeTabRoot.currentWallpaperPath.split("/").pop();
                                    return fn || themeTabRoot.currentWallpaperPath;
                                }
                                font.family: ThemeBackend.fontFamily
                                font.pixelSize: rootObj.s(12)
                                font.weight: Font.Bold
                                color: "#ffffff"
                                Layout.alignment: Qt.AlignRight
                                elide: Text.ElideLeft
                                Layout.maximumWidth: rootObj.s(320)
                            }

                            Text {
                                text: themeTabRoot.currentWallpaperPath ? themeTabRoot.currentWallpaperPath.replace(Quickshell.env("HOME"), "~") : ""
                                font.family: ThemeBackend.fontFamily
                                font.pixelSize: rootObj.s(10)
                                color: Qt.rgba(1, 1, 1, 0.75)
                                Layout.alignment: Qt.AlignRight
                                elide: Text.ElideLeft
                                Layout.maximumWidth: rootObj.s(320)
                                visible: text !== ""
                            }
                        }
                    }
                }
            }

            Rectangle { Layout.fillWidth: true; height: 1; color: Qt.alpha(ThemeBackend.surface1, 0.4); Layout.topMargin: rootObj.s(5); Layout.bottomMargin: rootObj.s(5) }

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: rowSolidLayout.implicitHeight + rootObj.s(18)
                color: "transparent"

                RowLayout {
                    id: rowSolidLayout
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: rootObj.s(16)

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: rootObj.s(2)
                        Text { text: I18n.t("guide.theme.solid.title") || "Solid color"; font.family: ThemeBackend.fontFamily; font.pixelSize: rootObj.s(13); color: ThemeBackend.text }
                        Text { text: I18n.t("guide.theme.solid.desc") || "Use a single color as your wallpaper"; font.family: ThemeBackend.fontFamily; font.pixelSize: rootObj.s(11); color: ThemeBackend.subtext0 }
                    }

                    RowLayout {
                        Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                        spacing: rootObj.s(6)

                        GridLayout {
                            columns: 12
                            rowSpacing: rootObj.s(6)
                            columnSpacing: rootObj.s(6)

                        Repeater {
                            model: themeTabRoot.solidColorPresets
                            delegate: Rectangle {
                                id: swatch
                                required property string modelData
                                Layout.preferredWidth: rootObj.s(22)
                                Layout.preferredHeight: rootObj.s(22)
                                radius: rootObj.s(6)
                                color: modelData
                                border.width: themeTabRoot.appliedSolidHex === modelData ? 2 : 1
                                border.color: themeTabRoot.appliedSolidHex === modelData ? ThemeBackend.mauve : Qt.alpha(ThemeBackend.surface2, 0.7)
                                scale: swatchMa.pressed ? 0.92 : (swatchMa.containsMouse ? 1.1 : 1.0)
                                Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutQuint } }

                                MouseArea {
                                    id: swatchMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        if (typeof Sounds !== "undefined") Sounds.playSfx("reusables/clickbutton/click.wav");
                                        themeTabRoot.applySolidColor(swatch.modelData);
                                    }
                                }

                                ToolTip.visible: swatchMa.containsMouse
                                ToolTip.text: modelData
                                ToolTip.delay: 500
                            }
                        }
                        }

                        Rectangle {
                            Layout.preferredWidth: 1
                            Layout.preferredHeight: rootObj.s(20)
                            Layout.leftMargin: rootObj.s(4)
                            Layout.rightMargin: rootObj.s(4)
                            color: Qt.alpha(ThemeBackend.surface1, 0.6)
                        }

                        Rectangle {
                            id: customChip
                            Layout.preferredWidth: rootObj.s(24)
                            Layout.preferredHeight: rootObj.s(24)
                            radius: rootObj.s(6)
                            property string parsed: themeTabRoot.normalizeHexColor(themeTabRoot.customSolidHex)
                            color: parsed !== "" ? parsed : "transparent"
                            border.width: parsed !== "" && themeTabRoot.appliedSolidHex === parsed ? 2 : 1
                            border.color: parsed !== "" && themeTabRoot.appliedSolidHex === parsed ? ThemeBackend.mauve : Qt.alpha(ThemeBackend.surface2, 0.7)

                            Text {
                                anchors.centerIn: parent
                                text: "#"
                                visible: customChip.parsed === ""
                                font.family: ThemeBackend.fontFamily
                                font.pixelSize: rootObj.s(11)
                                color: ThemeBackend.subtext0
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (customChip.parsed !== "") {
                                        if (typeof Sounds !== "undefined") Sounds.playSfx("reusables/clickbutton/click.wav");
                                        themeTabRoot.applySolidColor(customChip.parsed);
                                    }
                                }
                            }
                        }

                        Input {
                            id: solidHexInput
                            Layout.alignment: Qt.AlignVCenter
                            implicitWidth: rootObj.s(96)
                            placeholderText: "#RRGGBB"
                            baseColor: ThemeBackend.surface0
                            accentColor: ThemeBackend.mauve
                            textColor: ThemeBackend.text
                            subTextColor: ThemeBackend.subtext0
                            borderColor: Qt.alpha(ThemeBackend.surface2, 0.6)
                            cornerRadius: ThemeBackend.borderRadius
                            fontPixelSize: rootObj.s(11)
                            charSpacing: 1
                            onTextEdited: newText => themeTabRoot.customSolidHex = newText
                            onAccepted: finalText => {
                                let h = themeTabRoot.normalizeHexColor(finalText);
                                if (h !== "") themeTabRoot.applySolidColor(h);
                            }
                        }
                    }
                }
            }

            Rectangle { Layout.fillWidth: true; height: 1; color: Qt.alpha(ThemeBackend.surface1, 0.4); Layout.topMargin: rootObj.s(5); Layout.bottomMargin: rootObj.s(5) }

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: rowWpDirLayout.implicitHeight + rootObj.s(18)
                color: "transparent"

                RowLayout {
                    id: rowWpDirLayout
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: rootObj.s(16)

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: rootObj.s(2)
                        Text {
                            text: I18n.t("guide.theme.wallpaper.title") || "Wallpaper Directory"
                            font.family: ThemeBackend.fontFamily
                            font.pixelSize: rootObj.s(13)
                            color: ThemeBackend.text
                        }
                        Text {
                            text: I18n.t("guide.theme.wallpaper.desc") || "Directory to search for wallpapers"
                            font.family: ThemeBackend.fontFamily
                            font.pixelSize: rootObj.s(11)
                            color: ThemeBackend.subtext0
                        }
                    }

                    RowLayout {
                        Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                        spacing: rootObj.s(8)

                        IconButton {
                            Layout.preferredWidth: rootObj.s(32)
                            Layout.preferredHeight: rootObj.s(32)
                            Layout.alignment: Qt.AlignVCenter
                            cornerRadius: rootObj.s(6)
                            buttonIcon: "󰉋"
                            iconOffsetX: -2
                            iconFontSize: rootObj.s(14)
                            accentColor: ThemeBackend.surface0
                            textColor: isHoveredOrHighlighted ? ThemeBackend.text : ThemeBackend.overlay2
                            onClicked: {
                                if (themeTabRoot.currentWallpaperDir && themeTabRoot.currentWallpaperDir !== "") {
                                    let escapeBash = function(str) { return String(str).replace(/(["\\$`])/g, '\\$1'); };
                                    Quickshell.execDetached(["bash", "-c", "mkdir -p \"" + escapeBash(themeTabRoot.currentWallpaperDir) + "\" && xdg-open \"" + escapeBash(themeTabRoot.currentWallpaperDir) + "\""]);
                                }
                            }
                        }

                        Dropdown {
                            id: wpDirDropdown
                            Layout.preferredWidth: rootObj.s(260)
                            Layout.preferredHeight: rootObj.s(32)
                            Layout.alignment: Qt.AlignVCenter
                            options: themeTabRoot.availableWallpaperDirs
                            isPathSelector: true
                            fuzzySearch: true
                            currentIndex: options.indexOf(themeTabRoot.currentWallpaperDir) >= 0 ? options.indexOf(themeTabRoot.currentWallpaperDir) : 0
                            placeholderText: I18n.t("guide.theme.wallpaper.select_dir") || "Select directory..."
                            fontFamily: ThemeBackend.fontFamily
                            accentColor: ThemeBackend.mauve
                            baseColor: ThemeBackend.surface0
                            hoverColor: ThemeBackend.surface1
                            dropdownColor: ThemeBackend.surface0
                            borderColor: Qt.alpha(ThemeBackend.surface2, 0.6)
                            textColor: ThemeBackend.text
                            activeTextColor: ThemeBackend.crust
                            cornerRadius: ThemeBackend.borderRadius
                            fontPixelSize: rootObj.s(11)
                            onValueChanged: function(index, value) {
                                themeTabRoot.currentWallpaperDir = value;
                                themeTabRoot.updateWallpaperDirSetting();
                            }
                            onSelected: function(index, value) {
                                themeTabRoot.currentWallpaperDir = value;
                                themeTabRoot.updateWallpaperDirSetting();
                            }
                            onClicked: {
                                wallpaperDirScanner.running = false;
                                wallpaperDirScanner.running = true;
                            }
                        }
                    }
                }
            }

            Rectangle { Layout.fillWidth: true; height: 1; color: Qt.alpha(ThemeBackend.surface1, 0.4); Layout.topMargin: rootObj.s(5); Layout.bottomMargin: rootObj.s(5) }

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: row0Layout.implicitHeight + rootObj.s(18)
                color: "transparent"

                RowLayout {
                    id: row0Layout
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: rootObj.s(16)

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: rootObj.s(2)
                        Text { text: I18n.t("guide.theme.font.title"); font.family: ThemeBackend.fontFamily; font.pixelSize: rootObj.s(13); color: ThemeBackend.text }
                        Text { text: I18n.t("guide.theme.font.desc"); font.family: ThemeBackend.fontFamily; font.pixelSize: rootObj.s(11); color: ThemeBackend.subtext0 }
                    }

                    RowLayout {
                        Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                        spacing: rootObj.s(8)

                        IconButton {
                            Layout.preferredWidth: rootObj.s(32)
                            Layout.preferredHeight: rootObj.s(32)
                            Layout.alignment: Qt.AlignVCenter
                            cornerRadius: rootObj.s(6)
                            buttonIcon: "󰉋"
                            iconOffsetX: -2
                            iconFontSize: rootObj.s(14)
                            accentColor: ThemeBackend.surface0
                            textColor: isHoveredOrHighlighted ? ThemeBackend.text : ThemeBackend.overlay2
                            onClicked: {
                                let userFontsPath = Caching.stateDir ? (Caching.stateDir + "/fonts") : (Caching.home + "/.local/state/lucretia/fonts");
                                let escapeBash = function(str) { return String(str).replace(/(["\\$`])/g, '\\$1'); };
                                Quickshell.execDetached(["bash", "-c", "mkdir -p \"" + escapeBash(userFontsPath) + "\" && xdg-open \"" + escapeBash(userFontsPath) + "\""]);
                            }
                        }

                        IconButton {
                            Layout.preferredWidth: rootObj.s(32)
                            Layout.preferredHeight: rootObj.s(32)
                            Layout.alignment: Qt.AlignVCenter
                            cornerRadius: rootObj.s(6)
                            buttonIcon: "󰐕"
                            iconFontSize: rootObj.s(14)
                            accentColor: ThemeBackend.surface0
                            textColor: isHoveredOrHighlighted ? ThemeBackend.text : ThemeBackend.overlay2
                            onClicked: fontPickerPopup.openPicker()
                        }

                        Dropdown {
                            id: fontDropdown
                            Layout.preferredWidth: rootObj.s(220)
                            Layout.preferredHeight: rootObj.s(32)
                            Layout.alignment: Qt.AlignVCenter
                            options: themeTabRoot.availableFonts
                            currentIndex: options.indexOf(themeTabRoot.currentFontFamily) >= 0 ? options.indexOf(themeTabRoot.currentFontFamily) : 0
                            placeholderText: I18n.t("guide.theme.font.select")
                            fontFamily: ThemeBackend.fontFamily
                            useOptionAsFontFamily: true
                            accentColor: ThemeBackend.mauve
                            baseColor: ThemeBackend.surface0
                            hoverColor: ThemeBackend.surface1
                            dropdownColor: ThemeBackend.surface0
                            borderColor: Qt.alpha(ThemeBackend.surface2, 0.6)
                            textColor: ThemeBackend.text
                            activeTextColor: ThemeBackend.crust
                            cornerRadius: ThemeBackend.borderRadius
                            fontPixelSize: rootObj.s(11)
                            onValueChanged: function(index, value) {
                                themeTabRoot.currentFontFamily = value;
                                themeTabRoot.updateFontSetting();
                            }
                            onClicked: {
                                themeTabRoot.loadAvailableFonts();
                            }
                        }
                    }
                }
            }

            Rectangle { Layout.fillWidth: true; height: 1; color: Qt.alpha(ThemeBackend.surface1, 0.4); Layout.topMargin: rootObj.s(5); Layout.bottomMargin: rootObj.s(5) }

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: rowRadLayout.implicitHeight + rootObj.s(18)
                color: "transparent"

                RowLayout {
                    id: rowRadLayout
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: rootObj.s(16)

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: rootObj.s(2)
                        Text { text: I18n.t("guide.theme.radius.title"); font.family: ThemeBackend.fontFamily; font.pixelSize: rootObj.s(13); color: ThemeBackend.text }
                        Text { text: I18n.t("guide.theme.radius.desc"); font.family: ThemeBackend.fontFamily; font.pixelSize: rootObj.s(11); color: ThemeBackend.subtext0 }
                    }

                    RowLayout {
                        Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                        spacing: rootObj.s(12)

                        Draggable {
                            id: radiusSlider
                            implicitWidth: rootObj.s(220)
                            implicitHeight: rootObj.s(18)
                            from: 0
                            to: 64
                            stepSize: 1
                            defaultValue: ThemeBackend.borderRadius
                            showValueBubble: true
                            valueFormatter: function(v) { return Math.round(v) + "px" }
                            value: themeTabRoot.currentBorderRadius
                            backgroundColor: ThemeBackend.surface0
                            accentColor: ThemeBackend.mauve
                            handleColor: ThemeBackend.text
                            handleBorderColor: ThemeBackend.mantle
                            onMoved: function(val) {
                                let snapped = themeTabRoot.getSnappedRadius(val);
                                if (themeTabRoot.currentBorderRadius !== snapped) {
                                    themeTabRoot.currentBorderRadius = snapped;
                                    borderRadiusDebounceTimer.restart();
                                }
                            }
                            onDragFinished: {
                                borderRadiusDebounceTimer.stop();
                                themeTabRoot.updateBorderRadiusSetting();
                            }
                        }
                    }
                }
            }

            Rectangle { Layout.fillWidth: true; height: 1; color: Qt.alpha(ThemeBackend.surface1, 0.4); Layout.topMargin: rootObj.s(5); Layout.bottomMargin: rootObj.s(5) }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: rootObj.s(14)

                RowLayout {
                    Layout.fillWidth: true
                    spacing: rootObj.s(12)

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: rootObj.s(2)
                        Text {
                            text: I18n.t("guide.theme.colors.title")
                            font.family: ThemeBackend.fontFamily
                            font.pixelSize: rootObj.s(13)
                            color: ThemeBackend.text
                        }
                        Text {
                            text: I18n.t("guide.theme.colors.desc")
                            font.family: ThemeBackend.fontFamily
                            font.pixelSize: rootObj.s(11)
                            color: ThemeBackend.subtext0
                            Layout.fillWidth: true
                            wrapMode: Text.WordWrap
                        }
                    }

                    Input {
                        id: themeSearchInput
                        Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                        implicitWidth: rootObj.s(180)
                        placeholderText: I18n.t("guide.theme.colors.search")
                        baseColor: ThemeBackend.surface0
                        accentColor: ThemeBackend.mauve
                        textColor: ThemeBackend.text
                        subTextColor: ThemeBackend.subtext0
                        borderColor: Qt.alpha(ThemeBackend.surface2, 0.6)
                        cornerRadius: ThemeBackend.borderRadius
                        fontPixelSize: rootObj.s(11)
                        charSpacing: 1
                        onTextEdited: newText => themeTabRoot.themeSearchText = newText
                    }
                }

                GridLayout {
                    Layout.fillWidth: true
                    columns: 3
                    rowSpacing: rootObj.s(10)
                    columnSpacing: rootObj.s(10)

                    Rectangle {
                        id: addTile
                        Layout.preferredWidth: themeTabRoot.tileWidth
                        Layout.maximumWidth: themeTabRoot.tileWidth
                        Layout.preferredHeight: rootObj.s(44)
                        radius: ThemeBackend.borderRadius
                        color: "transparent"
                        border.width: 1.5
                        border.color: Qt.alpha(ThemeBackend.subtext0, addMa.containsMouse ? 0.55 : 0.3)
                        Behavior on border.color { ColorAnimation { duration: 150 } }

                        scale: addMa.pressed ? 0.96 : (addMa.containsMouse ? 1.03 : 1.0)
                        Behavior on scale { NumberAnimation { duration: 250; easing.type: Easing.OutQuint } }

                        Text {
                            anchors.centerIn: parent
                            text: "󰐕"
                            font.family: "Iosevka Nerd Font"
                            font.pixelSize: rootObj.s(16)
                            color: Qt.alpha(ThemeBackend.text, addMa.containsMouse ? 1.0 : 0.65)
                            Behavior on color { ColorAnimation { duration: 150 } }
                        }

                        MouseArea {
                            id: addMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (typeof Sounds !== "undefined") Sounds.playSfx("reusables/clickbutton/click.wav");
                                themeEditorPopup.openForNew();
                            }
                        }
                    }

                    Repeater {
                        model: themeTabRoot.filteredUserPresets
                        delegate: presetDelegateComp
                    }

                    Repeater {
                        model: themeTabRoot.filteredSystemPresets
                        delegate: presetDelegateComp
                    }
                }
            }
        }
    }
}
