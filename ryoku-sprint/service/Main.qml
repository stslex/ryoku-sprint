pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

Item {
    id: root
    property var pluginApi
    readonly property string directory: pluginApi?.pluginDir || pluginApi?.entry?.dir || ""
    readonly property bool showAgents: pluginApi?.pluginSettings?.showAgents ?? true
    readonly property int minutes: Math.max(1, Math.min(30, pluginApi?.pluginSettings?.refreshMinutes ?? 3))
    property var snapshot: ({})
    property var feed: ({ rows: [], offline: [] })
    property bool failed: false
    readonly property var jira: snapshot.jira || ({})
    readonly property var bitbucket: snapshot.bitbucket || ({})
    readonly property var issues: jira.rows || []
    readonly property var pulls: bitbucket.rows || []
    readonly property var agents: showAgents ? feed.rows : []
    readonly property int live: agents.filter(a => a.live).length
    readonly property int done: issues.filter(i => i.group === "done").length
    readonly property int remaining: issues.length - done
    readonly property bool stale: failed || !!jira.error || !!bitbucket.error
    readonly property bool refreshing: sync.running

    function refresh() {
        if (directory && !sync.running) sync.running = true;
        poll();
    }
    function poll() {
        if (directory && showAgents && !local.running) local.running = true;
    }
    function open(url) {
        if (url && url.startsWith("https://"))
            Quickshell.execDetached(["xdg-open", url]);
    }
    function timeOf(seconds) {
        const d = new Date(seconds * 1000);
        const today = new Date().toDateString() === d.toDateString();
        return Qt.formatDateTime(d, today ? "HH:mm" : "dd.MM HH:mm");
    }
    onDirectoryChanged: if (directory) Qt.callLater(refresh)
    onShowAgentsChanged: if (showAgents) poll()

    Timer {
        interval: root.minutes * 60000
        running: !!root.directory
        repeat: true
        onTriggered: root.refresh()
    }
    Timer {
        interval: 30000
        running: !!root.directory && root.showAgents
        repeat: true
        onTriggered: root.poll()
    }
    Process {
        id: sync
        command: ["python3", "-B", root.directory + "/bin/sprint.py"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const value = JSON.parse(text);
                    if (!value.jira || !value.bitbucket) throw Error();
                    root.snapshot = value;
                    root.failed = false;
                } catch (_) {
                    root.failed = true;
                }
            }
        }
        onExited: code => { if (code !== 0) root.failed = true; }
    }
    Process {
        id: local
        command: ["python3", "-B", root.directory + "/bin/agents.py"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.feed = JSON.parse(text);
                } catch (_) {
                    root.feed = { rows: [], offline: ["Агенты"] };
                }
            }
        }
    }
}
