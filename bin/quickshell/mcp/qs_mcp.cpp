// qs_mcp — MCP (Model Context Protocol) server for Lucretia's qs_daemon.
// Prototype: stdio JSON-RPC 2.0 <-> qs_daemon.sock proxy.
// No QObject / no moc: blocking QLocalSocket, single-threaded by design.

#include <QCoreApplication>
#include <QLocalSocket>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonArray>
#include <QString>
#include <QStringList>
#include <QProcess>
#include <QProcessEnvironment>
#include <QElapsedTimer>
#include <QDateTime>
#include <QDir>
#include <QVector>
#include <cstdio>
#include <cstdlib>
#include <iostream>
#include <string>

static QString runtimeDir() {
    QString d = QString::fromUtf8(qgetenv("XDG_RUNTIME_DIR"));
    if (d.isEmpty()) d = "/tmp";
    return d;
}
static QString daemonSockPath() { return runtimeDir() + "/quickshell/qs_daemon.sock"; }
static QString shellQmlPath() {
    QString env = QString::fromUtf8(qgetenv("LUCRETIA_SHELL"));
    if (!env.isEmpty()) return env;
    return QString::fromUtf8(qgetenv("HOME")) + "/.config/niri/bin/quickshell/Shell.qml";
}

// niri only exports NIRI_SOCKET to its own children. An MCP client launched by an
// editor or a systemd unit usually has no such env, so discover the socket from
// $XDG_RUNTIME_DIR/niri.*.sock (niri names it niri.<wayland-display>.<pid>.sock).
static QString niriSocket() {
    QString env = QString::fromUtf8(qgetenv("NIRI_SOCKET"));
    if (!env.isEmpty()) return env;
    QDir d(runtimeDir());
    const auto entries = d.entryList({"niri.*.sock"}, QDir::Files | QDir::System);
    if (entries.isEmpty()) return {};
    return d.filePath(entries.first());
}

// ---------------------------------------------------------------- daemon client
struct DaemonClient {
    QLocalSocket sock;
    qint64 seq = 0;

    bool ensureConnected(QString* err) {
        if (sock.state() == QLocalSocket::ConnectedState) return true;
        sock.abort();
        sock.connectToServer(daemonSockPath());
        if (!sock.waitForConnected(1200)) {
            *err = QString("qs_daemon socket unreachable at %1 (%2)")
                       .arg(daemonSockPath(), sock.errorString());
            return false;
        }
        return true;
    }

    // One request/response round trip. Daemon replies with {"id","status","result"}.
    // A plain client never gets pushed {"event":...} frames because those are
    // only written to sockets that explicitly subscribed.
    QJsonObject call(const QString& target, const QString& action,
                     const QJsonObject& extra, QString* err, int timeoutMs = 4000) {
        if (!ensureConnected(err)) return {};
        const QString id = QString("mcp-%1").arg(++seq);
        QJsonObject req = extra;
        req["id"] = id;
        req["target"] = target;
        req["action"] = action;
        QByteArray payload = QJsonDocument(req).toJson(QJsonDocument::Compact) + "\n";
        if (sock.write(payload) < 0 || !sock.waitForBytesWritten(1000)) {
            *err = "write to qs_daemon failed";
            sock.abort();
            return {};
        }

        QElapsedTimer t; t.start();
        QByteArray buf;
        while (t.elapsed() < timeoutMs) {
            if (sock.bytesAvailable() == 0 && !sock.waitForReadyRead(timeoutMs - int(t.elapsed()))) {
                if (t.elapsed() >= timeoutMs) break;
                continue;
            }
            buf += sock.readAll();
            int nl;
            while ((nl = buf.indexOf('\n')) >= 0) {
                QByteArray line = buf.left(nl);
                buf.remove(0, nl + 1);
                auto doc = QJsonDocument::fromJson(line);
                if (!doc.isObject()) continue;
                QJsonObject o = doc.object();
                if (o.value("id").toString() == id) {
                    QJsonObject out;
                    out["status"] = o.value("status");
                    out["result"] = o.value("result");
                    return out;
                }
                // event frame or unrelated id: ignore, keep reading
            }
        }
        *err = QString("qs_daemon timeout after %1ms (target=%2 action=%3)")
                   .arg(timeoutMs).arg(target, action);
        sock.abort();
        return {};
    }
};

// ---------------------------------------------------------------- helpers
static QJsonObject okText(const QString& s) { QJsonObject o; o["text"] = s; return o; }

static QJsonObject runArgv(const QString& prog, const QStringList& args, int timeoutMs = 5000,
                            const QProcessEnvironment& extraEnv = QProcessEnvironment()) {
    QProcess p;
    if (!extraEnv.isEmpty()) p.setProcessEnvironment(extraEnv);
    p.start(prog, args);
    QJsonObject o;
    if (!p.waitForStarted(2000)) { o["text"] = "failed to start " + prog; o["error"] = true; return o; }
    if (!p.waitForFinished(timeoutMs)) { p.kill(); o["text"] = prog + " timed out"; o["error"] = true; return o; }
    o["text"] = QString::fromUtf8(p.readAllStandardOutput()).trimmed();
    QString errOut = QString::fromUtf8(p.readAllStandardError()).trimmed();
    if (!errOut.isEmpty()) o["stderr"] = errOut;
    o["error"] = (p.exitCode() != 0);
    return o;
}

// ---------------------------------------------------------------- tool catalog
struct Gates { bool allowWrite = false; bool allowSystem = false; };

// Services the agent may touch at all. Deliberately tiny.
static const QStringList kUserUnitAllowlist = {
    "pipewire.service", "wireplumber.service", "bluetooth.service",
    "qs-daemon.service", "networkmanager.service",
};

static QJsonArray toolDefinitions(const Gates& g) {
    QJsonArray tools;
    auto add = [&](const char* name, const char* desc, QJsonObject props, QJsonArray required) {
        QJsonObject schema;
        schema["type"] = "object";
        schema["properties"] = props;
        schema["required"] = required;
        QJsonObject t;
        t["name"] = name;
        t["description"] = desc;
        t["inputSchema"] = schema;
        tools.append(t);
    };

    add("desktop_status",
        "One-shot snapshot of the desktop: CPU/RAM/disk/net, current media, weather, "
        "focused workspace and app focus distribution. Read-only, ~1ms.",
        QJsonObject{}, QJsonArray());

    add("system_metrics", "Raw CPU/RAM/disk/network/temperature metrics from qs_daemon.",
        QJsonObject{}, QJsonArray());

    add("app_search", "Fuzzy-search installed desktop applications.",
        QJsonObject{{"query", QJsonObject{{"type","string"},{"description","search term"}}},
                    {"limit", QJsonObject{{"type","integer"},{"default",10}}}},
        QJsonArray{"query"});

    add("services_list", "List systemd services with active/sub state (read-only).",
        QJsonObject{{"only_active", QJsonObject{{"type","boolean"},{"default",false}}}},
        QJsonArray());

    add("focus_stats", "Window focus time statistics from the focus tracker SQLite DB.",
        QJsonObject{{"range", QJsonObject{{"type","string"},{"enum",QJsonArray{"today","week","all"}}}},
                    {"limit", QJsonObject{{"type","integer"},{"default",8}}}},
        QJsonArray());

    add("theme_list", "List available Lucretia themes and their color tokens.",
        QJsonObject{}, QJsonArray());

    add("workspaces", "List niri workspaces with focused/active flags (read-only).",
        QJsonObject{}, QJsonArray());

    if (g.allowWrite) {
        add("widget_toggle", "Open/close/toggle a Lucretia popup widget (launcher, clipboard, "
                             "network, volume, music, calendar, notes, settings, guide, ...).",
            QJsonObject{{"action", QJsonObject{{"type","string"},{"enum",QJsonArray{"open","close","toggle"}}}},
                        {"widget", QJsonObject{{"type","string"}}}},
            QJsonArray{"action","widget"});

        add("media_control", "Control the active MPRIS player: play/pause/next/prev/stop.",
            QJsonObject{{"command", QJsonObject{{"type","string"},
                        {"enum",QJsonArray{"playpause","play","pause","next","previous","stop"}}}},
                        {"arg1", QJsonObject{{"type","string"}}},
                        {"arg2", QJsonObject{{"type","string"}}}},
            QJsonArray{"command"});

        add("theme_apply", "Apply a named theme (runs Matugen + reloads shell colors).",
            QJsonObject{{"name", QJsonObject{{"type","string"}}}},
            QJsonArray{"name"});

        add("service_control", "Start/stop/restart one of a small allowlisted set of user units. "
                               "Never accepts arbitrary unit names.",
            QJsonObject{{"unit", QJsonObject{{"type","string"},{"enum",QJsonArray::fromStringList(kUserUnitAllowlist)}}},
                        {"command", QJsonObject{{"type","string"},{"enum",QJsonArray{"start","stop","restart"}}}}},
            QJsonArray{"unit","command"});
    }
    return tools;
}

// ---------------------------------------------------------------- tool execution
static QJsonObject execTool(const QString& name, const QJsonObject& a, DaemonClient& dc,
                            const Gates& g) {
    QString err;

    if (name == "system_metrics") {
        auto r = dc.call("sys", "fetch", {}, &err);
        if (r.isEmpty()) return okText(err);
        return QJsonObject{{"text", QString::fromUtf8(
            QJsonDocument(r.value("result").toObject()).toJson(QJsonDocument::Compact))}};
    }

    if (name == "desktop_status") {
        QJsonObject out;
        if (auto r = dc.call("sys", "fetch", {}, &err); !r.isEmpty()) out["system"] = r.value("result");
        if (auto r = dc.call("music", "fetch", {}, &err); !r.isEmpty()) out["media"] = r.value("result");
        if (auto r = dc.call("weather", "get", {}, &err); !r.isEmpty()) out["weather"] = r.value("result");
        QProcess p;
        QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
        const QString sock = niriSocket();
        if (!sock.isEmpty()) env.insert("NIRI_SOCKET", sock);
        p.setProcessEnvironment(env);
        p.start("niri", {"msg","-j","workspaces"});
        if (p.waitForFinished(1500)) {
            auto d = QJsonDocument::fromJson(p.readAllStandardOutput());
            if (d.isArray()) out["workspaces"] = d.array();
        }
        return QJsonObject{{"text", QString::fromUtf8(
            QJsonDocument(out).toJson(QJsonDocument::Indented))}};
    }

    if (name == "app_search") {
        QJsonObject req{{"query", a.value("query").toString()}};
        auto r = dc.call("apps", "search", req, &err);
        if (r.isEmpty()) return okText(err);
        QJsonArray arr = r.value("result").toArray();
        int limit = a.value("limit").toInt(10);
        while (arr.size() > limit) arr.removeLast();
        return QJsonObject{{"text", QString::fromUtf8(
            QJsonDocument(arr).toJson(QJsonDocument::Compact))}};
    }

    if (name == "services_list") {
        auto r = dc.call("services", "list", {}, &err, 8000);
        if (r.isEmpty()) return okText(err);
        QJsonArray arr = r.value("result").toArray();
        QJsonArray out;
        bool onlyActive = a.value("only_active").toBool(false);
        for (const auto& v : arr) {
            auto o = v.toObject();
            if (onlyActive && o.value("active").toString() != "active") continue;
            out.append(QJsonObject{{"unit", o["unit"]}, {"active", o["active"]},
                                   {"sub", o["sub"]}, {"desc", o["desc"]}});
        }
        return QJsonObject{{"text", QString::fromUtf8(
            QJsonDocument(out).toJson(QJsonDocument::Compact))}};
    }

    if (name == "focus_stats") {
        QJsonObject req{{"range", a.value("range").toString("today")},
                        {"limit", a.value("limit").toInt(8)}};
        auto r = dc.call("focustime", "get_stats", req, &err);
        if (r.isEmpty()) return okText(err);
        return QJsonObject{{"text", QString::fromUtf8(
            QJsonDocument(r.value("result").toObject()).toJson(QJsonDocument::Compact))}};
    }

    if (name == "theme_list") {
        auto r = dc.call("theme", "list_themes", {}, &err);
        if (r.isEmpty()) return okText(err);
        QJsonArray names;
        for (const auto& v : r.value("result").toArray()) {
            QString n = v.toObject().value("name").toString();
            if (!n.isEmpty()) names.append(n);
        }
        return QJsonObject{{"text", QString::fromUtf8(
            QJsonDocument(names).toJson(QJsonDocument::Compact))}};
    }

    if (name == "workspaces") {
        QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
        const QString sock = niriSocket();
        if (sock.isEmpty()) return QJsonObject{{"text", "niri socket not found in $XDG_RUNTIME_DIR"}, {"error", true}};
        env.insert("NIRI_SOCKET", sock);
        return runArgv("niri", {"msg","-j","workspaces"}, 4000, env);
    }

    // ---- write tools (gated behind --allow-write) ----
    if (!g.allowWrite) return QJsonObject{{"text", "refused: write tools disabled (start with --allow-write)"}, {"error", true}};

    if (name == "widget_toggle") {
        QString action = a.value("action").toString("toggle");
        QString widget = a.value("widget").toString();
        if (widget.isEmpty()) return QJsonObject{{"text","refused: widget required"},{"error",true}};
        return runArgv("quickshell",
                       {"-p", shellQmlPath(), "ipc", "call", "main", "handleCommand",
                        action, widget, ""});
    }

    if (name == "media_control") {
        QJsonObject req{{"command", a.value("command").toString()},
                        {"arg1", a.value("arg1").toString()},
                        {"arg2", a.value("arg2").toString()}};
        auto r = dc.call("music", "control", req, &err);
        if (r.isEmpty()) return okText(err);
        return okText("ok: " + a.value("command").toString());
    }

    if (name == "theme_apply") {
        auto r = dc.call("theme", "apply", {{"name", a.value("name").toString()}}, &err, 15000);
        if (r.isEmpty()) return okText(err);
        return okText(r.value("status").toString());
    }

    if (name == "service_control") {
        QString unit = a.value("unit").toString();
        QString cmd = a.value("command").toString();
        if (!kUserUnitAllowlist.contains(unit))
            return QJsonObject{{"text","refused: unit not allowlisted"},{"error",true}};
        if (!g.allowSystem && unit == "networkmanager.service")
            return QJsonObject{{"text","refused: system unit needs --allow-system"},{"error",true}};
        return runArgv("systemctl", {"--user", cmd, unit});
    }

    return QJsonObject{{"text","unknown tool: " + name},{"error",true}};
}

// ---------------------------------------------------------------- MCP loop
static void sendJson(const QJsonObject& o) {
    std::cout << QJsonDocument(o).toJson(QJsonDocument::Compact).toStdString() << "\n" << std::flush;
}

int main(int argc, char** argv) {
    QCoreApplication app(argc, argv);
    Gates gates;
    bool selftest = false;
    for (int i = 1; i < argc; ++i) {
        std::string s = argv[i];
        if (s == "--allow-write") gates.allowWrite = true;
        if (s == "--allow-system") { gates.allowSystem = true; gates.allowWrite = true; }
        if (s == "--selftest") selftest = true;
    }

    DaemonClient dc;

    // --selftest: exercise every read-only tool once and report timing + size.
    // This is the regression check to run after touching qs_daemon handlers,
    // because a missing action shows up here as a timeout, not as a broken UI.
    if (selftest) {
        struct Case { const char* tool; QJsonObject args; };
        const QVector<Case> cases = {
            {"desktop_status", {}},
            {"system_metrics", {}},
            {"app_search", {{"query", "term"}, {"limit", 3}}},
            {"services_list", {{"only_active", true}}},
            {"focus_stats", {{"range", "today"}, {"limit", 3}}},
            {"theme_list", {}},
            {"workspaces", {}},
        };
        int bad = 0;
        for (const auto& c : cases) {
            QElapsedTimer t; t.start();
            QJsonObject r = execTool(c.tool, c.args, dc, gates);
            const QString txt = r.value("text").toString();
            const bool err = r.value("error").toBool() || txt.startsWith("qs_daemon timeout")
                             || txt.isEmpty();
            if (err) ++bad;
            std::printf("%s %-16s %5lldms  %s\n", err ? "FAIL" : "ok  ", c.tool,
                        (long long)t.elapsed(), txt.left(90).toStdString().c_str());
        }
        std::printf("\n%d/%d tools healthy\n", int(cases.size()) - bad, int(cases.size()));
        return bad == 0 ? 0 : 1;
    }

    std::string line;
    while (std::getline(std::cin, line)) {
        if (line.empty()) continue;
        auto doc = QJsonDocument::fromJson(QByteArray::fromStdString(line));
        if (!doc.isObject()) continue;
        QJsonObject req = doc.object();
        QString method = req.value("method").toString();
        QJsonValue idv = req.value("id");
        const bool isNotification = idv.isUndefined() || idv.isNull();

        QJsonObject resp;
        resp["jsonrpc"] = "2.0";
        if (!isNotification) resp["id"] = idv;

        auto reply = [&](const QJsonObject& result) {
            if (isNotification) return;
            QJsonObject r = resp; r["result"] = result; sendJson(r);
        };
        auto fail = [&](int code, const QString& msg) {
            if (isNotification) return;
            QJsonObject r = resp;
            r["error"] = QJsonObject{{"code", code}, {"message", msg}};
            sendJson(r);
        };

        if (method == "initialize") {
            reply(QJsonObject{
                {"protocolVersion", "2024-11-05"},
                {"capabilities", QJsonObject{{"tools", QJsonObject{{"listChanged", false}}}}},
                {"serverInfo", QJsonObject{{"name", "lucretia-qs-mcp"},
                                           {"version", "0.1.0-prototype"}}}});
        } else if (method == "notifications/initialized") {
            continue;
        } else if (method == "ping") {
            reply(QJsonObject{});
        } else if (method == "tools/list") {
            reply(QJsonObject{{"tools", toolDefinitions(gates)}});
        } else if (method == "tools/call") {
            QJsonObject params = req.value("params").toObject();
            QString name = params.value("name").toString();
            QJsonObject args = params.value("arguments").toObject();
            QJsonObject content = execTool(name, args, dc, gates);
            QJsonObject text;
            text["type"] = "text";
            text["text"] = content.value("text").toString();
            QJsonObject result;
            result["content"] = QJsonArray{text};
            result["isError"] = content.value("error").toBool(false);
            reply(result);
        } else {
            fail(-32601, "method not found: " + method);
        }
    }
    return 0;
}
