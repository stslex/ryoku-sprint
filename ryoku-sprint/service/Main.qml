pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

Item {
    id: root
    property var pluginApi
    readonly property string directory: pluginApi?.pluginDir || pluginApi?.entry?.dir || ""
    readonly property var options: snapshot.options || ({})
    readonly property bool showAgents: options.showAgents ?? true
    readonly property int minutes: options.refreshMinutes || 3
    property int lastTab: 0
    property int noticeTab: -1
    property string launchError: ""
    Timer { id: errorTimer; interval: 6000; onTriggered: root.launchError = "" }
    property var notices: []
    readonly property var notice: notices[0] || null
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
        if (showAgents && sync.running) sync.write("agents\n");
    }
    function select(tab) {
        noticeTab = -1;
        lastTab = tab;
        if (sync.running && options.rememberTab !== false) sync.write("tab " + tab + "\n");
    }
    function session(action, id) {
        if (sync.running && /^[a-zA-Z0-9._-]+$/.test(id)) sync.write(action + " " + id + "\n");
    }
    function announce(events) {
        if (!options.notifyInBar) notices = [];
        for (const event of events) {
            if (options.notifyInBar) notices = notices.concat([event]).slice(-8);
            if (options.notifyDesktop) {
                const text = event.text.replace(/&/g, "&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;");
                Quickshell.execDetached(["notify-send", "--app-name=Sprint", "--", "Sprint", text]);
            }
        }
        if (notices.length && !expiry.running) expiry.start();
    }
    Timer {
        id: expiry
        interval: (root.options.noticeSeconds || 15) * 1000
        onTriggered: {
            root.notices = root.notices.slice(1);
            if (root.notices.length) restart();
        }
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
        running: !!root.directory && root.showAgents
        repeat: true
        onTriggered: root.poll()
    }
    Process {
        id: sync
        command: [Quickshell.env("HOME") + "/.local/bin/sprintctl", "watch"].concat(
            root.pluginApi?.pluginSettings?.showAgents === false ? ["--legacy-agents-off"] : [])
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
                    if (changed) {
                        root.notices = [];
                        root.noticeTab = -1;
                        root.lastTab = value.tab || 0;
                    }
                    if (value.launchError) {
                        root.launchError = value.launchError;
                        errorTimer.restart();
                    }
                    root.announce(value.notices || []);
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
