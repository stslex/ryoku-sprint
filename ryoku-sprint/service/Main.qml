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
    property bool failed: false
    property bool pendingSetup: false
    readonly property bool configured: !!snapshot.configured
    readonly property var jira: snapshot.jira || ({})
    readonly property var bitbucket: snapshot.bitbucket || ({})
    readonly property var jenkins: snapshot.jenkins || ({})
    readonly property var feed: snapshot.feed || ({ rows: [], offline: [] })
    readonly property var issues: jira.rows || []
    readonly property var pulls: bitbucket.rows || []
    readonly property var agents: showAgents ? feed.rows : []
    readonly property int live: showAgents ? snapshot.live || 0 : 0
    readonly property int done: snapshot.done || 0
    readonly property int remaining: snapshot.remaining || 0
    readonly property bool stale: failed || !!snapshot.error || !!jira.error || !!bitbucket.error || !!jenkins.error
    readonly property bool refreshing: !!snapshot.refreshing

    function start() {
        if (directory && !sync.running) sync.running = true;
    }
    function setup() {
        if (sync.running) sync.write("setup\n");
        else { pendingSetup = true; start(); }
    }
    function refresh() {
        if (sync.running) sync.write("refresh\n");
        else start();
        poll();
    }
    function poll() {
        if (configured && showAgents && sync.running) sync.write("agents\n");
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
    onDirectoryChanged: if (directory) Qt.callLater(start)
    onShowAgentsChanged: {
        if (showAgents) poll();
        else if (sync.running) sync.write("hide-agents\n");
    }

    Timer {
        interval: root.minutes * 60000
        running: !!root.directory
        repeat: true
        onTriggered: root.refresh()
    }
    Timer {
        interval: 30000
        running: !!root.directory && root.configured && root.showAgents
        repeat: true
        onTriggered: root.poll()
    }
    Process {
        id: sync
        command: [Quickshell.env("HOME") + "/.local/bin/sprintctl", "watch"]
        stdinEnabled: true
        onStarted: {
            if (root.pendingSetup) sync.write("setup\n");
            root.pendingSetup = false;
        }
        stdout: SplitParser {
            onRead: line => {
                try {
                    const value = JSON.parse(line);
                    if (!value.jira || !value.bitbucket || !value.feed) throw Error();
                    const changed = root.snapshot.generation !== value.generation;
                    root.snapshot = value;
                    root.failed = false;
                    if (changed) root.poll();
                } catch (_) {
                    root.failed = true;
                }
            }
        }
        onExited: {
            root.snapshot = {};
            root.failed = true;
        }
    }
}
