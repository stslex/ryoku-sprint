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
    readonly property var options: service?.options || ({})
    readonly property var snapshot: service?.snapshot || ({})
    readonly property var notice: service?.launchError ?
        ({ text: "Ошибка запуска агента", tab: 2 }) : service?.notice
    readonly property var metrics: {
        const items = [];
        if (options.barIssues !== false)
            items.push([service?.stale ? "cloud_off" : "checklist",service?.jira.synced ? snapshot.barIssues ?? service.remaining : "–"]);
        if (options.barPrs !== false)
            items.push([options.barPrMode === "failed" ? "build" : "merge",service?.bitbucket.synced ? snapshot.barPrs ?? service.pulls.length : "–"]);
        if (options.barAgents !== false && service?.showAgents && service?.live)
            items.push(["smart_toy",service.live]);
        if (options.barAttention !== false && snapshot.attention)
            items.push(["error",snapshot.attention]);
        if (!items.length) items.push(["checklist",""]);
        return items;
    }
    implicitHeight: 28 * s
    implicitWidth: Math.min(widthBudget || 220, marks.implicitWidth + 6 * s)
    clip: true
    Row {
        id: marks
        anchors.centerIn: parent
        spacing: 9 * root.s
        Repeater {
            model: root.notice ? [[root.service?.launchError ? "error" : "notifications_active",root.notice.text]] : root.metrics
            delegate: Row {
                required property var modelData
                spacing: 4 * root.s
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: parent.modelData[0]
                    color: Theme.accent
                    font.family: "Material Symbols Rounded"
                    font.pixelSize: 16 * root.s
                    font.weight: Font.Medium
                    font.variableAxes: { "FILL": 1 }
                    renderType: Text.QtRendering
                }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: parent.modelData[1]
                    textFormat: Text.PlainText
                    width: root.notice ? Math.max(0, (root.widthBudget || 220) - 30 * root.s) : implicitWidth
                    elide: Text.ElideRight
                    color: Theme.accent
                    font.family: root.notice ? Theme.font : Theme.mono
                    font.pixelSize: 12 * root.s
                    renderType: Text.NativeRendering
                }
            }
        }
    }
    MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: {
            if (root.notice) root.service.noticeTab = root.notice.tab;
            root.pluginApi?.togglePanel();
        }
    }
}
