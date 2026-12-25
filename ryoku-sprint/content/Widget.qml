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
    readonly property var notice: service?.notice
    readonly property bool detail: options.barStyle === "detail"
    readonly property int count: snapshot.needsAttention ?? snapshot.attention ?? 0
    readonly property bool warning: !!service?.launchError || !!service?.stale
    readonly property var metrics: {
        const urgent = ["error_outline", count, "К разбору", true];
        if (options.barStyle === "attention")
            return [urgent];
        const rows = [];
        if (options.barIssues !== false)
            rows.push(["sprint", service?.jira.synced ? snapshot.barIssues ?? service.remaining : "–", "Задачи"]);
        if (options.barPrs !== false)
            rows.push([options.barPrMode === "failed" ? "build" : "merge", service?.bitbucket.synced ? snapshot.barPrs
                                                                                                       ?? service.pulls.length :
                                                                                                       "–", "PR"]);
        if (options.barAgents !== false && service?.showAgents)
            rows.push(["smart_toy", snapshot.barAgents ?? service.live, "AI"]);
        if (options.barAttention !== false)
            rows.push(urgent);
        return rows.length ? rows : [["sprint", "", "Sprint"]];
    }
    // The host can reduce the available width after another widget appears.
    // Prefer keeping every counter over clipping digits at either end.
    FontMetrics {
        id: digits
        font.family: "Inter"
        font.weight: Font.Medium
        font.pixelSize: (root.detail ? 11.5 : 12) * root.s
        font.features: ({ "tnum": 1 })
    }
    function label(metric, withNames) {
        const name = withNames && (!metric[3] || options.barStyle === "attention");
        return (name ? metric[2] + " " : "") + metric[1];
    }
    readonly property bool withNames: {
        if (!detail && options.barStyle !== "attention")
            return false;
        const gaps = (metrics.length - 1) * marks.spacing;
        let size = gaps + (6 + metrics.length * (detail ? 18 : 20)) * s;
        for (const metric of metrics)
            size += Math.ceil(digits.advanceWidth(label(metric, true)));
        return size <= (widthBudget || 220);
    }
    implicitHeight: 28 * s
    implicitWidth: Math.min(widthBudget || 220, marks.implicitWidth + 6 * s)
    clip: true
    readonly property string hint: service?.launchError || notice?.text || (warning ? "Нет свежих данных" : metrics.map(
                                                                                          m => m[2] + " " + m[1]).join(
                                                                                          "  ·  "))
    Accessible.role: Accessible.Button
    Accessible.name: "Sprint · " + hint
    function activate() {
        if (!notice || !service.follow(notice))
            pluginApi?.togglePanel();
    }
    Accessible.onPressAction: activate()
    Row {
        id: marks
        anchors.centerIn: parent
        scale: Math.min(1, root.width / Math.max(implicitWidth, 1))
        spacing: (root.detail ? 5 : 8) * root.s
        Repeater {
            model: root.metrics
            delegate: Row {
                required property var modelData
                required property int index
                readonly property bool alert: index === 0 && (!!root.notice || root.warning)
                readonly property bool sprint: !alert && modelData[0] === "sprint"
                readonly property color ink: alert || (modelData[3] && root.count > 0) ? (Theme.bright.hslLightness
                                                                                          > .5 ? "#f5bf7d" : "#905009") :
                                                                                         Theme.accent
                spacing: (root.detail ? 2 : 4) * root.s
                Loader {
                    anchors.verticalCenter: parent.verticalCenter
                    active: parent.sprint
                    visible: active
                    width: 16 * root.s
                    height: width
                    sourceComponent: SprintRing {
                        ink: Theme.accent
                        track: Qt.rgba(ink.r, ink.g, ink.b, .7)
                    }
                }
                Text {
                    visible: !parent.sprint
                    anchors.verticalCenter: parent.verticalCenter
                    text: parent.alert ? (root.notice ? "notifications_active" : "cloud_off") : parent.modelData[0]
                    width: 16 * root.s
                    color: parent.ink
                    font.family: "Material Symbols Rounded"
                    font.pixelSize: 16 * root.s
                    font.variableAxes: {
                        "FILL": parent.alert ? 1 : 0
                    }
                }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.label(parent.modelData, root.withNames)
                    color: parent.ink
                    font: digits.font
                    textFormat: Text.PlainText
                }
            }
        }
    }
    MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onClicked: mouse => {
            if (mouse.button === Qt.RightButton)
                root.pluginApi?.togglePanel();
            else
                root.activate();
        }
    }
}
