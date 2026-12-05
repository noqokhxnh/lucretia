pragma Singleton
import QtQuick
import Quickshell

QtObject {
    id: root

    readonly property string home: Quickshell.env("HOME") || "/home/khxnh"
    readonly property string qsDir: Quickshell.env("QS_DIR") ? Quickshell.env("QS_DIR") : (home + "/.config/niri/bin/quickshell")
    readonly property string lucretiaDir: Quickshell.env("LUCRETIA_DIR") ? Quickshell.env("LUCRETIA_DIR") : (Quickshell.env("SERPANTINUM_DIR") ? Quickshell.env("SERPANTINUM_DIR") : qsDir)
    readonly property string serpantinumDir: lucretiaDir
    readonly property string mainQml: Quickshell.env("MAIN_QML") ? Quickshell.env("MAIN_QML") : (qsDir + "/Shell.qml")
    readonly property string assetsDir: qsDir + "/assets"

    readonly property string xdgRuntimeDir: Quickshell.env("XDG_RUNTIME_DIR")

    readonly property string cacheDir: Quickshell.env("QS_CACHE_DIR") ? Quickshell.env("QS_CACHE_DIR") : (home + "/.cache/lucretia")
    readonly property string stateDir: Quickshell.env("QS_STATE_DIR") ? Quickshell.env("QS_STATE_DIR") : (home + "/.local/state/lucretia")
    readonly property string runDir: Quickshell.env("QS_RUN_DIR") ? Quickshell.env("QS_RUN_DIR") : ((xdgRuntimeDir !== "" ? xdgRuntimeDir : "/tmp") + "/lucretia")
    readonly property string configDir: home + "/.config/niri/bin/quickshell"
    readonly property string logDir: runDir + "/logs"

    // Mỗi đường dẫn chỉ mkdir một lần cho cả process. Không có tập này thì mỗi lần
    // binding re-evaluate lại fork /bin/mkdir (hàng chục call site, có chỗ nằm trong
    // property binding nên re-evaluate theo từng thay đổi của setting).
    property var _ensuredDirs: ({})

    function _ensureDir(path) {
        if (!path) return path;
        if (_ensuredDirs[path] === true) return path;
        _ensuredDirs[path] = true;
        Quickshell.execDetached(["mkdir", "-p", path]);
        return path;
    }

    function getConfigDir(widgetName) {
        return qsDir;
    }

    function getCacheDir(widgetName) {
        if (!widgetName || widgetName === "lucretia" || widgetName === "serpantinum" || cacheDir.endsWith("/" + widgetName))
            return _ensureDir(cacheDir);
        var envPath = Quickshell.env("QS_CACHE_" + widgetName.toUpperCase());
        return _ensureDir(envPath ? envPath : (cacheDir + "/" + widgetName));
    }

    function getStateDir(widgetName) {
        if (!widgetName || widgetName === "lucretia" || widgetName === "serpantinum" || stateDir.endsWith("/" + widgetName))
            return _ensureDir(stateDir);
        var envPath = Quickshell.env("QS_STATE_" + widgetName.toUpperCase());
        return _ensureDir(envPath ? envPath : (stateDir + "/" + widgetName));
    }

    function getRunDir(widgetName) {
        if (!widgetName || widgetName === "lucretia" || widgetName === "serpantinum" || runDir.endsWith("/" + widgetName))
            return _ensureDir(runDir);
        var envPath = Quickshell.env("QS_RUN_" + widgetName.toUpperCase());
        return _ensureDir(envPath ? envPath : (runDir + "/" + widgetName));
    }

    function getLogDir(widgetName) {
        if (!widgetName || widgetName === "lucretia" || widgetName === "serpantinum" || logDir.endsWith("/" + widgetName))
            return _ensureDir(logDir);
        var envPath = Quickshell.env("QS_LOG_" + widgetName.toUpperCase());
        return _ensureDir(envPath ? envPath : (logDir + "/" + widgetName));
    }
}
