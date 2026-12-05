// qs_mcp — MCP (Model Context Protocol) server for Lucretia's qs_daemon.
//
// Speaks JSON-RPC 2.0 over stdin/stdout and proxies into qs_daemon.sock plus a
// few narrow CLI tools. Deliberately NOT a QObject: no moc, no event loop beyond
// what the blocking socket and QProcess need, so it starts in ~3 ms and can be
// spawned per-session by an MCP client.
//
// Permission model: flags only, never a config file. An agent that can write
// files could otherwise grant itself write access by editing a JSON file, which
// defeats the gate. Everything that mutates the desktop is behind --allow-write.
//
// stdout carries protocol frames and nothing else. All diagnostics go to stderr,
// since one stray printf would corrupt the stream and break the client's parser.

#include <QCoreApplication>
#include <QDir>
#include <QElapsedTimer>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLocalSocket>
#include <QProcess>
#include <QProcessEnvironment>
#include <QStandardPaths>
#include <QString>
#include <QStringList>
#include <QVector>

#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <iostream>
#include <string>

static constexpr const char* kServerName = "lucretia-qs-mcp";
static constexpr const char* kServerVersion = "0.2.0";
static constexpr const char* kProtocolVersion = "2024-11-05";

// ---------------------------------------------------------------- diagnostics
static bool gDebug = false;
static void logDebug(const QString& msg) {
    if (!gDebug) return;
    std::fprintf(stderr, "[qs_mcp] %s\n", msg.toUtf8().constData());
}

// ---------------------------------------------------------------- paths
static QString runtimeDir() {
    QString d = QString::fromUtf8(qgetenv("XDG_RUNTIME_DIR"));
    if (d.isEmpty()) d = "/tmp";
    return d;
}
static QString daemonSockPath() { return runtimeDir() + "/quickshell/qs_daemon.sock"; }

static QString shellQmlPath() {
    const QString env = QString::fromUtf8(qgetenv("LUCRETIA_SHELL"));
    if (!env.isEmpty()) return env;
    return QString::fromUtf8(qgetenv("HOME")) + "/.config/niri/bin/quickshell/Shell.qml";
}

// niri exports NIRI_SOCKET only to its own children. An MCP client started by an
// editor or a systemd unit inherits no such env, so discover the socket instead
// of assuming it: niri names it niri.<wayland-display>.<pid>.sock.
static QString niriSocket() {
    const QString env = QString::fromUtf8(qgetenv("NIRI_SOCKET"));
    if (!env.isEmpty()) return env;
    QDir d(runtimeDir());
    const auto entries = d.entryList({"niri.*.sock"}, QDir::Files | QDir::System, QDir::Time);
    if (entries.isEmpty()) return {};
    return d.filePath(entries.first());
}

// Same problem one layer down: WAYLAND_DISPLAY is inherited from the compositor's
// environment, so a GUI child of an editor (or of a systemd unit) has none, and
// every wlroots client — grim, wl-copy, quickshell — then fails with "failed to
// create display". Derive it from $XDG_RUNTIME_DIR. Only bare wayland-N sockets
// count: that directory also holds wayland-1.lock and app-owned sockets such as
// wayland-1-awww-daemon.sock, which are not displays.
static QString waylandDisplay() {
    const QString env = QString::fromUtf8(qgetenv("WAYLAND_DISPLAY"));
    if (!env.isEmpty()) return env;
    QDir d(runtimeDir());
    const auto entries = d.entryList({"wayland-*"}, QDir::Files | QDir::System, QDir::Time);
    for (const QString& name : entries) {
        const QString rest = name.mid(QStringLiteral("wayland-").size());
        bool numeric = !rest.isEmpty();
        for (const QChar c : rest)
            if (!c.isDigit()) { numeric = false; break; }
        if (numeric) return name;
    }
    return {};
}

// Everything a GUI-adjacent subprocess needs that a sandboxed MCP client loses.
static QProcessEnvironment runtimeEnv() {
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    const QString niri = niriSocket();
    if (!niri.isEmpty()) env.insert("NIRI_SOCKET", niri);
    const QString wl = waylandDisplay();
    if (!wl.isEmpty()) env.insert("WAYLAND_DISPLAY", wl);
    if (!env.contains("XDG_RUNTIME_DIR")) env.insert("XDG_RUNTIME_DIR", runtimeDir());
    return env;
}

// ---------------------------------------------------------------- daemon client
class DaemonClient {
public:
    // One request/response round trip. qs_daemon answers {"id","status","result"};
    // a client that never subscribes receives no unsolicited "event" frames, so
    // any frame with a different id is stale and safely dropped.
    QJsonObject call(const QString& target, const QString& action,
                     const QJsonObject& extra, QString* err, int timeoutMs = 4000) {
        if (!ensureConnected(err)) return {};

        const QString id = QString("mcp-%1").arg(++seq_);
        QJsonObject req = extra;
        req["id"] = id;
        req["target"] = target;
        req["action"] = action;

        const QByteArray payload = QJsonDocument(req).toJson(QJsonDocument::Compact) + "\n";
        if (sock_.write(payload) < 0 || !sock_.waitForBytesWritten(1000)) {
            *err = "write to qs_daemon failed: " + sock_.errorString();
            sock_.abort();
            return {};
        }

        QElapsedTimer t;
        t.start();
        QByteArray buf;
        while (t.elapsed() < timeoutMs) {
            const int remaining = timeoutMs - int(t.elapsed());
            if (sock_.bytesAvailable() == 0 && !sock_.waitForReadyRead(qMax(1, remaining))) {
                if (t.elapsed() >= timeoutMs) break;
                continue;
            }
            buf += sock_.readAll();
            int nl;
            while ((nl = buf.indexOf('\n')) >= 0) {
                const QByteArray line = buf.left(nl);
                buf.remove(0, nl + 1);
                const auto doc = QJsonDocument::fromJson(line);
                if (!doc.isObject()) continue;
                const QJsonObject o = doc.object();
                if (o.value("id").toString() != id) continue;
                QJsonObject out;
                out["status"] = o.value("status");
                out["result"] = o.value("result");
                return out;
            }
        }
        *err = QString("qs_daemon timed out after %1 ms (target=%2 action=%3)")
                   .arg(timeoutMs).arg(target, action);
        // A dropped frame leaves the socket out of step with our expectation, so
        // discard the connection rather than risk reading a stale reply later.
        sock_.abort();
        return {};
    }

private:
    bool ensureConnected(QString* err) {
        if (sock_.state() == QLocalSocket::ConnectedState) return true;
        sock_.abort();
        sock_.connectToServer(daemonSockPath());
        if (!sock_.waitForConnected(1200)) {
            *err = QString("qs_daemon unreachable at %1 (%2)")
                       .arg(daemonSockPath(), sock_.errorString());
            return false;
        }
        logDebug("connected to qs_daemon");
        return true;
    }

    QLocalSocket sock_;
    qint64 seq_ = 0;
};

// ---------------------------------------------------------------- process helpers
struct ToolResult {
    QString text;
    bool isError = false;
    QJsonObject meta;  // extra keys merged into the MCP result
};

static ToolResult ok(const QString& text) { return ToolResult{text, false, {}}; }
static ToolResult fail(const QString& text) { return ToolResult{text, true, {}}; }

static QString compact(const QJsonValue& v) {
    if (v.isArray()) return QString::fromUtf8(QJsonDocument(v.toArray()).toJson(QJsonDocument::Compact));
    if (v.isObject()) return QString::fromUtf8(QJsonDocument(v.toObject()).toJson(QJsonDocument::Compact));
    return v.toVariant().toString();
}

static ToolResult runArgv(const QString& prog, const QStringList& args, int timeoutMs = 5000,
                          const QProcessEnvironment& env = QProcessEnvironment()) {
    QProcess p;
    if (!env.isEmpty()) p.setProcessEnvironment(env);
    p.start(prog, args);
    if (!p.waitForStarted(2000))
        return fail(QString("failed to start %1: %2").arg(prog, p.errorString()));
    if (!p.waitForFinished(timeoutMs)) {
        p.kill();
        p.waitForFinished(500);
        return fail(QString("%1 timed out after %2 ms").arg(prog).arg(timeoutMs));
    }
    const QString out = QString::fromUtf8(p.readAllStandardOutput()).trimmed();
    const QString errOut = QString::fromUtf8(p.readAllStandardError()).trimmed();
    if (p.exitCode() != 0) {
        QString msg = QString("%1 exited %2").arg(prog).arg(p.exitCode());
        if (!errOut.isEmpty()) msg += ": " + errOut;
        else if (!out.isEmpty()) msg += ": " + out;
        return fail(msg);
    }
    if (!errOut.isEmpty()) logDebug(prog + " stderr: " + errOut);
    return ok(out);
}

// ---------------------------------------------------------------- permissions
struct Gates {
    bool allowWrite = false;      // mutate the desktop
    bool allowSystem = false;     // implies allowWrite; system (non --user) units
    bool allowClipboard = false;  // read clipboard history: sensitive content
};

// Units the agent may touch at all. Fixed list: an arbitrary unit name passed
// through to systemctl is a root-equivalent primitive once a prompt is injected.
static const QStringList kUnitAllowlist = {
    "pipewire.service", "wireplumber.service", "bluetooth.service",
    "qs-daemon.service", "networkmanager.service",
};

// ---------------------------------------------------------------- tool catalog
struct ToolDef {
    const char* name;
    const char* description;
    QJsonObject props;
    QJsonArray required;
    bool readOnly;
    bool needsWrite;
    bool needsClipboard;
};

static QVector<ToolDef> allTools() {
    QVector<ToolDef> t;

    t.push_back({"desktop_status",
        "One snapshot of the desktop: CPU/RAM/disk/net, media, weather, workspaces and "
        "the focused window. Prefer this over several narrower calls.",
        {}, {}, true, false, false});

    t.push_back({"system_metrics",
        "CPU percent, RAM, disk, network rates and temperature from qs_daemon.",
        {}, {}, true, false, false});

    t.push_back({"app_search",
        "Fuzzy-search installed applications. Returns exec, icon, and whether the app "
        "already has a window open (plus its window/workspace id).",
        QJsonObject{
            {"query", QJsonObject{{"type", "string"}, {"description", "search term"}}},
            {"limit", QJsonObject{{"type", "integer"}, {"default", 10}, {"maximum", 50}}}},
        QJsonArray{"query"}, true, false, false});

    t.push_back({"services_list",
        "List systemd user and system services with their state.",
        QJsonObject{
            {"only_active", QJsonObject{{"type", "boolean"}, {"default", false}}},
            {"limit", QJsonObject{{"type", "integer"}, {"default", 40}, {"maximum", 400}}}},
        {}, true, false, false});

    t.push_back({"focus_stats",
        "Per-application focus time from the focus tracker database.",
        QJsonObject{
            {"range", QJsonObject{{"type", "string"}, {"enum", QJsonArray{"today", "week", "all"}}}},
            {"limit", QJsonObject{{"type", "integer"}, {"default", 8}, {"maximum", 50}}}},
        {}, true, false, false});

    t.push_back({"theme_list",
        "Names of every theme available to the shell.",
        {}, {}, true, false, false});

    t.push_back({"workspaces",
        "niri workspaces with focused/active flags.",
        {}, {}, true, false, false});

    t.push_back({"clipboard_history",
        "Recent clipboard entries. Text entries only; image entries are reported "
        "as a placeholder. This is sensitive content, so it must be enabled.",
        QJsonObject{
            {"limit", QJsonObject{{"type", "integer"}, {"default", 10}, {"maximum", 50}}}},
        {}, true, false, true});

    t.push_back({"widget_toggle",
        "Open, close, or toggle a Lucretia popup widget (launcher, clipboard, network, "
        "volume, music, calendar, notes, settings, guide, wallpaper, system).",
        QJsonObject{
            {"action", QJsonObject{{"type", "string"}, {"enum", QJsonArray{"open", "close", "toggle"}}}},
            {"widget", QJsonObject{{"type", "string"}}}},
        QJsonArray{"action", "widget"}, false, true, false});

    t.push_back({"media_control",
        "Control the active MPRIS player.",
        QJsonObject{
            {"command", QJsonObject{{"type", "string"},
                {"enum", QJsonArray{"playpause", "play", "pause", "next", "previous", "stop"}}}}},
        QJsonArray{"command"}, false, true, false});

    t.push_back({"theme_apply",
        "Apply a named theme. Runs the full Matugen pipeline, so it can take seconds.",
        QJsonObject{{"name", QJsonObject{{"type", "string"}}}},
        QJsonArray{"name"}, false, true, false});

    t.push_back({"volume_control",
        "Set or step the default sink volume, or mute it.",
        QJsonObject{
            {"action", QJsonObject{{"type", "string"},
                {"enum", QJsonArray{"set", "up", "down", "mute", "unmute", "toggle_mute"}}}},
            {"percent", QJsonObject{{"type", "integer"}, {"minimum", 0}, {"maximum", 150}}}},
        QJsonArray{"action"}, false, true, false});

    t.push_back({"notification_send",
        "Show a desktop notification.",
        QJsonObject{
            {"summary", QJsonObject{{"type", "string"}}},
            {"body", QJsonObject{{"type", "string"}}},
            {"urgency", QJsonObject{{"type", "string"}, {"enum", QJsonArray{"low", "normal", "critical"}}}}},
        QJsonArray{"summary"}, false, true, false});

    t.push_back({"screenshot",
        "Capture the focused output to a PNG and return its path.",
        QJsonObject{
            {"output", QJsonObject{{"type", "string"},
                {"description", "absolute path; defaults under $XDG_RUNTIME_DIR/lucretia"}}}},
        {}, false, true, false});

    t.push_back({"service_control",
        "Start, stop or restart one unit from a fixed allowlist of user units.",
        QJsonObject{
            {"unit", QJsonObject{{"type", "string"}, {"enum", QJsonArray::fromStringList(kUnitAllowlist)}}},
            {"command", QJsonObject{{"type", "string"}, {"enum", QJsonArray{"start", "stop", "restart"}}}}},
        QJsonArray{"unit", "command"}, false, true, false});

    return t;
}

static bool visible(const ToolDef& t, const Gates& g) {
    if (t.needsClipboard && !g.allowClipboard) return false;
    if (t.needsWrite && !g.allowWrite) return false;
    return true;
}

static QJsonArray toolDefinitions(const Gates& g) {
    QJsonArray arr;
    for (const auto& t : allTools()) {
        if (!visible(t, g)) continue;
        QJsonObject annotations{
            {"title", QString(t.name)},
            {"readOnlyHint", t.readOnly},
            {"destructiveHint", !t.readOnly},
            {"idempotentHint", t.readOnly},
        };
        QJsonObject schema;
        schema["type"] = "object";
        schema["properties"] = t.props;
        schema["required"] = t.required;
        schema["additionalProperties"] = false;

        QJsonObject o;
        o["name"] = QString(t.name);
        o["description"] = QString(t.description);
        o["inputSchema"] = schema;
        o["annotations"] = annotations;
        arr.append(o);
    }
    return arr;
}

// ---------------------------------------------------------------- tool execution
static ToolResult execTool(const QString& name, const QJsonObject& a, DaemonClient& dc,
                           const Gates& g) {
    QString err;

    // Reject unknown names before the permission gate, otherwise a typo reports
    // "needs --allow-write" and sends the caller chasing the wrong problem.
    bool known = false;
    bool toolNeedsWrite = false;
    bool toolNeedsClipboard = false;
    for (const auto& t : allTools()) {
        if (QString(t.name) != name) continue;
        known = true;
        toolNeedsWrite = t.needsWrite;
        toolNeedsClipboard = t.needsClipboard;
        break;
    }
    if (!known) return fail("unknown tool: " + name);
    if (toolNeedsClipboard && !g.allowClipboard)
        return fail("refused: '" + name + "' needs --allow-clipboard");
    if (toolNeedsWrite && !g.allowWrite)
        return fail("refused: '" + name + "' needs --allow-write");

    // ---------------- read-only ----------------
    if (name == "system_metrics") {
        const auto r = dc.call("sys", "fetch", {}, &err);
        if (r.isEmpty()) return fail(err);
        return ok(compact(r.value("result")));
    }

    if (name == "desktop_status") {
        QJsonObject out;
        if (auto r = dc.call("sys", "fetch", {}, &err); !r.isEmpty()) out["system"] = r.value("result");
        if (auto r = dc.call("music", "fetch", {}, &err); !r.isEmpty()) out["media"] = r.value("result");
        if (auto r = dc.call("weather", "get", {}, &err); !r.isEmpty()) out["weather"] = r.value("result");

        const QProcessEnvironment env = runtimeEnv();
        auto ws = runArgv("niri", {"msg", "-j", "workspaces"}, 1500, env);
        if (!ws.isError) {
            const auto doc = QJsonDocument::fromJson(ws.text.toUtf8());
            if (doc.isArray()) out["workspaces"] = doc.array();
        }
        auto fw = runArgv("niri", {"msg", "-j", "focused-window"}, 1500, env);
        if (!fw.isError) {
            const auto doc = QJsonDocument::fromJson(fw.text.toUtf8());
            if (doc.isObject()) out["focused_window"] = doc.object();
        }
        return ok(QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Indented)));
    }

    if (name == "app_search") {
        const auto r = dc.call("apps", "search", {{"query", a.value("query").toString()}}, &err);
        if (r.isEmpty()) return fail(err);
        QJsonArray arr = r.value("result").toArray();
        const int limit = qBound(1, a.value("limit").toInt(10), 50);
        while (arr.size() > limit) arr.removeLast();
        return ok(compact(arr));
    }

    if (name == "services_list") {
        const auto r = dc.call("services", "list", {}, &err, 8000);
        if (r.isEmpty()) return fail(err);
        const QJsonArray arr = r.value("result").toArray();
        const bool onlyActive = a.value("only_active").toBool(false);
        const int limit = qBound(1, a.value("limit").toInt(40), 400);
        QJsonArray out;
        for (const auto& v : arr) {
            const auto o = v.toObject();
            if (onlyActive && o.value("active").toString() != "active") continue;
            if (out.size() >= limit) break;
            out.append(QJsonObject{{"unit", o["unit"]}, {"active", o["active"]},
                                   {"sub", o["sub"]}, {"desc", o["desc"]}});
        }
        QJsonObject meta{{"total", arr.size()}, {"returned", out.size()}};
        ToolResult res = ok(compact(out));
        res.meta = meta;
        return res;
    }

    if (name == "focus_stats") {
        const QJsonObject req{{"range", a.value("range").toString("today")},
                              {"limit", qBound(1, a.value("limit").toInt(8), 50)}};
        const auto r = dc.call("focustime", "get_stats", req, &err);
        if (r.isEmpty()) return fail(err);
        return ok(compact(r.value("result")));
    }

    if (name == "theme_list") {
        const auto r = dc.call("theme", "list_themes", {}, &err);
        if (r.isEmpty()) return fail(err);
        QJsonArray names;
        for (const auto& v : r.value("result").toArray()) {
            const QString n = v.toObject().value("name").toString();
            if (!n.isEmpty()) names.append(n);
        }
        return ok(compact(names));
    }

    if (name == "workspaces") {
        if (niriSocket().isEmpty()) return fail("niri socket not found under $XDG_RUNTIME_DIR");
        return runArgv("niri", {"msg", "-j", "workspaces"}, 4000, runtimeEnv());
    }

    if (name == "clipboard_history") {
        const int limit = qBound(1, a.value("limit").toInt(10), 50);
        const auto r = dc.call("clipboard", "fetch",
                               {{"offset", 0}, {"limit", limit}, {"cache_dir", ""}}, &err, 8000);
        if (r.isEmpty()) return fail(err);
        return ok(compact(r.value("result")));
    }

    // ---------------- mutating (gated) ----------------
    if (!g.allowWrite)
        return fail("refused: mutating tools need --allow-write");

    if (name == "widget_toggle") {
        const QString action = a.value("action").toString("toggle");
        const QString widget = a.value("widget").toString();
        if (widget.isEmpty()) return fail("refused: widget is required");
        // `quickshell ipc call` costs ~43 ms because it boots a CLI frontend to
        // talk to the running shell; there is no lighter public path.
        auto r = runArgv("quickshell",
                         {"-p", shellQmlPath(), "ipc", "call", "main", "handleCommand",
                          action, widget, ""},
                         6000, runtimeEnv());
        if (!r.isError && r.text.isEmpty()) r.text = QString("ok: %1 %2").arg(action, widget);
        return r;
    }

    if (name == "media_control") {
        const QJsonObject req{{"command", a.value("command").toString()}};
        const auto r = dc.call("music", "control", req, &err);
        if (r.isEmpty()) return fail(err);
        return ok("ok: " + a.value("command").toString());
    }

    if (name == "theme_apply") {
        const QString n = a.value("name").toString();
        if (n.isEmpty()) return fail("refused: name is required");
        const auto r = dc.call("theme", "apply", {{"name", n}}, &err, 20000);
        if (r.isEmpty()) return fail(err);
        const QString status = r.value("status").toString();
        if (status != "success") return fail("theme apply failed: " + status);
        return ok("applied: " + n);
    }

    if (name == "volume_control") {
        const QString action = a.value("action").toString();
        QStringList args;
        if (action == "set") {
            const int pct = qBound(0, a.value("percent").toInt(50), 150);
            args = {"set-volume", "@DEFAULT_AUDIO_SINK@", QString("%1%").arg(pct)};
        } else if (action == "up") {
            args = {"set-volume", "-l", "1.5", "@DEFAULT_AUDIO_SINK@", "5%+"};
        } else if (action == "down") {
            args = {"set-volume", "@DEFAULT_AUDIO_SINK@", "5%-"};
        } else if (action == "mute") {
            args = {"set-mute", "@DEFAULT_AUDIO_SINK@", "1"};
        } else if (action == "unmute") {
            args = {"set-mute", "@DEFAULT_AUDIO_SINK@", "0"};
        } else if (action == "toggle_mute") {
            args = {"set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"};
        } else {
            return fail("refused: unknown action '" + action + "'");
        }
        auto r = runArgv("wpctl", args, 4000, runtimeEnv());
        if (r.isError) return r;
        // Report the resulting level so the caller does not have to re-read it.
        auto get = runArgv("wpctl", {"get-volume", "@DEFAULT_AUDIO_SINK@"}, 3000, runtimeEnv());
        return ok(get.isError ? QString("ok: %1").arg(action) : get.text);
    }

    if (name == "notification_send") {
        const QString summary = a.value("summary").toString();
        if (summary.isEmpty()) return fail("refused: summary is required");
        QStringList args{"-a", "Lucretia", summary};
        const QString body = a.value("body").toString();
        if (!body.isEmpty()) args << body;
        const QString urgency = a.value("urgency").toString("normal");
        if (urgency != "normal") args << "-u" << urgency;
        auto r = runArgv("notify-send", args, 4000, runtimeEnv());
        if (r.isError) return r;
        return ok("sent: " + summary);
    }

    if (name == "screenshot") {
        QString out = a.value("output").toString();
        if (out.isEmpty()) {
            const QString dir = runtimeDir() + "/lucretia";
            QDir().mkpath(dir);
            out = dir + "/mcp-screenshot.png";
        }
        if (!out.startsWith('/')) return fail("refused: output must be an absolute path");
        QDir().mkpath(QFileInfo(out).absolutePath());
        auto r = runArgv("grim", {out}, 6000, runtimeEnv());
        if (r.isError) return r;
        if (!QFileInfo::exists(out)) return fail("grim reported success but " + out + " is missing");
        return ok(out);
    }

    if (name == "service_control") {
        const QString unit = a.value("unit").toString();
        const QString cmd = a.value("command").toString();
        if (!kUnitAllowlist.contains(unit)) return fail("refused: unit not in allowlist");
        if (unit == "networkmanager.service" && !g.allowSystem)
            return fail("refused: system unit needs --allow-system");
        auto r = runArgv("systemctl", {"--user", cmd, unit}, 15000, runtimeEnv());
        if (r.isError) return r;
        return ok(QString("%1 %2").arg(cmd, unit));
    }

    return fail("unknown tool: " + name);
}

// ---------------------------------------------------------------- cli modes
static void printHelp() {
    std::printf(
        "qs_mcp %s — MCP server exposing Lucretia's qs_daemon to AI agents\n\n"
        "usage: qs_mcp [flags]\n\n"
        "  (no flags)        read-only tools, MCP over stdin/stdout\n"
        "  --allow-write     enable tools that mutate the desktop\n"
        "  --allow-system    also allow system (non --user) units; implies --allow-write\n"
        "  --allow-clipboard allow reading clipboard history (sensitive)\n"
        "  --selftest        run every read-only tool once; exit 1 on any failure\n"
        "  --list-tools      print the tool catalog and exit\n"
        "  --version         print version and exit\n"
        "  --help            this text\n\n"
        "Environment:\n"
        "  QS_MCP_DEBUG=1    log connection and subprocess detail to stderr\n\n"
        "Permissions are flags only, never a config file: an agent that can write\n"
        "files must not be able to grant itself write access.\n",
        kServerVersion);
}

static void printTools(const Gates& g) {
    std::printf("qs_mcp %s — %d of %zu tools visible with the current gates\n\n",
                kServerVersion, int(toolDefinitions(g).size()), size_t(allTools().size()));
    for (const auto& t : allTools()) {
        if (!visible(t, g)) continue;
        const char* tag = t.needsWrite ? "write" : (t.needsClipboard ? "clipb" : "read ");
        std::printf("  [%s] %-18s %s\n", tag, t.name, t.description);
    }
}

// ---------------------------------------------------------------- mcp loop
static void sendJson(const QJsonObject& o) {
    std::cout << QJsonDocument(o).toJson(QJsonDocument::Compact).toStdString()
              << "\n" << std::flush;
    if (!std::cout) std::exit(0);  // client closed the pipe
}

int main(int argc, char** argv) {
    QCoreApplication app(argc, argv);
    std::signal(SIGPIPE, SIG_IGN);

    Gates gates;
    bool selftest = false;
    bool listTools = false;

    for (int i = 1; i < argc; ++i) {
        const std::string s = argv[i];
        if (s == "--allow-write") gates.allowWrite = true;
        else if (s == "--allow-system") { gates.allowSystem = true; gates.allowWrite = true; }
        else if (s == "--allow-clipboard") gates.allowClipboard = true;
        else if (s == "--selftest") selftest = true;
        else if (s == "--list-tools") listTools = true;
        else if (s == "--version") { std::printf("%s\n", kServerVersion); return 0; }
        else if (s == "--help" || s == "-h") { printHelp(); return 0; }
        else {
            std::fprintf(stderr, "qs_mcp: unknown flag '%s' (try --help)\n", s.c_str());
            return 2;
        }
    }
    gDebug = !QString::fromUtf8(qgetenv("QS_MCP_DEBUG")).isEmpty();

    DaemonClient dc;

    if (listTools) { printTools(gates); return 0; }

    // Exercises every read-only tool once. This is the regression check to run
    // after touching qs_daemon handlers: a missing action surfaces here as a
    // timeout rather than as a subtly dead popup somewhere in the shell.
    if (selftest) {
        struct Case { const char* tool; QJsonObject args; };
        const QVector<Case> cases = {
            {"desktop_status", {}},
            {"system_metrics", {}},
            {"app_search", {{"query", "term"}, {"limit", 3}}},
            {"services_list", {{"only_active", true}, {"limit", 5}}},
            {"focus_stats", {{"range", "today"}, {"limit", 3}}},
            {"theme_list", {}},
            {"workspaces", {}},
        };
        int bad = 0;
        int total = 0;
        for (const auto& c : cases) {
            QElapsedTimer t;
            t.start();
            const ToolResult r = execTool(c.tool, c.args, dc, gates);
            const bool isBad = r.isError || r.text.isEmpty();
            if (isBad) ++bad;
            ++total;
            std::printf("%s %-16s %5lldms  %s\n", isBad ? "FAIL" : "ok  ", c.tool,
                        static_cast<long long>(t.elapsed()),
                        r.text.left(88).replace('\n', ' ').toStdString().c_str());
        }
        if (gates.allowClipboard) {
            QElapsedTimer t;
            t.start();
            const ToolResult r = execTool("clipboard_history", {{"limit", 3}}, dc, gates);
            const bool isBad = r.isError;
            if (isBad) ++bad;
            ++total;
            std::printf("%s %-16s %5lldms  %s\n", isBad ? "FAIL" : "ok  ", "clipboard_history",
                        static_cast<long long>(t.elapsed()),
                        r.text.left(88).replace('\n', ' ').toStdString().c_str());
        }
        std::printf("\n%d/%d tools healthy\n", total - bad, total);
        return bad == 0 ? 0 : 1;
    }

    std::string line;
    while (std::getline(std::cin, line)) {
        if (line.empty()) continue;
        const auto doc = QJsonDocument::fromJson(QByteArray::fromStdString(line));
        if (!doc.isObject()) {
            sendJson(QJsonObject{{"jsonrpc", "2.0"}, {"id", QJsonValue()},
                                 {"error", QJsonObject{{"code", -32700}, {"message", "parse error"}}}});
            continue;
        }
        const QJsonObject req = doc.object();
        const QString method = req.value("method").toString();
        const QJsonValue idv = req.value("id");
        const bool isNotification = idv.isUndefined() || idv.isNull();

        QJsonObject head;
        head["jsonrpc"] = "2.0";
        if (!isNotification) head["id"] = idv;

        auto reply = [&](const QJsonObject& result) {
            if (isNotification) return;
            QJsonObject r = head;
            r["result"] = result;
            sendJson(r);
        };
        auto failRpc = [&](int code, const QString& msg) {
            if (isNotification) return;
            QJsonObject r = head;
            r["error"] = QJsonObject{{"code", code}, {"message", msg}};
            sendJson(r);
        };

        if (method == "initialize") {
            const QString clientVersion =
                req.value("params").toObject().value("protocolVersion").toString();
            logDebug("initialize from client protocolVersion=" + clientVersion);
            reply(QJsonObject{
                {"protocolVersion", kProtocolVersion},
                {"capabilities", QJsonObject{
                    {"tools", QJsonObject{{"listChanged", false}}}}},
                {"serverInfo", QJsonObject{{"name", kServerName}, {"version", kServerVersion}}},
                {"instructions",
                 QString("Lucretia desktop control. %1 tools visible. "
                         "Start with desktop_status for a full snapshot; it is one call "
                         "instead of six. Mutating tools are disabled unless the server "
                         "was launched with --allow-write.")
                     .arg(toolDefinitions(gates).size())},
            });
        } else if (method == "notifications/initialized" ||
                   method == "notifications/cancelled" ||
                   method.startsWith("notifications/")) {
            // Nothing to do: this server never emits progress or list changes.
            continue;
        } else if (method == "ping") {
            reply(QJsonObject{});
        } else if (method == "tools/list") {
            reply(QJsonObject{{"tools", toolDefinitions(gates)}});
        } else if (method == "tools/call") {
            const QJsonObject params = req.value("params").toObject();
            const QString name = params.value("name").toString();
            const QJsonObject args = params.value("arguments").toObject();
            logDebug("tools/call " + name);

            const ToolResult r = execTool(name, args, dc, gates);
            QJsonObject text;
            text["type"] = "text";
            text["text"] = r.text;

            QJsonObject result;
            result["content"] = QJsonArray{text};
            result["isError"] = r.isError;
            for (auto it = r.meta.begin(); it != r.meta.end(); ++it)
                result[it.key()] = it.value();
            reply(result);
        } else {
            failRpc(-32601, "method not found: " + method);
        }
    }
    return 0;
}
