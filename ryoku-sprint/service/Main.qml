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
    property var history: []
    property int eventSequence: 0
    property var tabViews: ({})
    property int archivedCount: 0
    property string feedback: ""
    Timer {
        id: feedbackTimer
        interval: 8000
        onTriggered: {
            root.feedback = "";
            root.archivedCount = 0;
        }
    }
    property string launchError: ""
    Timer {
        id: errorTimer
        interval: 6000
        onTriggered: root.launchError = ""
    }
    property var notices: []
    readonly property var notice: notices[0] || null
    property var snapshot: ({})
    property bool failed: false
    property bool pendingSetup: false
    readonly property bool configured: !!snapshot.configured
    readonly property var jira: snapshot.jira || ({})
    readonly property var bitbucket: snapshot.bitbucket || ({})
    readonly property var jenkins: snapshot.jenkins || ({})
    readonly property var feed: snapshot.feed || ({
                                                      rows: [],
                                                      offline: []
                                                  })
    readonly property var issues: jira.rows || []
    readonly property var pulls: bitbucket.rows || []
    readonly property var agents: showAgents ? feed.rows : []
    readonly property int live: showAgents ? snapshot.live || 0 : 0
    readonly property int done: snapshot.done || 0
    readonly property int remaining: snapshot.remaining || 0
    readonly property bool stale: failed || !!snapshot.error || !!jira.error || !!bitbucket.error || !!jenkins.error
    readonly property bool refreshing: !!snapshot.refreshing

    function start() {
        if (directory && !sync.running)
            sync.running = true;
    }
    function setup() {
        if (sync.running)
            sync.write("setup\n");
        else {
            pendingSetup = true;
            start();
        }
    }
    function refresh() {
        if (sync.running)
            sync.write("refresh\n");
        else
            start();
        poll();
    }
    function poll() {
        if (showAgents && sync.running)
            sync.write("agents\n");
    }
    function select(tab) {
        lastTab = tab;
        if (sync.running && options.rememberTab !== false)
            sync.write("tab " + tab + "\n");
    }
    function session(action, id) {
        if (sync.running && /^[a-zA-Z0-9._-]+$/.test(id))
            sync.write(action + " " + id + "\n");
    }
    function patch(values) {
        if (sync.running)
            sync.write("patch " + JSON.stringify(values) + "\n");
        else
            flash("Нет связи со Sprint");
    }
    function flash(text, count) {
        feedback = text;
        archivedCount = count || 0;
        feedbackTimer.restart();
    }
    function follow(event) {
        if (!event?.target)
            return false;
        if (event.tab === 1 && event.target.startsWith("https://"))
            open(event.target);
        else if (event.tab === 2 && showAgents)
            session("open", event.target);
        else
            return false;
        notices = notices.filter(n => n !== event);
        expiry.stop();
        if (notices.length)
            expiry.start();
        return true;
    }
    // One short-lived notifier per desktop event. Discard actions from old profiles.
    Component {
        id: notifier
        Process {
            id: notification
            required property var eventData
            required property int sourceGeneration
            command: ["notify-send", "--app-name=Sprint", "--icon=sprintctl", "--action=open=Открыть", "--expire-time=15000", "--", "Sprint",
                eventData.text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")]
            stdout: SplitParser {
                onRead: line => {
                    if (line.trim() === "open" && notification.sourceGeneration === root.snapshot.generation)
                        root.follow(notification.eventData);
                }
            }
            onExited: destroy()
            Component.onCompleted: running = true
        }
    }
    function announce(events) {
        const allowed = (event, ch) => options.delivery?.[event.kind]?.[ch] !== false && (event.tab !== 2
                                                                                          || showAgents);
        history = history.filter(e => allowed(e, "history"));
        notices = notices.filter(e => allowed(e, "bar"));
        for (const event of events) {
            event.sequence = ++eventSequence;
            event.at = timeOf(Math.floor(Date.now() / 1000));
            if (event.history)
                history = [event].concat(history).slice(0, 40);
            if (event.bar)
                notices = notices.concat([event]).slice(-8);
            if (event.desktop)
                notifier.createObject(root, {
                                          eventData: event,
                                          sourceGeneration: snapshot.generation
                                      });
        }
        if (!notices.length)
            expiry.stop();
        if (notices.length && !expiry.running)
            expiry.start();
    }
    Timer {
        id: expiry
        interval: (root.options.noticeSeconds || 15) * 1000
        onTriggered: {
            root.notices = root.notices.slice(1);
            if (root.notices.length)
                restart();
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
    onDirectoryChanged: if (directory)
                            Qt.callLater(start)
    onShowAgentsChanged: {
        if (showAgents)
            poll();
        else if (sync.running)
            sync.write("hide-agents\n");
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
        command: [Quickshell.env("HOME") + "/.local/bin/sprintctl", "watch"].concat(root.pluginApi?.pluginSettings?.showAgents
                                                                                    === false ? ["--legacy-agents-off"] :
                                                                                                [])
        stdinEnabled: true
        onStarted: {
            if (root.pendingSetup)
                sync.write("setup\n");
            root.pendingSetup = false;
        }
        stdout: SplitParser {
            onRead: line => {
                try {
                    const value = JSON.parse(line);
                    if (!value.jira || !value.bitbucket || !value.feed)
                        throw Error();
                    const changed = root.snapshot.generation !== value.generation;
                    if (root.options.showNames !== false && value.options?.showNames === false) {
                        root.notices = root.notices.filter(e => e.tab !== 2);
                        root.history = root.history.filter(e => e.tab !== 2);
                    }
                    root.snapshot = value;
                    if (changed) {
                        root.notices = [];
                        root.history = [];
                        root.tabViews = ({});
                        root.feedback = "";
                        root.archivedCount = 0;
                        root.lastTab = value.tab || 0;
                    }
                    if (value.restored)
                        root.flash("Сессии восстановлены");
                    if (value.archivedCount)
                        root.flash("В архиве · " + value.archivedCount, value.archivedCount);
                    if (value.uiError)
                        root.flash(value.uiError);
                    if (value.launchError) {
                        root.launchError = value.launchError;
                        errorTimer.restart();
                    }
                    root.announce(value.notices || []);
                    root.failed = false;
                    if (changed)
                        root.poll();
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
