import QtQuick

// Calibre sync: the sync button, as an AppLoad app on the reMarkable.
//
// The app does not touch the network itself (network calls from an AppLoad app can crash
// the reMarkable interface). It writes /run/calibre-sync/request; a systemd path unit
// (set up by start.sh) then runs calibre-sync.sh, which writes its progress to
// /run/calibre-sync/status. The app only reads and writes those small files, which needs
// QML_XHR_ALLOW_FILE_READ/WRITE (also set by start.sh).
Rectangle {
    id: root
    anchors.fill: parent
    color: "white"

    signal close
    function unloading() {}

    readonly property string dataDir: "/home/root/.local/share/calibre-sync"
    readonly property string runDir: "/run/calibre-sync"

    property bool nl: true
    property string shelf: ""
    property string folder: "Calibre"
    property bool configured: false
    property string lastTime: ""
    property string lastText: ""
    property string state_: "idle"      // idle | waiting | busy | done | error | nohelper
    property string message: ""
    property real sentAt: 0

    function tr(n, e) { return nl ? n : e }

    // ---- files (XMLHttpRequest on file://)
    function read(path, cb) {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() {
            if (x.readyState !== XMLHttpRequest.DONE) return
            var t = ""
            try { t = x.responseText || "" } catch (e) { t = "" }
            cb(t)
        }
        try { x.open("GET", "file://" + path); x.send() } catch (e) { cb("") }
    }
    function write(path, text) {
        var x = new XMLHttpRequest()
        try { x.open("PUT", "file://" + path); x.send(text) } catch (e) {}
    }

    function value(conf, key) {
        var m = new RegExp("^\\s*" + key + "=[\"']?([^\"'\\n]*)", "m").exec(conf)
        return m ? m[1].trim() : ""
    }

    function loadConfig() {
        read(dataDir + "/config", function(c) {
            nl = value(c, "LANGUAGE") !== "en"
            shelf = value(c, "CALIBRE_SHELF")
            folder = value(c, "LIBRARY_FOLDER") || "Calibre"
            configured = value(c, "CALIBRE_URL") !== "" && shelf !== ""
        })
        read(dataDir + "/last-result.txt", function(t) {
            var l = t.split("\n")
            lastTime = l[0] || ""
            lastText = l[1] || ""
        })
    }

    function startSync() {
        if (state_ === "waiting" || state_ === "busy") return
        state_ = "waiting"
        message = tr("Sync starten ...", "Starting sync ...")
        sentAt = Date.now()
        write(runDir + "/status", "waiting\n" + message + "\n")
        write(runDir + "/request", String(sentAt) + "\n")
        poll.start()
    }

    Timer {
        id: poll
        interval: 1000
        repeat: true
        onTriggered: {
            read(runDir + "/status", function(t) {
                var l = t.split("\n")
                var s = l[0] || ""
                if (s === "busy" || s === "done" || s === "error") {
                    state_ = s
                    message = l[1] || ""
                    if (s !== "busy") { poll.stop(); loadConfig() }
                    return
                }
                // Still our own "waiting": is anyone picking up the request?
                if (Date.now() - sentAt > 8000) {
                    poll.stop()
                    state_ = "nohelper"
                    message = tr("De sync-hulp draait niet. Start de reMarkable opnieuw via tripletap, " +
                                 "of voer start.sh opnieuw uit (zie README).",
                                 "The sync helper is not running. Restart via tripletap, " +
                                 "or run start.sh again (see the README).")
                }
            })
        }
    }

    Component.onCompleted: {
        loadConfig()
        // A sync that is still running (app closed and opened again)?
        read(runDir + "/status", function(t) {
            var l = t.split("\n")
            if (l[0] === "busy") { state_ = "busy"; message = l[1] || ""; sentAt = Date.now(); poll.start() }
        })
    }

    // ---- screen
    readonly property real u: Math.min(width, height) / 100   // 1% of the short side

    Text {
        id: closeBtn
        text: "✕"
        font.pixelSize: 6 * root.u
        color: "black"
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.margins: 4 * root.u
        MouseArea { anchors.fill: parent; anchors.margins: -3 * root.u; onClicked: root.close() }
    }

    Column {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 8 * root.u
        anchors.topMargin: 14 * root.u
        spacing: 5 * root.u

        Text {
            text: "Calibre sync"
            font.pixelSize: 8 * root.u
            font.bold: true
            color: "black"
        }

        Text {
            width: parent.width
            wrapMode: Text.Wrap
            font.pixelSize: 3.6 * root.u
            color: "black"
            text: root.configured
                  ? tr("Shelf: ", "Shelf: ") + root.shelf
                  : tr("Nog niet ingesteld. Vul " + root.dataDir + "/config in (zie README).",
                       "Not set up yet. Fill in " + root.dataDir + "/config (see the README).")
        }

        Rectangle {
            id: button
            width: parent.width
            height: 16 * root.u
            radius: 2 * root.u
            border.width: 0.6 * root.u
            border.color: "black"
            property bool active: root.configured && root.state_ !== "waiting" && root.state_ !== "busy"
            color: area.pressed && active ? "black" : "white"
            opacity: active ? 1 : 0.4
            Text {
                anchors.centerIn: parent
                text: root.state_ === "waiting" || root.state_ === "busy"
                      ? tr("Bezig ...", "Syncing ...") : tr("Boeken syncen", "Sync books")
                font.pixelSize: 5.5 * root.u
                font.bold: true
                color: area.pressed && button.active ? "white" : "black"
            }
            MouseArea { id: area; anchors.fill: parent; enabled: button.active; onClicked: root.startSync() }
        }

        Text {
            width: parent.width
            wrapMode: Text.Wrap
            visible: root.message !== ""
            font.pixelSize: 4 * root.u
            font.bold: root.state_ === "error" || root.state_ === "nohelper"
            color: "black"
            text: root.message
        }

        Text {
            width: parent.width
            wrapMode: Text.Wrap
            visible: root.lastTime !== "" && root.state_ === "idle"
            font.pixelSize: 3.4 * root.u
            color: "#333333"
            text: tr("Laatste sync: ", "Last sync: ") + root.lastTime + "\n" + root.lastText
        }
    }

    Text {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: 8 * root.u
        wrapMode: Text.Wrap
        font.pixelSize: 3 * root.u
        color: "#555555"
        text: tr("Nieuwe boeken komen in de map \"" + root.folder + "\" van je bibliotheek en, onder hun titel, " +
                 "in de Calibre-map van KOReader. Komt er iets bij, dan herstart de interface even.",
                 "New books go to the \"" + root.folder + "\" folder in your library and, under their title, " +
                 "to the Calibre folder for KOReader. When something changes, the interface restarts briefly.")
    }
}
