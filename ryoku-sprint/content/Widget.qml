pragma ComponentBehavior: Bound

import QtQuick
import Ryoku.PluginKit.Singletons

Item {
    id: root
    property var pluginApi
    property var screen
    property real s: 1
    property bool active: false
    property string density: "glyph"
    property real widthBudget: 220
    readonly property var service: pluginApi?.mainInstance

    implicitHeight: 28 * s
    implicitWidth: Math.min(widthBudget || 220, marks.implicitWidth + 6 * s)
    clip: true

    Row {
        id: marks
        anchors.centerIn: parent
        spacing: 10 * root.s
        Repeater {
            model: [
                { icon: root.service?.stale ? "cloud_off" : "checklist", count: root.service?.jira.synced ? root.service.remaining : "–" },
                { icon: "merge", count: root.service?.bitbucket.synced ? root.service.pulls.length : "–" },
                { icon: "smart_toy", count: root.service?.live || 0 }
            ]
            delegate: Row {
                required property var modelData
                required property int index
                visible: index !== 2 || modelData.count > 0
                spacing: 4 * root.s
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: parent.modelData.icon
                    color: Theme.accent
                    font.family: "Material Symbols Rounded"
                    font.pixelSize: 16 * root.s
                    font.weight: Font.Medium
                    font.variableAxes: { "FILL": 1 }
                    renderType: Text.QtRendering
                }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: parent.modelData.count
                    color: Theme.accent
                    font.family: Theme.mono
                    font.pixelSize: 12 * root.s
                    renderType: Text.NativeRendering
                }
            }
        }
    }
    MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: root.pluginApi?.togglePanel()
    }
}
