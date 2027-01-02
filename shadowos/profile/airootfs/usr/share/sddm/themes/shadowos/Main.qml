// ShadowOS SDDM — login screen (QtQuick 2.15, no Controls import)
import QtQuick 2.15

Rectangle {
    id: root
    width: 1920
    height: 1080
    color: "#080c12"

    property string accent: "#00e0a4"
    property string fg: "#e6edf3"
    property string muted: "#8b949e"
    property string panel: "#0d1117"
    // Set when a login is refused, cleared by the next key.
    property bool refused: false
    // Nobody has touched anything for ten minutes. The next key or movement ends it.
    property bool idle: false
    function touched() { idle = false; idleTimer.restart() }
    Timer { id: idleTimer; interval: 600000; running: true; onTriggered: root.idle = true }

    Image {
        anchors.fill: parent
        source: "wallpaper.png"
        fillMode: Image.PreserveAspectCrop
        opacity: 0.42
        smooth: true
    }

    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#cc080c12" }
            GradientStop { position: 0.55; color: "#99080c12" }
            GradientStop { position: 1.0; color: "#dd080c12" }
        }
    }

    // Top bar — matches desktop Waybar tone
    Rectangle {
        id: topBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 24
        height: 44
        radius: 12
        color: "#cc0d1117"
        border.color: "#1fffffff"
        border.width: 1

        Row {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            anchors.leftMargin: 18
            spacing: 10
            Text {
                text: "S"
                color: root.accent
                font.pixelSize: 15
                font.bold: true
            }
            Text {
                text: "ShadowOS"
                color: root.fg
                font.pixelSize: 14
                font.bold: true
            }
        }

        Text {
            id: clock
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.rightMargin: 18
            color: root.fg
            font.pixelSize: 14
            font.bold: true
            text: Qt.formatDateTime(new Date(), "HH:mm · ddd MMM d")
        }
    }

    Timer {
        interval: 1000
        running: true
        repeat: true
        onTriggered: clock.text = Qt.formatDateTime(new Date(), "HH:mm · ddd MMM d")
    }

    // Login card
    Rectangle {
        id: loginCard
        width: 400
        height: loginCol.height + 48
        anchors.centerIn: parent
        radius: 16
        color: "#ee0d1117"
        border.color: root.refused ? "#ff6b6b" : (pwd.activeFocus || who.activeFocus ? root.accent : "#22ffffff")
        border.width: pwd.activeFocus || who.activeFocus ? 2 : 1

        Column {
            id: loginCol
            anchors.centerIn: parent
            spacing: 18
            width: parent.width - 56

            Text {
                text: "Sign in"
                color: root.fg
                font.pixelSize: 22
                font.bold: true
                anchors.horizontalCenter: parent.horizontalCenter
            }

            Text {
                text: "Sovereign security workstation"
                color: root.muted
                font.pixelSize: 12
                anchors.horizontalCenter: parent.horizontalCenter
            }

            Item { width: 1; height: 4 }

            // The account: the one that logged in last, or the first one there is
            // on a system nobody has logged in to yet. It can be typed over, so
            // any account can log in.
            Rectangle {
                id: whoBox
                width: parent.width
                height: 48
                radius: 10
                color: "#161b22"
                border.color: who.activeFocus ? root.accent : "#33ffffff"
                border.width: 1

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 14
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Account name"
                    color: root.muted
                    font.pixelSize: 14
                    visible: who.text.length === 0
                }

                TextInput {
                    id: who
                    anchors.fill: parent
                    anchors.leftMargin: 14
                    anchors.rightMargin: 14
                    verticalAlignment: TextInput.AlignVCenter
                    clip: true
                    color: root.accent
                    selectionColor: root.accent
                    selectedTextColor: root.panel
                    font.pixelSize: 15
                    font.bold: true
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    KeyNavigation.tab: pwd
                    KeyNavigation.backtab: pwd
                    Keys.priority: Keys.BeforeItem
                    Keys.onPressed: function(event) { root.touched(); event.accepted = false }
                    onTextEdited: root.refused = false
                    onAccepted: pwd.forceActiveFocus()
                }
            }

            Rectangle {
                id: pwdBox
                width: parent.width
                height: 48
                radius: 10
                color: "#161b22"
                border.color: pwd.activeFocus ? root.accent : "#33ffffff"
                border.width: 1

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 14
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Password"
                    color: root.muted
                    font.pixelSize: 14
                    visible: pwd.text.length === 0
                }

                TextInput {
                    id: pwd
                    anchors.fill: parent
                    anchors.leftMargin: 14
                    anchors.rightMargin: 14
                    verticalAlignment: TextInput.AlignVCenter
                    echoMode: TextInput.Password
                    clip: true
                    color: root.fg
                    selectionColor: root.accent
                    font.pixelSize: 14
                    KeyNavigation.tab: who
                    KeyNavigation.backtab: who
                    Keys.priority: Keys.BeforeItem
                    Keys.onPressed: function(event) { root.touched(); event.accepted = false }
                    onTextEdited: root.refused = false
                    onAccepted: {
                        // Find shadowos session index, fall back to 0
                        var idx = 0
                        if (sessionModel) {
                            for (var i = 0; i < sessionModel.rowCount(); i++) {
                                var name = sessionModel.data(sessionModel.index(i, 0), Qt.DisplayRole) || ""
                                if (name.toLowerCase().indexOf("shadowos") >= 0) { idx = i; break }
                            }
                        }
                        sddm.login(
                            who.text,
                            text,
                            idx
                        )
                    }
                }
            }

            Text {
                text: root.refused ? "That name and password were not accepted" : "Enter to log in  ·  Hyprland session"
                color: root.refused ? "#ff6b6b" : root.muted
                opacity: root.refused ? 1.0 : 0.7
                font.pixelSize: 10
                anchors.horizontalCenter: parent.horizontalCenter
            }
        }
    }

    // The screen goes dark when it is left alone. What is typed still goes where it went.
    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.NoButton
        cursorShape: root.idle ? Qt.BlankCursor : Qt.ArrowCursor
        onPositionChanged: root.touched()
    }
    Rectangle {
        anchors.fill: parent
        color: "black"
        visible: root.idle
    }

    // The accounts there are to log in to, for the name to start with.
    Repeater {
        id: accounts
        model: userModel
        Item { property string name: model.name }
    }

    Component.onCompleted: {
        var name = userModel && userModel.lastUser ? userModel.lastUser : ""
        if (name === "" && accounts.count > 0) name = accounts.itemAt(0).name
        who.text = name
        if (name === "") who.forceActiveFocus()
        else pwd.forceActiveFocus()
    }

    Connections {
        target: sddm
        function onLoginFailed() {
            pwd.text = ""
            root.refused = true
            pwd.forceActiveFocus()
        }
    }
}
