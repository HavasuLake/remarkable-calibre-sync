import QtQuick
import QtQuick.Controls.Basic

// Calibre sync: the sync button and its settings, as an AppLoad app on the reMarkable.
//
// The app does not touch the network itself (network calls from an AppLoad app can crash
// the reMarkable interface). It writes /run/calibre-sync/request ("sync" or "check"); a
// systemd path unit (set up by start.sh) then runs calibre-sync.sh, which writes its
// progress to /run/calibre-sync/status. The settings are written straight to the config
// file. Reading and writing files needs QML_XHR_ALLOW_FILE_READ/WRITE (set by start.sh).
Rectangle {
    id: root
    anchors.fill: parent
    color: "white"

    signal close
    function unloading() { Qt.inputMethod.hide() }

    readonly property string dataDir: "/home/root/.local/share/calibre-sync"
    readonly property string runDir: "/run/calibre-sync"

    property string page: "main"        // main | settings
    property string configText: ""
    property bool loaded: false
    property bool nl: false
    property string url: ""
    property string user: ""
    property string password: ""
    property string shelf: ""
    property string folder: "Calibre"
    property bool deleteRemoved: true
    readonly property bool configured: url !== "" && shelf !== ""

    property string lastTime: ""
    property string lastText: ""
    property string state_: "idle"      // idle | waiting | busy | done | error | nohelper
    property string job: ""             // sync | check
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
    function write(path, text, done) {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() { if (x.readyState === XMLHttpRequest.DONE && done) done() }
        try { x.open("PUT", "file://" + path); x.send(text) } catch (e) { if (done) done() }
    }

    // ---- config: a small shell file (KEY="value" or KEY='value')
    function value(conf, key) {
        var m = new RegExp("^\\s*" + key + "=(.*)$", "m").exec(conf)
        if (!m) return ""
        var v = m[1].trim()
        if (v.charAt(0) === "'") {
            // '...' with '\'' for a quote inside
            return v.replace(/'\\''/g, "\u0001").replace(/^'|'\s*(#.*)?$/g, "").replace(/\u0001/g, "'")
        }
        if (v.charAt(0) === '"') {
            var e = v.lastIndexOf('"')
            return v.substring(1, e > 0 ? e : v.length).replace(/\\(["\\$`])/g, "$1")
        }
        return v.replace(/\s*#.*$/, "")
    }
    function quote(v) { return "'" + String(v).replace(/'/g, "'\\''") + "'" }
    function setValue(conf, key, v) {
        var line = key + "=" + quote(v)
        var re = new RegExp("^\\s*" + key + "=.*$", "m")
        if (re.test(conf)) return conf.replace(re, function() { return line })
        if (conf !== "" && conf.charAt(conf.length - 1) !== "\n") conf += "\n"
        return conf + line + "\n"
    }

    function loadConfig() {
        read(dataDir + "/config", function(c) {
            configText = c
            nl = value(c, "LANGUAGE") === "nl"
            url = value(c, "CALIBRE_URL")
            user = value(c, "CALIBRE_USER")
            password = value(c, "CALIBRE_PASSWORD")
            shelf = value(c, "CALIBRE_SHELF")
            folder = value(c, "LIBRARY_FOLDER") || "Calibre"
            deleteRemoved = value(c, "DELETE_REMOVED") !== "no"
            if (!loaded) {
                loaded = true
                if (!configured) openSettings()
            }
        })
        read(dataDir + "/last-result.txt", function(t) {
            var l = t.split("\n")
            lastTime = l[0] || ""
            lastText = l[1] || ""
        })
    }

    function openSettings() {
        fUrl.text = url; fUser.text = user; fPass.text = password; fShelf.text = shelf
        sDelete.checked = deleteRemoved
        if (!working) { state_ = "idle"; message = "" }
        page = "settings"
    }

    // Save the settings and test them right away.
    function saveSettings() {
        Qt.inputMethod.hide()
        var u = fUrl.text.trim().replace(/\/+$/, "")
        if (u !== "" && !/^https?:\/\//.test(u)) u = "http://" + u
        var c = configText
        c = setValue(c, "CALIBRE_URL", u)
        c = setValue(c, "CALIBRE_USER", fUser.text.trim())
        c = setValue(c, "CALIBRE_PASSWORD", fPass.text)
        c = setValue(c, "CALIBRE_SHELF", fShelf.text.trim())
        c = setValue(c, "DELETE_REMOVED", sDelete.checked ? "yes" : "no")
        c = setValue(c, "LANGUAGE", nl ? "nl" : "en")
        configText = c
        url = u; user = fUser.text.trim(); password = fPass.text; shelf = fShelf.text.trim()
        deleteRemoved = sDelete.checked
        fUrl.text = u
        if (!configured) {
            state_ = "error"
            message = tr("Vul in elk geval het adres en de shelf in.", "Fill in at least the address and the shelf.")
        }
        // Test only once the file is written.
        write(dataDir + "/config", c, function() { if (root.configured) root.request("check") })
    }

    function request(what) {
        if (working) return
        job = what
        state_ = "waiting"
        message = what === "check" ? tr("Verbinding testen ...", "Testing the connection ...")
                                   : tr("Sync starten ...", "Starting sync ...")
        sentAt = Date.now()
        write(runDir + "/status", "waiting\n" + message + "\n", function() {
            root.write(root.runDir + "/request", what + "\n")
        })
        poll.start()
    }

    Timer {
        id: poll
        interval: 1000
        repeat: true
        onTriggered: {
            root.read(root.runDir + "/status", function(t) {
                var l = t.split("\n")
                var s = l[0] || ""
                if (s === "busy" || s === "done" || s === "error") {
                    root.state_ = s
                    root.message = l[1] || ""
                    if (s !== "busy") { poll.stop(); if (root.job === "sync") root.loadConfig() }
                    return
                }
                // Still our own "waiting": is anyone picking up the request?
                if (Date.now() - root.sentAt > 8000) {
                    poll.stop()
                    root.state_ = "nohelper"
                    root.message = root.tr("De sync-hulp draait niet. Start opnieuw via tripletap, " +
                                           "of voer start.sh opnieuw uit (zie de README).",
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
            if (l[0] === "busy") { job = "sync"; state_ = "busy"; message = l[1] || ""; sentAt = Date.now(); poll.start() }
        })
    }

    // ---- look
    readonly property real u: Math.min(width, height) / 100   // 1% of the short side
    readonly property bool working: state_ === "waiting" || state_ === "busy"

    component Btn: Rectangle {
        id: b
        property string label
        property bool enabledB: true
        property bool primary: false
        signal clicked
        height: 12 * root.u
        radius: 1.6 * root.u
        border.width: 0.5 * root.u
        border.color: "black"
        color: (ma.pressed && enabledB) || primary ? "black" : "white"
        opacity: enabledB ? 1 : 0.4
        Text {
            anchors.centerIn: parent
            text: b.label
            font.pixelSize: 4.2 * root.u
            font.bold: true
            color: (ma.pressed && b.enabledB) || b.primary ? "white" : "black"
        }
        MouseArea { id: ma; anchors.fill: parent; enabled: b.enabledB; onClicked: b.clicked() }
    }

    component Field: Column {
        id: fld
        property alias text: input.text
        property alias echoMode: input.echoMode
        property alias placeholder: input.placeholderText
        property alias inputHints: input.inputMethodHints
        property string label
        spacing: 1 * root.u
        Text { text: fld.label; font.pixelSize: 3.2 * root.u; color: "black" }
        TextField {
            id: input
            width: fld.width
            height: 9 * root.u
            font.pixelSize: 3.8 * root.u
            color: "black"
            placeholderTextColor: "#888888"
            leftPadding: 2 * root.u
            background: Rectangle { color: "white"; border.width: 0.4 * root.u; border.color: "black" }
        }
    }

    component Choice: Rectangle {
        id: c
        property string label
        property bool on: false
        signal clicked
        width: 18 * root.u
        height: 8 * root.u
        border.width: 0.4 * root.u
        border.color: "black"
        color: on ? "black" : "white"
        Text { anchors.centerIn: parent; text: c.label; font.pixelSize: 3.6 * root.u; color: c.on ? "white" : "black" }
        MouseArea { anchors.fill: parent; onClicked: c.clicked() }
    }

    MouseArea { anchors.fill: parent; onClicked: { root.forceActiveFocus(); Qt.inputMethod.hide() } }

    Text {
        text: "\u2715"
        font.pixelSize: 6 * root.u
        color: "black"
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.margins: 4 * root.u
        visible: !Qt.inputMethod.visible
        MouseArea { anchors.fill: parent; anchors.margins: -3 * root.u; onClicked: root.close() }
    }
    Btn {
        z: 10
        visible: Qt.inputMethod.visible
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.margins: 3 * root.u
        width: 34 * root.u
        height: 9 * root.u
        label: root.tr("Toetsenbord weg", "Hide keyboard")
        onClicked: { root.forceActiveFocus(); Qt.inputMethod.hide() }
    }

    Text {
        id: title
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.margins: 8 * root.u
        anchors.topMargin: 10 * root.u
        text: root.page === "settings" ? root.tr("Instellingen", "Settings") : "Calibre sync"
        font.pixelSize: 7 * root.u
        font.bold: true
        color: "black"
    }

    // ---- main page
    Column {
        visible: root.page === "main"
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: title.bottom
        anchors.margins: 8 * root.u
        anchors.topMargin: 5 * root.u
        spacing: 5 * root.u

        Text {
            width: parent.width
            wrapMode: Text.Wrap
            font.pixelSize: 3.6 * root.u
            color: "black"
            text: "Shelf: " + root.shelf + "\n" + root.url
        }

        Btn {
            width: parent.width
            height: 16 * root.u
            label: root.working ? root.tr("Bezig ...", "Syncing ...") : root.tr("Boeken syncen", "Sync books")
            enabledB: root.configured && !root.working
            onClicked: root.request("sync")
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
            text: root.tr("Laatste sync: ", "Last sync: ") + root.lastTime + "\n" + root.lastText
        }

        Btn {
            width: 40 * root.u
            label: root.tr("Instellingen", "Settings")
            enabledB: !root.working
            onClicked: root.openSettings()
        }
    }

    Text {
        visible: root.page === "main"
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: 8 * root.u
        wrapMode: Text.Wrap
        font.pixelSize: 3 * root.u
        color: "#555555"
        text: root.tr("Nieuwe boeken komen in de map \"" + root.folder + "\" van je bibliotheek en, onder hun titel, " +
                      "in de Calibre-map van KOReader. Komt er iets bij, dan herstart de interface even.",
                      "New books go to the \"" + root.folder + "\" folder in your library and, under their title, " +
                      "to the Calibre folder for KOReader. When something changes, the interface restarts briefly.")
    }

    // ---- settings page (kept in the top half: the keyboard covers the bottom)
    Column {
        id: settings
        visible: root.page === "settings"
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: title.bottom
        anchors.margins: 8 * root.u
        anchors.topMargin: 3 * root.u
        spacing: 2.5 * root.u

        Field {
            id: fUrl
            width: settings.width
            label: root.tr("Adres van Calibre-Web", "Calibre-Web address")
            placeholder: "http://192.168.1.10:8083"
            inputHints: Qt.ImhUrlCharactersOnly | Qt.ImhNoAutoUppercase
        }
        Row {
            width: settings.width
            spacing: 4 * root.u
            Field {
                id: fUser
                width: (settings.width - 4 * root.u) / 2
                label: root.tr("Gebruikersnaam", "User name")
                inputHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
            }
            Field {
                id: fPass
                width: (settings.width - 4 * root.u) / 2
                label: root.tr("Wachtwoord", "Password")
                echoMode: TextInput.Password
                inputHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText | Qt.ImhSensitiveData
            }
        }
        Field {
            id: fShelf
            width: settings.width
            label: root.tr("Shelf (naam of nummer)", "Shelf (name or number)")
            placeholder: "reMarkable"
        }

        Row {
            spacing: 3 * root.u
            Text {
                width: 36 * root.u; height: Math.max(8 * root.u, implicitHeight)
                verticalAlignment: Text.AlignVCenter
                wrapMode: Text.Wrap
                text: root.tr("Van de shelf gehaald: ook hier weg", "Taken off the shelf: remove here too")
                font.pixelSize: 3.4 * root.u; color: "black"
            }
            Choice { id: sDelete; property bool checked: true; anchors.verticalCenter: parent.verticalCenter; label: root.tr("Ja", "Yes"); on: checked; onClicked: checked = true }
            Choice { label: root.tr("Nee", "No"); anchors.verticalCenter: parent.verticalCenter; on: !sDelete.checked; onClicked: sDelete.checked = false }
        }
        Row {
            spacing: 3 * root.u
            Text {
                width: 36 * root.u; height: 8 * root.u
                verticalAlignment: Text.AlignVCenter
                text: root.tr("Taal", "Language")
                font.pixelSize: 3.4 * root.u; color: "black"
            }
            Choice { label: "Nederlands"; width: 21 * root.u; anchors.verticalCenter: parent.verticalCenter; on: root.nl; onClicked: root.nl = true }
            Choice { label: "English"; width: 21 * root.u; anchors.verticalCenter: parent.verticalCenter; on: !root.nl; onClicked: root.nl = false }
        }

        Text {
            width: settings.width
            wrapMode: Text.Wrap
            visible: root.message !== ""
            font.pixelSize: 3.6 * root.u
            font.bold: root.state_ === "error" || root.state_ === "nohelper"
            color: "black"
            text: root.message
        }

        Row {
            spacing: 4 * root.u
            Btn {
                width: 46 * root.u
                primary: true
                label: root.tr("Opslaan en testen", "Save and test")
                enabledB: !root.working
                onClicked: root.saveSettings()
            }
            Btn {
                width: 30 * root.u
                label: root.tr("Terug", "Back")
                enabledB: root.configured && !root.working
                onClicked: { Qt.inputMethod.hide(); root.state_ = "idle"; root.message = ""; root.page = "main" }
            }
        }
        Text {
            width: settings.width
            wrapMode: Text.Wrap
            font.pixelSize: 2.8 * root.u
            color: "#555555"
            text: root.tr("Het wachtwoord staat alleen op deze reMarkable, in " + root.dataDir + "/config. " +
                          "Overige instellingen (formaten, mappen) staan ook in dat bestand.",
                          "The password is only stored on this reMarkable, in " + root.dataDir + "/config. " +
                          "More settings (formats, folders) are in that file too.")
        }
    }
}
