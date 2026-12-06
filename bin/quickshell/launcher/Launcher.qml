import QtQuick
import QtQuick.Window
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Shapes
import Quickshell
import Quickshell.Wayland
import Quickshell.Io
import "../"
import "../reusables"
import "../WindowRegistry.js" as WindowRegistry

PanelWindow {
    id: launcherWindow

    screen: LauncherController.screen

    WlrLayershell.namespace: "qs-applauncher"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: launcherWindow.isVisible ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    focusable: launcherWindow.isVisible
    exclusionMode: ExclusionMode.Ignore
    color: "transparent"

    mask: Region {
        item: launcherWindow.isVisible ? maskFull : ((container.animProgress > 0.001) ? maskBoundary : null)
    }

    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }

    function s(val) {
        return (typeof Scaler !== "undefined" && Scaler.s) ? Scaler.s(val) : val;
    }

    function closeLauncher() {
        LauncherController.hide();
    }

    property bool isVisible: LauncherController.isVisible
    property int configRevision: 0
    property bool isComponentReady: false

    Connections {
        target: (typeof Config !== "undefined") ? Config : null
        function onSettingsLoaded() {
            if (isComponentReady && isVisible) {
                LauncherController.hide();
            }
            launcherWindow.configRevision++;
        }
    }

    Connections {
        target: (typeof I18n !== "undefined") ? I18n : null
        function onLanguageChanged() {
            launcherWindow.loadApps();
            launcherWindow.executeFilter(searchInput.text);
        }
    }

    Connections {
        target: (typeof DesktopEntries !== "undefined" && DesktopEntries.applications) ? DesktopEntries.applications : null
        function onValuesChanged() {
            launcherWindow.loadApps();
            launcherWindow.executeFilter(searchInput.text);
        }
    }

    Component.onCompleted: {
        isComponentReady = true;
        loadApps();
        executeFilter("");
        if (isVisible) {
            if (launcherWindow.smartRanking && launcherWindow.rankCliKnown) {
                rankFetcher.running = false;
                rankFetcher.running = true;
            }
            launcherWindow.grabInputFocus();
            focusTimer.restart();
            focusRetryTimer.restart();
            focusFinalTimer.restart();
        }
    }

    property var defaultLauncherSettings: ({
        "position": "top",
        "width": 600,
        "itemCount": 6,
        "terminalCommand": "kitty -e",
        "smartRanking": true
    })

    property var rawLauncherSettings: {
        let dummy = configRevision;
        if (typeof Config !== "undefined" && Config.rawSettings && Config.rawSettings.launcher) {
            return Config.rawSettings.launcher;
        }
        if (typeof Config !== "undefined" && typeof Config.getSetting === "function") {
            return Config.getSetting("launcher", defaultLauncherSettings);
        }
        return defaultLauncherSettings;
    }

    property string launcherPosition: (rawLauncherSettings && rawLauncherSettings.position !== undefined) ? rawLauncherSettings.position : "top"
    property real customWidth: (rawLauncherSettings && rawLauncherSettings.width !== undefined && !isNaN(rawLauncherSettings.width) && rawLauncherSettings.width > 0) ? rawLauncherSettings.width : 600
    property int customItemCount: (rawLauncherSettings && rawLauncherSettings.itemCount !== undefined && !isNaN(rawLauncherSettings.itemCount) && rawLauncherSettings.itemCount > 0) ? rawLauncherSettings.itemCount : 6
    property string terminalCommand: (rawLauncherSettings && rawLauncherSettings.terminalCommand !== undefined) ? rawLauncherSettings.terminalCommand : "kitty -e"
    property bool smartRanking: (rawLauncherSettings && rawLauncherSettings.smartRanking !== undefined) ? rawLauncherSettings.smartRanking : true

    onSmartRankingChanged: {
        loadApps();
        executeFilter(searchInput.text);
    }

    property string barStyle: {
        let dummy = configRevision;
        if (typeof Config === "undefined" || !Config.rawSettings || !Config.rawSettings.bar) return "modular";
        let s = Config.rawSettings.bar.style;
        if (typeof s === "string") return s;
        if (s && typeof s === "object") {
            if (s.fill || s.mode === "fill") return "fill";
            if (s.solid || s.mode === "solid") return "solid";
        }
        return "modular";
    }

    property string barPosition: {
        let dummy = configRevision;
        if (typeof Config === "undefined" || !Config.rawSettings || !Config.rawSettings.bar) return "top";
        return Config.rawSettings.bar.position || "top";
    }

    property real barHeight: {
        let dummy = configRevision;
        return (typeof Config !== "undefined" && Config.rawSettings && Config.rawSettings.bar && Config.rawSettings.bar.height) ? s(Config.rawSettings.bar.height) : s(40);
    }

    property bool isBarSolid: barStyle === "solid" || barStyle === "fill"
    property bool barMatchesLauncher: isBarSolid && (attachEdge === barPosition)

    property string attachEdge: launcherPosition

    onAttachEdgeChanged: {
        if (isComponentReady && isVisible) {
            LauncherController.hide();
        }
    }

    onBarStyleChanged: {
        if (isComponentReady && isVisible) {
            LauncherController.hide();
        }
    }

    onBarPositionChanged: {
        if (isComponentReady && isVisible) {
            LauncherController.hide();
        }
    }

    property bool isSideAttached: attachEdge === "left" || attachEdge === "right"

    property real cornerRadius: ThemeBackend.borderRadius <= 16 ? ThemeBackend.borderRadius * 2 : Math.min(32, 32 - 16 * Math.exp(-(ThemeBackend.borderRadius - 16) / 12))
    property real outerCornerRadius: cornerRadius

    property real baseLauncherWidth: s(customWidth)
    property real baseLauncherHeight: s(70) + (customItemCount * s(48))

    visible: isVisible || container.animProgress > 0.001

    property var allApps: []
    property var usageRanks: ({ "focus": {}, "launch": {}, "context": {} })
    property bool isKeyboardNav: false
    property string pendingQuery: ""

    function grabInputFocus() {
        searchInput.forceActiveFocus();
        if (typeof searchInput.forceInputFocus === "function") {
            searchInput.forceInputFocus();
        }
    }

    // -------------------------------------------------------------------------
    // SETTINGS (Favorites & Hidden Apps)
    // -------------------------------------------------------------------------
    property var currentSettings: ({ favorites: [], hidden: [] })

    FileView {
        id: settingsFile
        path: Quickshell.env("HOME") + "/.cache/applauncher_settings.json"
        onTextChanged: launcherWindow.loadSettings()
        onLoaded: launcherWindow.loadSettings()
    }

    function loadSettings() {
        settingsFile.reload();
        let txt = settingsFile.text();
        if (!txt || txt.trim().length === 0) {
            launcherWindow.currentSettings = { favorites: [], hidden: [] };
            return;
        }
        try {
            let s = JSON.parse(txt.trim());
            launcherWindow.currentSettings = {
                favorites: Array.isArray(s.favorites) ? s.favorites : [],
                hidden: Array.isArray(s.hidden) ? s.hidden : []
            };
        } catch(e) {
            launcherWindow.currentSettings = { favorites: [], hidden: [] };
        }
        launcherWindow.loadApps();
        launcherWindow.executeFilter(searchInput.text);
    }

    function saveSettings(s, targetId, targetName) {
        launcherWindow.currentSettings = s;
        let path = Quickshell.env("HOME") + "/.cache/applauncher_settings.json";
        let data = JSON.stringify(s);
        let escaped = data.replace(/\\/g, "\\\\").replace(/'/g, "'\\''");
        Quickshell.execDetached(["bash", "-c",
            "printf '%s' '" + escaped + "' > " + path + ".tmp && mv " + path + ".tmp " + path]);
        launcherWindow.loadApps();
        launcherWindow.executeFilter(searchInput ? searchInput.text : "", targetId, targetName);
    }

    function toggleFavorite(desktopId, appName) {
        let s = launcherWindow.currentSettings || { favorites: [], hidden: [] };
        let favs = (s.favorites || []).slice();
        let id = desktopId || "";
        let name = appName || "";
        if (!id && !name) return;

        let hasId = id && favs.indexOf(id) !== -1;
        let hasName = name && favs.indexOf(name) !== -1;

        if (hasId || hasName) {
            favs = favs.filter(function(x) { return x !== id && x !== name; });
        } else {
            favs.push(name || id);
        }
        saveSettings({ favorites: favs, hidden: s.hidden || [] }, id, name);
    }

    function toggleHidden(desktopId, appName) {
        let s = launcherWindow.currentSettings || { favorites: [], hidden: [] };
        let hid = (s.hidden || []).slice();
        let id = desktopId || "";
        let name = appName || "";
        if (!id && !name) return;

        let hasId = id && hid.indexOf(id) !== -1;
        let hasName = name && hid.indexOf(name) !== -1;

        if (hasId || hasName) {
            hid = hid.filter(function(x) { return x !== id && x !== name; });
        } else {
            hid.push(name || id);
        }
        saveSettings({ favorites: s.favorites || [], hidden: hid }, id, name);
    }

    // -------------------------------------------------------------------------
    // TOOLS (Translator, Dictionary, Files & Process Killer)
    // -------------------------------------------------------------------------
    property string toolMode: ""
    property string toolResult: ""
    property var toolItems: []
    property bool toolLoading: false
    property string activeToolQuery: ""

    function shortenPath(p) {
        let home = Quickshell.env("HOME") || "";
        if (home && p && p.startsWith(home)) {
            return "~" + p.substring(home.length);
        }
        return p || "";
    }

    function getFileFontIcon(ext, isDir) {
        if (isDir) return "󰉋";
        let e = (ext || "").toLowerCase();
        if (["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp"].indexOf(e) !== -1) return "󰈟";
        if (["mp4", "mkv", "webm", "avi", "mov"].indexOf(e) !== -1) return "󰈫";
        if (["mp3", "flac", "wav", "m4a", "ogg", "opus"].indexOf(e) !== -1) return "󰎆";
        if (["c", "cpp", "h", "hpp", "rs", "go", "py", "js", "ts", "qml", "sh", "json", "html", "css", "kdl"].indexOf(e) !== -1) return "󰈮";
        if (["pdf", "doc", "docx", "odt", "txt", "md"].indexOf(e) !== -1) return "󰈦";
        if (["zip", "tar", "gz", "7z", "rar", "xz", "bz2"].indexOf(e) !== -1) return "󰛫";
        return "󰈔";
    }

    function getLangCode(lang) {
        if (!lang) return "vi";
        let map = {
            "vi": "vi", "viet": "vi", "vietnamese": "vi", "tieng viet": "vi",
            "en": "en", "english": "en", "anh": "en",
            "sp": "es", "es": "es", "spanish": "es",
            "fr": "fr", "french": "fr", "phap": "fr",
            "de": "de", "german": "de", "duc": "de",
            "ja": "ja", "jp": "ja", "japanese": "ja",
            "ko": "ko", "kr": "ko", "korean": "ko",
            "zh": "zh", "cn": "zh", "chinese": "zh", "trung": "zh",
            "it": "it", "italian": "it",
            "pt": "pt", "portuguese": "pt",
            "ru": "ru", "russian": "ru", "nga": "ru",
            "ar": "ar", "arabic": "ar",
            "th": "th", "thai": "th"
        };
        return map[lang.toLowerCase().trim()] || lang.toLowerCase().trim();
    }

    Timer {
        id: toolDebounceTimer
        interval: 350
        repeat: false
        property string pendingMode: ""
        property string pendingQuery: ""
        property string pendingExtra: ""
        onTriggered: {
            toolFetcherProc.mode = pendingMode;
            toolFetcherProc.query = pendingQuery;
            toolFetcherProc.extra = pendingExtra;
            toolFetcherProc.running = false;
            toolFetcherProc.running = true;
        }
    }

    Process {
        id: toolFetcherProc
        property string mode: ""
        property string query: ""
        property string extra: ""
        command: [
            Caching.qsDir + "/applauncher/tools_fetcher",
            mode,
            query,
            extra
        ]
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    let data = JSON.parse(this.text.trim());
                    if (data.items !== undefined && Array.isArray(data.items)) {
                        launcherWindow.toolItems = data.items;
                        launcherWindow.toolResult = "";
                    } else {
                        launcherWindow.toolItems = [];
                        launcherWindow.toolResult = data.result || "No result";
                    }
                    launcherWindow.toolLoading = false;
                    launcherWindow.executeFilter(searchInput.text);
                } catch(e) {
                    launcherWindow.toolItems = [];
                    launcherWindow.toolResult = "No result or error.";
                    launcherWindow.toolLoading = false;
                    launcherWindow.executeFilter(searchInput.text);
                }
            }
        }
    }

    Process {
        id: rankFetcher
        running: false
        command: launcherWindow.rankCliKnown ? launcherWindow.rankCommand("rank") : []

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    if (this.text && this.text.trim().length > 0) {
                        launcherWindow.usageRanks = JSON.parse(this.text);
                        launcherWindow.loadApps();
                        executeFilter(searchInput.text);
                    }
                } catch(e) {}
            }
        }
    }

    Timer {
        id: focusTimer
        interval: 30
        repeat: false
        onTriggered: {
            launcherWindow.grabInputFocus();
        }
    }

    Timer {
        id: focusRetryTimer
        interval: 120
        repeat: false
        onTriggered: {
            launcherWindow.grabInputFocus();
        }
    }

    Timer {
        id: focusFinalTimer
        interval: 250
        repeat: false
        onTriggered: {
            launcherWindow.grabInputFocus();
        }
    }

    Timer {
        id: keyboardNavTimer
        interval: 500
        repeat: false
        onTriggered: {
            launcherWindow.isKeyboardNav = false;
        }
    }

    Timer {
        id: filterDebounceTimer
        interval: 60
        repeat: false
        onTriggered: {
            executeFilter(launcherWindow.pendingQuery);
        }
    }

    onIsVisibleChanged: {
        if (isVisible) {
            searchInput.clear();
            filterDebounceTimer.stop();
            loadSettings();
            if (launcherWindow.smartRanking && launcherWindow.rankCliKnown) {
                rankFetcher.running = false;
                rankFetcher.running = true;
            }
            launcherWindow.grabInputFocus();
            focusTimer.restart();
            focusRetryTimer.restart();
            focusFinalTimer.restart();
        } else {
            filterDebounceTimer.stop();
            focusTimer.stop();
            focusRetryTimer.stop();
            focusFinalTimer.stop();
            keyboardNavTimer.stop();
        }
    }

    function normalizeDecimalCommas(expr) {
        let out = "";
        let parens = [];
        for (let i = 0; i < expr.length; i++) {
            let ch = expr[i];
            if (ch === "(") {
                parens.push({ isPow: /pow\s*$/i.test(expr.substring(0, i)), commas: 0 });
            } else if (ch === ")") {
                parens.pop();
            } else if (ch === ",") {
                let top = parens.length > 0 ? parens[parens.length - 1] : null;
                if (top && top.isPow) {
                    if (++top.commas > 1) return null;
                    out += ch;
                    continue;
                }
                if (/\d/.test(expr[i - 1] || "") && /\d/.test(expr[i + 1] || "")) {
                    out += ".";
                    continue;
                }
                return null;
            }
            out += ch;
        }
        return out;
    }

    function evaluateMath(expr) {
        if (!expr) return null;
        let trimmed = expr.trim();
        if (trimmed.length === 0 || trimmed.startsWith(">")) return null;

        let normalized = normalizeDecimalCommas(trimmed);
        if (normalized === null) return null;

        let parsed = normalized
            .replace(/×/g, "*")
            .replace(/÷/g, "/")
            .replace(/\bpi\b/gi, "Math.PI")
            .replace(/\be\b/gi, "Math.E")
            .replace(/\bsqrt\b/gi, "Math.sqrt")
            .replace(/\bsin\b/gi, "Math.sin")
            .replace(/\bcos\b/gi, "Math.cos")
            .replace(/\btan\b/gi, "Math.tan")
            .replace(/\babs\b/gi, "Math.abs")
            .replace(/\blog\b/gi, "Math.log")
            .replace(/\bpow\b/gi, "Math.pow")
            .replace(/\^/g, "**");

        let testStr = parsed.replace(/Math\.(PI|E|sqrt|sin|cos|tan|abs|log|pow)/g, "");
        if (!/^[\d\s\+\-\*\/\%\(\)\.\,]+$/.test(testStr)) {
            return null;
        }

        if (!/[\+\-\*\/\%\^]/.test(trimmed) && !/\b(sqrt|sin|cos|tan|abs|log|pow|pi|e)\b/i.test(trimmed)) {
            return null;
        }

        try {
            let res = Function('"use strict"; return (' + parsed + ')')();
            if (typeof res === "number" && !isNaN(res) && isFinite(res)) {
                return Number(Math.round(res * 1e12) / 1e12).toString();
            }
        } catch (e) {
            return null;
        }
        return null;
    }

    function loadApps() {
        let arr = [];
        let favSet = new Set((launcherWindow.currentSettings && launcherWindow.currentSettings.favorites) || []);
        let hidSet = new Set((launcherWindow.currentSettings && launcherWindow.currentSettings.hidden) || []);

        if (typeof DesktopEntries !== "undefined" && DesktopEntries.applications && DesktopEntries.applications.values) {
            let entries = DesktopEntries.applications.values;
            for (let i = 0; i < entries.length; i++) {
                let e = entries[i];
                if (e.noDisplay) continue;

                let isFav = favSet.has(e.id) || favSet.has(e.name);
                let isHid = hidSet.has(e.id) || hidSet.has(e.name);
                let score = 0;
                if (launcherWindow.smartRanking) {
                    let wmclassLower = (e.startupClass || "").toLowerCase();
                    let baseName = (e.id || "").toLowerCase().replace(".desktop", "");
                    let appNameLower = (e.name || "").toLowerCase();

                    let f_score = (usageRanks && usageRanks.focus && usageRanks.focus[wmclassLower]) || 0;
                    if (f_score === 0) f_score = (usageRanks && usageRanks.focus && usageRanks.focus[baseName]) || 0;
                    if (f_score === 0) f_score = (usageRanks && usageRanks.focus && usageRanks.focus[appNameLower]) || 0;

                    let l_score = (usageRanks && usageRanks.launch && usageRanks.launch[e.name]) || 0;

                    let c_score = (usageRanks && usageRanks.context && usageRanks.context[wmclassLower]) || 0;
                    if (c_score === 0) c_score = (usageRanks && usageRanks.context && usageRanks.context[baseName]) || 0;
                    if (c_score === 0) c_score = (usageRanks && usageRanks.context && usageRanks.context[appNameLower]) || 0;

                    score = f_score + l_score + (0.5 * c_score);
                }

                if (isFav) {
                    score += 5000000;
                }

                arr.push({
                    name: e.name,
                    description: e.comment || "",
                    desktop_id: e.id,
                    icon: e.icon || "",
                    fontIcon: "",
                    score: score,
                    isCommand: false,
                    command: "",
                    isCalc: false,
                    calcResult: "",
                    isTool: false,
                    toolResult: "",
                    isWidget: false,
                    widgetTarget: "",
                    isFavorite: isFav,
                    isHidden: isHid
                });
            }
        }

        let widgetList = (typeof WindowRegistry !== "undefined" && WindowRegistry.getWidgetLauncherEntries)
            ? WindowRegistry.getWidgetLauncherEntries(typeof I18n !== "undefined" ? I18n : null)
            : [];

        for (let j = 0; j < widgetList.length; j++) {
            let w = widgetList[j];
            let wScore = 0;
            let isFav = favSet.has("qs-widget-" + w.id) || favSet.has(w.name);
            let isHid = hidSet.has("qs-widget-" + w.id) || hidSet.has(w.name);

            if (launcherWindow.smartRanking) {
                wScore = (usageRanks.launch && (usageRanks.launch[w.id] || usageRanks.launch[w.name] || usageRanks.launch["qs-widget-" + w.id])) || 0;
            }
            if (isFav) {
                wScore += 5000000;
            }

            arr.push({
                name: w.name,
                description: w.description || "",
                desktop_id: "qs-widget-" + w.id,
                icon: w.icon || "",
                fontIcon: w.fontIcon || "",
                score: wScore,
                isCommand: false,
                command: "",
                isCalc: false,
                calcResult: "",
                isTool: false,
                toolResult: "",
                isWidget: true,
                widgetTarget: w.id,
                isFavorite: isFav,
                isHidden: isHid
            });
        }

        arr.sort(function(a, b) {
            if (a.score !== b.score) {
                return b.score - a.score;
            }
            return a.name.localeCompare(b.name);
        });

        let unique = {};
        let finalArr = [];
        for (let i = 0; i < arr.length; i++) {
            if (!unique[arr[i].name]) {
                unique[arr[i].name] = true;
                finalArr.push(arr[i]);
            }
        }

        launcherWindow.allApps = finalArr;
    }

    property var filteredApps: []
    readonly property var appModel: ({
        get count() { return launcherWindow.filteredApps.length; },
        get: function(i) { return launcherWindow.filteredApps[i]; }
    })

    function filterApps(query) {
        launcherWindow.pendingQuery = query;
        filterDebounceTimer.restart();
    }

    function isSubsequence(sub, str) {
        let i = 0;
        let j = 0;
        while (i < sub.length && j < str.length) {
            if (sub[i] === str[j]) {
                i++;
            }
            j++;
        }
        return i === sub.length;
    }

    function executeFilter(query, targetId, targetName) {
        launcherWindow.isKeyboardNav = false;
        if (keyboardNavTimer.running) keyboardNavTimer.stop();

        let rawTrimmed = (query || "").trim();
        let q = (query || "").toLowerCase().trim();
        let filtered = [];

        // 1. Terminal Command Execution (Starts with >)
        if (rawTrimmed.startsWith(">")) {
            let cmd = rawTrimmed.substring(1).trim();
            if (cmd.length > 0) {
                filtered.push({
                    name: "> " + cmd,
                    description: typeof I18n !== "undefined" ? I18n.t("applauncher.command_run", { cmd: cmd }) : ("Execute command: " + cmd),
                    desktop_id: "",
                    icon: "",
                    fontIcon: "󰆍",
                    score: 10000000,
                    isCommand: true,
                    command: cmd,
                    isCalc: false,
                    calcResult: "",
                    isTool: false,
                    toolResult: "",
                    isWidget: false,
                    widgetTarget: "",
                    isFavorite: false,
                    isHidden: false
                });
            } else {
                filtered.push({
                    name: "> ...",
                    description: typeof I18n !== "undefined" ? I18n.t("applauncher.command_hint") : "Type a command to execute",
                    desktop_id: "",
                    icon: "",
                    fontIcon: "󰆍",
                    score: 10000000,
                    isCommand: false,
                    command: "",
                    isCalc: false,
                    calcResult: "",
                    isTool: false,
                    toolResult: "",
                    isWidget: false,
                    widgetTarget: "",
                    isFavorite: false,
                    isHidden: false
                });
            }
        }

        // 1.5 Web Search (Starts with ?)
        if (rawTrimmed.startsWith("?")) {
            let searchTarget = rawTrimmed.substring(1).trim();
            let searchEngine = "https://www.google.com/search?q=";
            let encodedQuery = encodeURIComponent(searchTarget);
            let searchUrl = searchEngine + encodedQuery;

            if (searchTarget.length > 0) {
                filtered.push({
                    name: "? " + searchTarget,
                    description: typeof I18n !== "undefined" ? I18n.t("applauncher.web_search_desc", { query: searchTarget }) : ("Search web for: " + searchTarget),
                    desktop_id: "",
                    icon: "",
                    fontIcon: "󰖟",
                    score: 10000000,
                    isCommand: false,
                    command: "",
                    isCalc: false,
                    calcResult: "",
                    isTool: false,
                    toolResult: "",
                    isWidget: false,
                    widgetTarget: "",
                    isFavorite: false,
                    isHidden: false,
                    isWebSearch: true,
                    webUrl: searchUrl
                });
            } else {
                filtered.push({
                    name: "? ...",
                    description: typeof I18n !== "undefined" ? I18n.t("applauncher.web_search_hint") : "Type a query to search the web",
                    desktop_id: "",
                    icon: "",
                    fontIcon: "󰖟",
                    score: 10000000,
                    isCommand: false,
                    command: "",
                    isCalc: false,
                    calcResult: "",
                    isTool: false,
                    toolResult: "",
                    isWidget: false,
                    widgetTarget: "",
                    isFavorite: false,
                    isHidden: false,
                    isWebSearch: false,
                    webUrl: ""
                });
            }
        }

        // 2. Translation (tran <text> [to <lang>] or :tr <text>)
        let tranMatch = rawTrimmed.match(/^(?:tran|:tr)\s+(.+)$/i);
        if (tranMatch) {
            let remainder = tranMatch[1].trim();
            let toMatch = remainder.match(/^(.+?)\s+to\s+(\S+)$/i);
            let text, targetLang;
            if (toMatch) {
                text = toMatch[1].trim();
                targetLang = getLangCode(toMatch[2]);
            } else {
                text = remainder;
                targetLang = "vi";
            }

            let fullQueryKey = text + "::" + targetLang;
            if (activeToolQuery !== fullQueryKey) {
                activeToolQuery = fullQueryKey;
                toolMode = "tran";
                toolLoading = true;
                toolResult = "";
                toolDebounceTimer.pendingMode = "tran";
                toolDebounceTimer.pendingQuery = text;
                toolDebounceTimer.pendingExtra = targetLang;
                toolDebounceTimer.restart();
            }

            filtered.push({
                name: toolLoading ? (typeof I18n !== "undefined" ? I18n.t("applauncher.translating", { text: text }) : ("Translating: " + text + "...")) : (toolResult !== "" ? toolResult : (typeof I18n !== "undefined" ? I18n.t("applauncher.translate", { text: text }) : ("Translate: " + text))),
                description: typeof I18n !== "undefined" ? I18n.t("applauncher.translation_desc", { lang: targetLang.toUpperCase() }) : ("Translation to " + targetLang.toUpperCase() + " — Press Enter to copy result"),
                desktop_id: "",
                icon: "",
                fontIcon: "󰗊",
                score: 10000000,
                isCommand: false,
                command: "",
                isCalc: false,
                calcResult: "",
                isTool: true,
                toolResult: toolResult || text,
                isWidget: false,
                widgetTarget: "",
                isFavorite: false,
                isHidden: false
            });
        }

        // 3. Dictionary Definition (df <word> or :df <word>)
        let dfMatch = rawTrimmed.match(/^(?:df|:df)\s+(.+)$/i);
        if (dfMatch) {
            let word = dfMatch[1].trim();
            let fullQueryKey = "df::" + word;
            if (activeToolQuery !== fullQueryKey) {
                activeToolQuery = fullQueryKey;
                toolMode = "df";
                toolLoading = true;
                toolResult = "";
                toolDebounceTimer.pendingMode = "df";
                toolDebounceTimer.pendingQuery = word;
                toolDebounceTimer.pendingExtra = "";
                toolDebounceTimer.restart();
            }

            filtered.push({
                name: toolLoading ? (typeof I18n !== "undefined" ? I18n.t("applauncher.looking_up", { word: word }) : ("Looking up: " + word + "...")) : (toolResult !== "" ? toolResult : (typeof I18n !== "undefined" ? I18n.t("applauncher.dictionary", { word: word }) : ("Dictionary: " + word))),
                description: typeof I18n !== "undefined" ? I18n.t("applauncher.dictionary_desc") : "Dictionary Definition — Press Enter to copy",
                desktop_id: "",
                icon: "",
                fontIcon: "󰤧",
                score: 10000000,
                isCommand: false,
                command: "",
                isCalc: false,
                calcResult: "",
                isTool: true,
                toolResult: toolResult || word,
                isWidget: false,
                widgetTarget: "",
                isFavorite: false,
                isHidden: false
            });
        }

        // 4. Live Math Calculator
        let mathResult = evaluateMath(rawTrimmed);
        if (mathResult !== null) {
            filtered.push({
                name: rawTrimmed + " = " + mathResult,
                description: typeof I18n !== "undefined" ? I18n.t("applauncher.calc_result") : "Calculation result (Enter to copy)",
                desktop_id: "",
                icon: "",
                fontIcon: "󰃬",
                score: 9000000,
                isCommand: false,
                command: "",
                isCalc: true,
                calcResult: mathResult,
                isTool: false,
                toolResult: "",
                isWidget: false,
                widgetTarget: "",
                isFavorite: false,
                isHidden: false,
                isFile: false,
                isDir: false,
                filePath: "",
                isKill: false,
                killPid: 0,
                killName: ""
            });
        }

        // 5. Pomodoro Shortcut (:pomo or pomo)
        if (q === ":pomo" || q === "pomo") {
            filtered.push({
                name: typeof I18n !== "undefined" ? I18n.t("applauncher.pomo_title", "Pomodoro Focus Timer") : "Pomodoro Focus Timer",
                description: typeof I18n !== "undefined" ? I18n.t("applauncher.pomo_desc", "Open Pomodoro countdown timer in FocusTime") : "Open Pomodoro countdown timer in FocusTime",
                desktop_id: "",
                icon: "",
                fontIcon: "󰔛",
                score: 95000000,
                isCommand: false,
                command: "",
                isCalc: false,
                calcResult: "",
                isTool: false,
                toolResult: "",
                isWidget: true,
                widgetTarget: "focustime",
                isFavorite: false,
                isHidden: false,
                isFile: false,
                isDir: false,
                filePath: "",
                isKill: false,
                killPid: 0,
                killName: ""
            });
        }

        // 6. File & Folder Search (f <query>, f"<query>, d <query>, d"<query>)
        let fileMatch = rawTrimmed.match(/^(?:f"|f\s+)(.+)$/i);
        let dirMatch = rawTrimmed.match(/^(?:d"|d\s+)(.+)$/i);
        if (fileMatch || dirMatch) {
            let isFileSearch = !!fileMatch;
            let fileQuery = (fileMatch ? fileMatch[1] : dirMatch[1]).trim();
            let modeName = isFileSearch ? "file" : "dir";
            let fullQueryKey = modeName + "::" + fileQuery;

            if (activeToolQuery !== fullQueryKey) {
                activeToolQuery = fullQueryKey;
                toolMode = modeName;
                toolLoading = true;
                toolItems = [];
                toolDebounceTimer.pendingMode = modeName;
                toolDebounceTimer.pendingQuery = fileQuery;
                toolDebounceTimer.pendingExtra = "";
                toolDebounceTimer.restart();
            }

            if (toolLoading) {
                filtered.push({
                    name: typeof I18n !== "undefined" ? I18n.t("applauncher.searching_files", { query: fileQuery }) : ("Searching: " + fileQuery + "..."),
                    description: isFileSearch ? "Searching files with fd..." : "Searching directories with fd...",
                    desktop_id: "",
                    icon: "",
                    fontIcon: isFileSearch ? "󰈔" : "󰉋",
                    score: 10000000,
                    isCommand: false,
                    command: "",
                    isCalc: false,
                    calcResult: "",
                    isTool: false,
                    toolResult: "",
                    isWidget: false,
                    widgetTarget: "",
                    isFavorite: false,
                    isHidden: false,
                    isFile: false,
                    isDir: false,
                    filePath: "",
                    isKill: false,
                    killPid: 0,
                    killName: ""
                });
            } else if (toolItems && toolItems.length > 0) {
                for (let i = 0; i < toolItems.length; i++) {
                    let ti = toolItems[i];
                    filtered.push({
                        name: ti.name || (ti.isDir ? "Folder" : "File"),
                        description: shortenPath(ti.path),
                        desktop_id: "",
                        icon: "",
                        fontIcon: getFileFontIcon(ti.ext, ti.isDir),
                        score: 10000000 - i,
                        isCommand: false,
                        command: "",
                        isCalc: false,
                        calcResult: "",
                        isTool: false,
                        toolResult: "",
                        isWidget: false,
                        widgetTarget: "",
                        isFavorite: false,
                        isHidden: false,
                        isFile: !ti.isDir,
                        isDir: !!ti.isDir,
                        filePath: ti.path,
                        isKill: false,
                        killPid: 0,
                        killName: ""
                    });
                }
            } else if (!toolLoading && activeToolQuery === fullQueryKey) {
                filtered.push({
                    name: typeof I18n !== "undefined" ? I18n.t("applauncher.no_files_found") : "No files or folders found",
                    description: fileQuery,
                    desktop_id: "",
                    icon: "",
                    fontIcon: "󰅙",
                    score: 10000000,
                    isCommand: false,
                    command: "",
                    isCalc: false,
                    calcResult: "",
                    isTool: false,
                    toolResult: "",
                    isWidget: false,
                    widgetTarget: "",
                    isFavorite: false,
                    isHidden: false,
                    isFile: false,
                    isDir: false,
                    filePath: "",
                    isKill: false,
                    killPid: 0,
                    killName: ""
                });
            }
        }

        // 8. Kill Process / Port (kill <query>, :kill <query>, :<port>)
        let killMatch = rawTrimmed.match(/^(?:kill|:kill)\s*(.*)$/i);
        let directPortMatch = rawTrimmed.match(/^:([0-9]{2,5})$/);
        if (killMatch || directPortMatch) {
            let killQuery = directPortMatch ? (":" + directPortMatch[1]) : (killMatch ? killMatch[1].trim() : "");
            let fullQueryKey = "kill::" + killQuery;

            if (killQuery.length === 0) {
                filtered.push({
                    name: typeof I18n !== "undefined" ? I18n.t("applauncher.kill_hint_title", "kill <process> or kill :<port>") : "kill <process> or kill :<port>",
                    description: typeof I18n !== "undefined" ? I18n.t("applauncher.kill_hint_desc", "Type a process name or port number (e.g. :3000) to terminate") : "Type a process name or port number (e.g. :3000) to terminate",
                    desktop_id: "",
                    icon: "",
                    fontIcon: "󰅙",
                    score: 10000000,
                    isCommand: false,
                    command: "",
                    isCalc: false,
                    calcResult: "",
                    isTool: false,
                    toolResult: "",
                    isWidget: false,
                    widgetTarget: "",
                    isFavorite: false,
                    isHidden: false,
                    isFile: false,
                    isDir: false,
                    filePath: "",
                    isKill: false,
                    killPid: 0,
                    killName: ""
                });
            } else {
                if (activeToolQuery !== fullQueryKey) {
                    activeToolQuery = fullQueryKey;
                    toolMode = "kill_search";
                    toolLoading = true;
                    toolItems = [];
                    toolDebounceTimer.pendingMode = "kill_search";
                    toolDebounceTimer.pendingQuery = killQuery;
                    toolDebounceTimer.pendingExtra = "";
                    toolDebounceTimer.restart();
                }

                if (toolLoading) {
                    filtered.push({
                        name: typeof I18n !== "undefined" ? I18n.t("applauncher.searching_proc", { query: killQuery }) : ("Searching processes: " + killQuery + "..."),
                        description: "Inspecting running processes and ports...",
                        desktop_id: "",
                        icon: "",
                        fontIcon: "󰅙",
                        score: 10000000,
                        isCommand: false,
                        command: "",
                        isCalc: false,
                        calcResult: "",
                        isTool: false,
                        toolResult: "",
                        isWidget: false,
                        widgetTarget: "",
                        isFavorite: false,
                        isHidden: false,
                        isFile: false,
                        isDir: false,
                        filePath: "",
                        isKill: false,
                        killPid: 0,
                        killName: ""
                    });
                } else if (toolItems && toolItems.length > 0) {
                    for (let i = 0; i < toolItems.length; i++) {
                        let proc = toolItems[i];
                        let desc = proc.isPort
                            ? ("Port :" + proc.port + " | User: " + (proc.user || "current") + " — Press Enter to kill")
                            : ("CPU: " + proc.cpu + "% | RAM: " + proc.mem + "% — " + proc.cmd);
                        filtered.push({
                            name: proc.isPort ? (proc.name + " [Port :" + proc.port + ", PID " + proc.pid + "]") : (proc.name + " [PID " + proc.pid + "]"),
                            description: desc,
                            desktop_id: "",
                            icon: "",
                            fontIcon: "󰅙",
                            score: 10000000 - i,
                            isCommand: false,
                            command: "",
                            isCalc: false,
                            calcResult: "",
                            isTool: false,
                            toolResult: "",
                            isWidget: false,
                            widgetTarget: "",
                            isFavorite: false,
                            isHidden: false,
                            isFile: false,
                            isDir: false,
                            filePath: "",
                            isKill: true,
                            killPid: proc.pid,
                            killName: proc.name
                        });
                    }
                } else if (!toolLoading && activeToolQuery === fullQueryKey) {
                    filtered.push({
                        name: typeof I18n !== "undefined" ? I18n.t("applauncher.no_proc_found") : "No matching processes or ports found",
                        description: killQuery,
                        desktop_id: "",
                        icon: "",
                        fontIcon: "󰅙",
                        score: 10000000,
                        isCommand: false,
                        command: "",
                        isCalc: false,
                        calcResult: "",
                        isTool: false,
                        toolResult: "",
                        isWidget: false,
                        widgetTarget: "",
                        isFavorite: false,
                        isHidden: false,
                        isFile: false,
                        isDir: false,
                        filePath: "",
                        isKill: false,
                        killPid: 0,
                        killName: ""
                    });
                }
            }
        }

        // 9. Desktop Apps & Widgets
        let showOnlyHidden = (q === ":hidden" || q === "hidden");
        let isSpecialMode = (tranMatch || dfMatch || fileMatch || dirMatch || killMatch || directPortMatch);

        if (!isSpecialMode) {
            for (let i = 0; i < allApps.length; i++) {
                let app = allApps[i];

                if (showOnlyHidden) {
                    if (!app.isHidden) continue;
                } else {
                    if (app.isHidden) continue;
                }

                let nameLower = app.name ? app.name.toLowerCase() : "";
                let descLower = app.description ? app.description.toLowerCase() : "";

                let matchQuality = 0;
                let matches = false;

                if (q.length === 0 || showOnlyHidden) {
                    matches = true;
                } else if (!rawTrimmed.startsWith(">")) {
                    if (nameLower === q) {
                        matchQuality = 100000;
                        matches = true;
                    } else if (nameLower.startsWith(q)) {
                        matchQuality = 50000;
                        matches = true;
                    } else if (nameLower.includes(q)) {
                        matchQuality = 10000;
                        matches = true;
                    } else if (descLower.includes(q)) {
                        matchQuality = 5000;
                        matches = true;
                    } else if (isSubsequence(q, nameLower)) {
                        matchQuality = 1000;
                        matches = true;
                    }
                }

                if (matches) {
                    let appCopy = {
                        name: app.name,
                        description: app.description,
                        desktop_id: app.desktop_id,
                        icon: app.icon,
                        fontIcon: app.fontIcon || "",
                        score: app.score + matchQuality,
                        isCommand: false,
                        command: "",
                        isCalc: false,
                        calcResult: "",
                        isTool: false,
                        toolResult: "",
                        isWidget: app.isWidget || false,
                        widgetTarget: app.widgetTarget || "",
                        isFavorite: !!app.isFavorite,
                        isHidden: !!app.isHidden
                    };
                    filtered.push(appCopy);
                }
            }
        }

        if (q.length > 0 && !showOnlyHidden) {
            filtered.sort(function(a, b) {
                if (a.score !== b.score) {
                    return b.score - a.score;
                }
                return a.name.localeCompare(b.name);
            });
        }

        launcherWindow.filteredApps = filtered;

        if (filtered.length > 0) {
            let targetIdx = -1;
            if (targetId || targetName) {
                targetIdx = filtered.findIndex(function(a) {
                    return (targetId && a.desktop_id === targetId) || (targetName && a.name === targetName);
                });
            }
            if (targetIdx !== -1) {
                appList.currentIndex = targetIdx;
            } else {
                appList.currentIndex = 0;
            }
            appList.positionViewAtIndex(appList.currentIndex, ListView.Contain);
        } else {
            appList.currentIndex = -1;
        }
    }

    function activateIndex(index) {
        if (index < 0 || index >= launcherWindow.filteredApps.length) return;
        let item = launcherWindow.filteredApps[index];
        if (!item) return;

        if (item.isWebSearch) {
            if (item.webUrl) {
                Quickshell.execDetached(["xdg-open", item.webUrl]);
            }
            closeLauncher();
            return;
        }

        if (item.isCommand) {
            if (item.command && item.command.trim().length > 0) {
                let term = launcherWindow.terminalCommand ? launcherWindow.terminalCommand.trim() : "";
                let fullCmd = term !== "" ? (term + " " + item.command) : item.command;
                Quickshell.execDetached(["bash", "-c", fullCmd]);
            }
            closeLauncher();
            return;
        }

        if (item.isCalc) {
            Quickshell.execDetached(["wl-copy", "--", item.calcResult]);
            closeLauncher();
            return;
        }

        if (item.isTool) {
            if (item.toolResult) {
                Quickshell.execDetached(["wl-copy", "--", item.toolResult]);
            }
            closeLauncher();
            return;
        }

        if (item.isFile || item.isDir) {
            if (item.filePath) {
                if (item.isDir) {
                    Quickshell.execDetached(["bash", "-c", "if command -v ski >/dev/null 2>&1; then ski \"" + item.filePath + "\"; else xdg-open \"" + item.filePath + "\"; fi"]);
                } else {
                    Quickshell.execDetached(["xdg-open", item.filePath]);
                }
            }
            closeLauncher();
            return;
        }

        if (item.isKill) {
            if (item.killPid) {
                Quickshell.execDetached([Caching.qsDir + "/applauncher/tools_fetcher", "kill_proc", item.killPid.toString()]);
                Quickshell.execDetached(["notify-send", "-a", "Lucretia", "Process Terminated", "Killed " + item.killName + " (PID " + item.killPid + ")"]);
            }
            closeLauncher();
            return;
        }

        if (item.isWidget) {
            if (item.widgetTarget === "focustime" && item.fontIcon === "󰔛") {
                PomodoroService.activeTab = "pomodoro";
            }
            launchWidget(item.name, item.widgetTarget);
            return;
        }

        launchApp(item.name, item.desktop_id);
    }

    function launchWidget(widgetName, widgetTarget) {
        if (Caching.qsDir) {
            Quickshell.execDetached(["bash", Quickshell.env("HOME") + "/.config/niri/bin/qs_manager.sh", "open", widgetTarget]);
        } else {
            Quickshell.execDetached(["qs_manager", "open", widgetTarget]);
        }
        closeLauncher();
    }

    // rank_cli is the compiled replacement for app_rank.py: same output, ~5 ms
    // instead of ~50 ms of Python interpreter start. The .py stays as a fallback
    // so a checkout without a built binary still ranks apps.
    readonly property string rankCli: Caching.qsDir + "/launcher/rank_cli"
    readonly property string rankPy: Caching.qsDir + "/launcher/app_rank.py"
    property bool rankCliKnown: false
    property bool rankCliExists: false

    Process {
        id: rankCliProbe
        running: !launcherWindow.rankCliKnown
        command: ["test", "-x", launcherWindow.rankCli]
        onExited: (exitCode) => {
            launcherWindow.rankCliExists = (exitCode === 0);
            launcherWindow.rankCliKnown = true;
            // The probe finishes after the first open may already have asked for
            // ranks; re-run it now that the command is known.
            if (launcherWindow.isVisible && launcherWindow.smartRanking) {
                rankFetcher.running = false;
                rankFetcher.running = true;
            }
        }
    }

    function rankCommand(mode, appName) {
        let base = launcherWindow.rankCliExists
            ? [launcherWindow.rankCli]
            : ["python3", launcherWindow.rankPy];
        if (mode === "rank") return base.concat(["--rank"]);
        return base.concat(["--log-launch", "--name", appName]);
    }

    function launchApp(appName, desktopId) {
        let entry = DesktopEntries.byId(desktopId);
        if (entry) {
            entry.execute();
        }
        if (Caching.qsDir && launcherWindow.rankCliKnown) {
            Quickshell.execDetached(launcherWindow.rankCommand("log", appName));
        }
        closeLauncher();
    }

    function handleWheelScroll(wheel) {
        if (appList) {
            let dy = 0;
            if (wheel.angleDelta && wheel.angleDelta.y !== 0) {
                dy = wheel.angleDelta.y > 0 ? 80 : -80;
            } else if (wheel.pixelDelta && wheel.pixelDelta.y !== 0) {
                dy = wheel.pixelDelta.y;
            }
            if (dy !== 0) {
                let maxContentY = Math.max(0, appList.contentHeight - appList.height);
                appList.contentY = Math.max(0, Math.min(maxContentY, appList.contentY - dy));
            }
        }
    }

    MouseArea {
        anchors.fill: parent
        onClicked: closeLauncher()
        onWheel: (wheel) => {
            handleWheelScroll(wheel);
            wheel.accepted = true;
        }
    }

    Item {
        id: maskFull
        anchors.fill: parent
    }

    Item {
        id: maskBoundary
        x: container.x - launcherWindow.outerCornerRadius
        y: container.y - launcherWindow.outerCornerRadius
        width: container.width + (launcherWindow.outerCornerRadius * 2)
        height: container.height + (launcherWindow.outerCornerRadius * 2)
    }

    Item {
        id: container

        property real animProgress: launcherWindow.isVisible ? 1.0 : 0.0
        Behavior on animProgress {
            NumberAnimation {
                duration: launcherWindow.isVisible ? 360 : 220
                easing.type: launcherWindow.isVisible ? Easing.OutBack : Easing.OutCubic
                easing.overshoot: 1.08
            }
        }

        property real dynamicCornerRadius: Math.max(0, Math.min(launcherWindow.outerCornerRadius, (launcherWindow.isSideAttached ? width : height) * 0.5))

        x: {
            if (launcherWindow.attachEdge === "left") {
                return launcherWindow.barMatchesLauncher ? launcherWindow.barHeight : 0;
            }
            if (launcherWindow.attachEdge === "right") {
                let offset = launcherWindow.barMatchesLauncher ? launcherWindow.barHeight : 0;
                return (launcherWindow.width - offset) - width;
            }
            return Math.floor((launcherWindow.width - launcherWindow.baseLauncherWidth) / 2);
        }
        y: {
            if (launcherWindow.attachEdge === "top") {
                return launcherWindow.barMatchesLauncher ? launcherWindow.barHeight : 0;
            }
            if (launcherWindow.attachEdge === "bottom") {
                let offset = launcherWindow.barMatchesLauncher ? launcherWindow.barHeight : 0;
                return (launcherWindow.height - offset) - height;
            }
            return Math.floor((launcherWindow.height - launcherWindow.baseLauncherHeight) / 2);
        }
        width: launcherWindow.isSideAttached
               ? (launcherWindow.baseLauncherWidth * animProgress)
               : launcherWindow.baseLauncherWidth
        height: launcherWindow.attachEdge === "center"
                ? launcherWindow.baseLauncherHeight
                : (!launcherWindow.isSideAttached
                    ? (launcherWindow.baseLauncherHeight * animProgress)
                    : launcherWindow.baseLauncherHeight)

        scale: launcherWindow.attachEdge === "center" ? (0.94 + 0.06 * animProgress) : 1.0
        transformOrigin: Item.Center

        opacity: launcherWindow.attachEdge === "center"
                 ? Math.min(1.0, Math.max(0.0, animProgress))
                 : ((launcherWindow.isVisible || animProgress > 0.001) ? 1.0 : 0.0)

        Shape {
            visible: launcherWindow.attachEdge === "top" && container.dynamicCornerRadius > 0.5
            x: -container.dynamicCornerRadius
            y: 0
            width: container.dynamicCornerRadius
            height: container.dynamicCornerRadius
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                fillColor: ThemeBackend.base
                strokeColor: "transparent"
                startX: 0
                startY: 0
                PathLine { x: container.dynamicCornerRadius; y: 0 }
                PathLine { x: container.dynamicCornerRadius; y: container.dynamicCornerRadius }
                PathArc {
                    x: 0
                    y: 0
                    radiusX: container.dynamicCornerRadius
                    radiusY: container.dynamicCornerRadius
                    direction: PathArc.Counterclockwise
                }
            }
        }

        Shape {
            visible: launcherWindow.attachEdge === "top" && container.dynamicCornerRadius > 0.5
            x: parent.width
            y: 0
            width: container.dynamicCornerRadius
            height: container.dynamicCornerRadius
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                fillColor: ThemeBackend.base
                strokeColor: "transparent"
                startX: container.dynamicCornerRadius
                startY: 0
                PathLine { x: 0; y: 0 }
                PathLine { x: 0; y: container.dynamicCornerRadius }
                PathArc {
                    x: container.dynamicCornerRadius
                    y: 0
                    radiusX: container.dynamicCornerRadius
                    radiusY: container.dynamicCornerRadius
                    direction: PathArc.Clockwise
                }
            }
        }

        Shape {
            visible: launcherWindow.attachEdge === "bottom" && container.dynamicCornerRadius > 0.5
            x: -container.dynamicCornerRadius
            y: parent.height - container.dynamicCornerRadius
            width: container.dynamicCornerRadius
            height: container.dynamicCornerRadius
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                fillColor: ThemeBackend.base
                strokeColor: "transparent"
                startX: 0
                startY: container.dynamicCornerRadius
                PathLine { x: container.dynamicCornerRadius; y: container.dynamicCornerRadius }
                PathLine { x: container.dynamicCornerRadius; y: 0 }
                PathArc {
                    x: 0
                    y: container.dynamicCornerRadius
                    radiusX: container.dynamicCornerRadius
                    radiusY: container.dynamicCornerRadius
                    direction: PathArc.Clockwise
                }
            }
        }

        Shape {
            visible: launcherWindow.attachEdge === "bottom" && container.dynamicCornerRadius > 0.5
            x: parent.width
            y: parent.height - container.dynamicCornerRadius
            width: container.dynamicCornerRadius
            height: container.dynamicCornerRadius
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                fillColor: ThemeBackend.base
                strokeColor: "transparent"
                startX: container.dynamicCornerRadius
                startY: container.dynamicCornerRadius
                PathLine { x: 0; y: container.dynamicCornerRadius }
                PathLine { x: 0; y: 0 }
                PathArc {
                    x: container.dynamicCornerRadius
                    y: container.dynamicCornerRadius
                    radiusX: container.dynamicCornerRadius
                    radiusY: container.dynamicCornerRadius
                    direction: PathArc.Counterclockwise
                }
            }
        }

        Shape {
            visible: launcherWindow.attachEdge === "left" && container.dynamicCornerRadius > 0.5
            x: 0
            y: -container.dynamicCornerRadius
            width: container.dynamicCornerRadius
            height: container.dynamicCornerRadius
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                fillColor: ThemeBackend.base
                strokeColor: "transparent"
                startX: 0
                startY: 0
                PathLine { x: 0; y: container.dynamicCornerRadius }
                PathLine { x: container.dynamicCornerRadius; y: container.dynamicCornerRadius }
                PathArc {
                    x: 0
                    y: 0
                    radiusX: container.dynamicCornerRadius
                    radiusY: container.dynamicCornerRadius
                    direction: PathArc.Clockwise
                }
            }
        }

        Shape {
            visible: launcherWindow.attachEdge === "left" && container.dynamicCornerRadius > 0.5
            x: 0
            y: parent.height
            width: container.dynamicCornerRadius
            height: container.dynamicCornerRadius
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                fillColor: ThemeBackend.base
                strokeColor: "transparent"
                startX: 0
                startY: container.dynamicCornerRadius
                PathLine { x: 0; y: 0 }
                PathLine { x: container.dynamicCornerRadius; y: 0 }
                PathArc {
                    x: 0
                    y: container.dynamicCornerRadius
                    radiusX: container.dynamicCornerRadius
                    radiusY: container.dynamicCornerRadius
                    direction: PathArc.Counterclockwise
                }
            }
        }

        Shape {
            visible: launcherWindow.attachEdge === "right" && container.dynamicCornerRadius > 0.5
            x: parent.width - container.dynamicCornerRadius
            y: -container.dynamicCornerRadius
            width: container.dynamicCornerRadius
            height: container.dynamicCornerRadius
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                fillColor: ThemeBackend.base
                strokeColor: "transparent"
                startX: container.dynamicCornerRadius
                startY: 0
                PathLine { x: container.dynamicCornerRadius; y: container.dynamicCornerRadius }
                PathLine { x: 0; y: container.dynamicCornerRadius }
                PathArc {
                    x: container.dynamicCornerRadius
                    y: 0
                    radiusX: container.dynamicCornerRadius
                    radiusY: container.dynamicCornerRadius
                    direction: PathArc.Counterclockwise
                }
            }
        }

        Shape {
            visible: launcherWindow.attachEdge === "right" && container.dynamicCornerRadius > 0.5
            x: parent.width - container.dynamicCornerRadius
            y: parent.height
            width: container.dynamicCornerRadius
            height: container.dynamicCornerRadius
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                fillColor: ThemeBackend.base
                strokeColor: "transparent"
                startX: container.dynamicCornerRadius
                startY: container.dynamicCornerRadius
                PathLine { x: container.dynamicCornerRadius; y: 0 }
                PathLine { x: 0; y: 0 }
                PathArc {
                    x: container.dynamicCornerRadius
                    y: container.dynamicCornerRadius
                    radiusX: container.dynamicCornerRadius
                    radiusY: container.dynamicCornerRadius
                    direction: PathArc.Clockwise
                }
            }
        }

        Rectangle {
            id: bgCard
            anchors.fill: parent
            radius: container.dynamicCornerRadius
            color: ThemeBackend.base
            border.width: launcherWindow.attachEdge === "center" ? 1 : 0
            border.color: launcherWindow.attachEdge === "center" ? Qt.alpha(ThemeBackend.surface1, 0.8) : "transparent"
            clip: true

            MouseArea {
                anchors.fill: parent
            }

            Rectangle {
                visible: launcherWindow.attachEdge === "top" && container.dynamicCornerRadius > 0.5
                x: 0
                y: 0
                width: container.dynamicCornerRadius
                height: container.dynamicCornerRadius
                color: ThemeBackend.base
            }

            Rectangle {
                visible: launcherWindow.attachEdge === "top" && container.dynamicCornerRadius > 0.5
                x: parent.width - container.dynamicCornerRadius
                y: 0
                width: container.dynamicCornerRadius
                height: container.dynamicCornerRadius
                color: ThemeBackend.base
            }

            Rectangle {
                visible: launcherWindow.attachEdge === "bottom" && container.dynamicCornerRadius > 0.5
                x: 0
                y: parent.height - container.dynamicCornerRadius
                width: container.dynamicCornerRadius
                height: container.dynamicCornerRadius
                color: ThemeBackend.base
            }

            Rectangle {
                visible: launcherWindow.attachEdge === "bottom" && container.dynamicCornerRadius > 0.5
                x: parent.width - container.dynamicCornerRadius
                y: parent.height - container.dynamicCornerRadius
                width: container.dynamicCornerRadius
                height: container.dynamicCornerRadius
                color: ThemeBackend.base
            }

            Rectangle {
                visible: launcherWindow.attachEdge === "left" && container.dynamicCornerRadius > 0.5
                x: 0
                y: 0
                width: container.dynamicCornerRadius
                height: container.dynamicCornerRadius
                color: ThemeBackend.base
            }

            Rectangle {
                visible: launcherWindow.attachEdge === "left" && container.dynamicCornerRadius > 0.5
                x: 0
                y: parent.height - container.dynamicCornerRadius
                width: container.dynamicCornerRadius
                height: container.dynamicCornerRadius
                color: ThemeBackend.base
            }

            Rectangle {
                visible: launcherWindow.attachEdge === "right" && container.dynamicCornerRadius > 0.5
                x: parent.width - container.dynamicCornerRadius
                y: 0
                width: container.dynamicCornerRadius
                height: container.dynamicCornerRadius
                color: ThemeBackend.base
            }

            Rectangle {
                visible: launcherWindow.attachEdge === "right" && container.dynamicCornerRadius > 0.5
                x: parent.width - container.dynamicCornerRadius
                y: parent.height - container.dynamicCornerRadius
                width: container.dynamicCornerRadius
                height: container.dynamicCornerRadius
                color: ThemeBackend.base
            }

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: launcherWindow.s(14)
                spacing: launcherWindow.s(10)

                Input {
                    id: searchInput
                    focus: true
                    Layout.fillWidth: true
                    Layout.preferredHeight: launcherWindow.s(36)

                    baseColor: ThemeBackend.surface0
                    accentColor: ThemeBackend.mauve
                    textColor: ThemeBackend.text
                    subTextColor: ThemeBackend.subtext0
                    borderColor: Qt.alpha(ThemeBackend.surface2, 0.6)
                    cornerRadius: ThemeBackend.borderRadius
                    fontPixelSize: launcherWindow.s(12)
                    charSpacing: 1

                    placeholderText: typeof I18n !== "undefined" ? I18n.t("applauncher.placeholder", "Start with > for a command...") : "Start with > for a command..."
                    showClearButton: true

                    onTextEdited: function(newText) {
                        filterApps(newText);
                    }
                    onCleared: filterApps("")

                    Keys.onPressed: function(event) {
                        if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_F) {
                            if (appList.currentIndex >= 0 && appList.currentIndex < launcherWindow.filteredApps.length) {
                                let it = launcherWindow.filteredApps[appList.currentIndex];
                                if (it && !it.isCommand && !it.isCalc && !it.isTool) {
                                    launcherWindow.toggleFavorite(it.desktop_id, it.name);
                                }
                            }
                            event.accepted = true;
                            return;
                        }
                        if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_H) {
                            if (appList.currentIndex >= 0 && appList.currentIndex < launcherWindow.filteredApps.length) {
                                let it = launcherWindow.filteredApps[appList.currentIndex];
                                if (it && !it.isCommand && !it.isCalc && !it.isTool) {
                                    launcherWindow.toggleHidden(it.desktop_id, it.name);
                                }
                            }
                            event.accepted = true;
                            return;
                        }
                    }

                    Keys.onDownPressed: function(event) {
                        launcherWindow.isKeyboardNav = true;
                        keyboardNavTimer.restart();
                        if (appList.currentIndex < launcherWindow.filteredApps.length - 1) {
                            appList.currentIndex++;
                        }
                        event.accepted = true;
                    }
                    Keys.onUpPressed: function(event) {
                        launcherWindow.isKeyboardNav = true;
                        keyboardNavTimer.restart();
                        if (appList.currentIndex > 0) {
                            appList.currentIndex--;
                        }
                        event.accepted = true;
                    }
                    Keys.onReturnPressed: function(event) {
                        activateIndex(appList.currentIndex);
                        event.accepted = true;
                    }
                    Keys.onEscapePressed: function(event) {
                        closeLauncher();
                        event.accepted = true;
                    }
                }

                Item {
                    Layout.fillWidth: true
                    Layout.fillHeight: true

                    ListView {
                        id: appList
                        anchors.fill: parent
                        clip: true
                        model: launcherWindow.filteredApps
                        spacing: launcherWindow.s(4)
                        currentIndex: 0
                        boundsBehavior: Flickable.StopAtBounds

                        highlightFollowsCurrentItem: false

                        onCurrentIndexChanged: {
                            if (currentIndex >= 0) {
                                positionViewAtIndex(currentIndex, ListView.Visible);
                            }
                        }

                        Rectangle {
                            id: morphHighlight
                            parent: appList.contentItem
                            z: 0
                            visible: appList.count > 0 && appList.currentIndex >= 0 && appList.currentItem !== null
                            x: 0
                            width: appList.width
                            height: launcherWindow.s(44)
                            radius: ThemeBackend.borderRadius
                            color: ThemeBackend.mauve

                            property real targetY: (appList.currentIndex >= 0 && appList.currentItem) ? appList.currentItem.y : 0
                            y: targetY

                            Behavior on y {
                                NumberAnimation {
                                    duration: 320
                                    easing.type: Easing.OutQuint
                                }
                            }
                        }

                        delegate: Item {
                            id: delegateRoot
                            required property var modelData
                            required property int index
                            readonly property var model: modelData
                            width: ListView.view.width
                            height: launcherWindow.s(44)
                            clip: true
                            z: 1

                            property bool isSelected: index === appList.currentIndex

                            scale: ma.pressed ? 0.98 : 1.0
                            Behavior on scale { NumberAnimation { duration: 250; easing.type: Easing.OutQuint } }

                            Rectangle {
                                anchors.fill: parent
                                radius: ThemeBackend.borderRadius
                                color: ThemeBackend.surface0
                                opacity: ma.containsMouse && !delegateRoot.isSelected ? 0.45 : 0
                                Behavior on opacity { NumberAnimation { duration: 150; easing.type: Easing.OutSine } }
                            }

                            RowLayout {
                                anchors.fill: parent
                                anchors.margins: launcherWindow.s(6)
                                // The selection shimmy is set directly, not animated.
                                // Qt Quick does not optimise animations on anchors.*,
                                // so a Behavior here re-ran the whole RowLayout +
                                // ColumnLayout pass every frame to slide text 2px.
                                anchors.leftMargin: launcherWindow.s(10) + (delegateRoot.isSelected ? launcherWindow.s(2) : 0)
                                anchors.rightMargin: launcherWindow.s(10)
                                spacing: launcherWindow.s(10)

                                Item {
                                    id: delegateIconArea
                                    Layout.preferredWidth: launcherWindow.s(32)
                                    Layout.preferredHeight: launcherWindow.s(32)
                                    Layout.alignment: Qt.AlignVCenter

                                    readonly property real boxRadius: launcherWindow.s(8)
                                    readonly property real boxPadding: launcherWindow.s(4)

                                    Rectangle {
                                        anchors.fill: parent
                                        anchors.topMargin: launcherWindow.s(1.5)
                                        anchors.bottomMargin: -launcherWindow.s(1.5)
                                        radius: parent.boxRadius
                                        color: Qt.rgba(0, 0, 0, 0.12)
                                    }

                                    Rectangle {
                                        anchors.fill: parent
                                        radius: parent.boxRadius
                                        color: delegateRoot.isSelected ? Qt.tint(ThemeBackend.surface2, Qt.rgba(ThemeBackend.mauve.r, ThemeBackend.mauve.g, ThemeBackend.mauve.b, 0.2)) : ThemeBackend.surface2

                                        Behavior on color { ColorAnimation { duration: 200; easing.type: Easing.OutCubic } }
                                    }

                                    Rectangle {
                                        id: iconContainer
                                        anchors.fill: parent
                                        anchors.margins: parent.boxPadding
                                        radius: Math.max(0, parent.boxRadius - parent.boxPadding)
                                        color: "transparent"
                                        clip: true

                                        Image {
                                            id: delegateIcon
                                            anchors.fill: parent
                                            property bool failedLoad: false

                                            visible: (!model.fontIcon || model.fontIcon === "") && source !== "" && status === Image.Ready && !failedLoad

                                            source: {
                                                if (model.fontIcon && model.fontIcon !== "") return "";
                                                let ic = model.icon || "";
                                                if (!ic) return "";
                                                if (ic.startsWith("file://") || ic.startsWith("image://") || ic.startsWith("http://") || ic.startsWith("https://")) return ic;
                                                return ic.startsWith("/") ? "file://" + ic : "image://icon/" + ic;
                                            }

                                            sourceSize: Qt.size(64, 64)
                                            fillMode: Image.PreserveAspectFit
                                            asynchronous: true
                                            smooth: true
                                            mipmap: true

                                            onStatusChanged: {
                                                if (status === Image.Error) {
                                                    failedLoad = true;
                                                }
                                            }
                                        }

                                        Text {
                                            id: delegateFontIcon
                                            anchors.centerIn: parent
                                            visible: !delegateIcon.visible
                                            text: {
                                                if (model.fontIcon && model.fontIcon !== "") return model.fontIcon;
                                                if (model.isCalc) return "󰃬";
                                                if (model.isCommand) return "󰆍";
                                                return "󰵆";
                                            }
                                            font.family: "Iosevka Nerd Font"
                                            font.pixelSize: launcherWindow.s(16)
                                            color: delegateRoot.isSelected ? ThemeBackend.mauve : ThemeBackend.subtext0
                                            verticalAlignment: Text.AlignVCenter
                                            horizontalAlignment: Text.AlignHCenter

                                            Behavior on color { ColorAnimation { duration: 200; easing.type: Easing.OutCubic } }
                                        }
                                    }
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    Layout.alignment: Qt.AlignVCenter
                                    spacing: launcherWindow.s(1)

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: launcherWindow.s(6)

                                        Text {
                                            id: delegateText
                                            Layout.fillWidth: true
                                            text: model.name
                                            font.family: ThemeBackend.fontFamily
                                            font.pixelSize: launcherWindow.s(12)
                                            font.weight: delegateRoot.isSelected ? Font.Bold : Font.Medium
                                            color: delegateRoot.isSelected ? ThemeBackend.crust : ThemeBackend.text
                                            elide: Text.ElideRight
                                            verticalAlignment: Text.AlignVCenter

                                            Behavior on color { ColorAnimation { duration: 200; easing.type: Easing.OutCubic } }
                                        }

                                        Text {
                                            visible: !!model.isFavorite && !actionButtonsRow.visible
                                            text: "󰐃"
                                            font.family: "Iosevka Nerd Font"
                                            font.pixelSize: launcherWindow.s(12)
                                            color: delegateRoot.isSelected ? ThemeBackend.crust : (ThemeBackend.yellow || "#f9e2af")
                                            verticalAlignment: Text.AlignVCenter
                                        }
                                    }

                                    Text {
                                        id: delegateDesc
                                        Layout.fillWidth: true
                                        visible: model.description !== undefined && model.description !== null && model.description !== ""
                                        text: model.description || ""
                                        font.family: ThemeBackend.fontFamily
                                        font.pixelSize: launcherWindow.s(10)
                                        font.weight: Font.Normal
                                        color: delegateRoot.isSelected ? ThemeBackend.crust : ThemeBackend.subtext0
                                        opacity: delegateRoot.isSelected ? 0.9 : 0.85
                                        elide: Text.ElideRight
                                        verticalAlignment: Text.AlignVCenter

                                        Behavior on color { ColorAnimation { duration: 200; easing.type: Easing.OutCubic } }
                                    }
                                }

                                RowLayout {
                                    id: actionButtonsRow
                                    z: 3
                                    Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                                    spacing: launcherWindow.s(4)
                                    property bool isHovered: ma.containsMouse || favMa.containsMouse || hidMa.containsMouse
                                    visible: isHovered && !model.isCommand && !model.isCalc && !model.isTool

                                    Rectangle {
                                        width: launcherWindow.s(24)
                                        height: launcherWindow.s(24)
                                        radius: launcherWindow.s(6)
                                        color: favMa.containsMouse ? (delegateRoot.isSelected ? Qt.rgba(0,0,0,0.15) : ThemeBackend.surface2) : "transparent"

                                        Text {
                                            anchors.centerIn: parent
                                            text: model.isFavorite ? "󰐃" : "󰐄"
                                            font.family: "Iosevka Nerd Font"
                                            font.pixelSize: launcherWindow.s(13)
                                            color: model.isFavorite ? (delegateRoot.isSelected ? ThemeBackend.crust : (ThemeBackend.yellow || "#f9e2af")) : (delegateRoot.isSelected ? ThemeBackend.crust : ThemeBackend.subtext0)
                                        }

                                        MouseArea {
                                            id: favMa
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            acceptedButtons: Qt.LeftButton | Qt.RightButton
                                            onClicked: (mouse) => {
                                                mouse.accepted = true;
                                                launcherWindow.toggleFavorite(model.desktop_id, model.name);
                                            }
                                        }
                                    }

                                    Rectangle {
                                        width: launcherWindow.s(24)
                                        height: launcherWindow.s(24)
                                        radius: launcherWindow.s(6)
                                        color: hidMa.containsMouse ? (delegateRoot.isSelected ? Qt.rgba(0,0,0,0.15) : ThemeBackend.surface2) : "transparent"

                                        Text {
                                            anchors.centerIn: parent
                                            text: model.isHidden ? "󰈉" : "󰈈"
                                            font.family: "Iosevka Nerd Font"
                                            font.pixelSize: launcherWindow.s(13)
                                            color: delegateRoot.isSelected ? ThemeBackend.crust : ThemeBackend.subtext0
                                        }

                                        MouseArea {
                                            id: hidMa
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            acceptedButtons: Qt.LeftButton | Qt.RightButton
                                            onClicked: (mouse) => {
                                                mouse.accepted = true;
                                                launcherWindow.toggleHidden(model.desktop_id, model.name);
                                            }
                                        }
                                    }
                                }
                            }

                            MouseArea {
                                id: ma
                                z: 1
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                onClicked: (mouse) => {
                                    if (mouse.button === Qt.RightButton) {
                                        if (!model.isCommand && !model.isCalc && !model.isTool) {
                                            launcherWindow.toggleFavorite(model.desktop_id, model.name);
                                        }
                                    } else {
                                        appList.currentIndex = index;
                                        activateIndex(index);
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
