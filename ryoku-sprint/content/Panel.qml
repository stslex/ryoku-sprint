pragma ComponentBehavior: Bound

import QtQuick
import Ryoku.PluginKit
import Ryoku.PluginKit.Singletons

Item {
    id: root
    property var pluginApi
    property bool active: false
    property real s: 1
    property real widthBudget: 432
    property string density: "full"
    readonly property var service: pluginApi?.mainInstance
    readonly property var jira: service?.jira || ({})
    readonly property var bb: service?.bitbucket || ({})
    readonly property var ci: service?.jenkins || ({})
    readonly property bool ready: !!service?.configured
    readonly property var issues: service?.issues || []
    readonly property var prs: service?.pulls || []
    readonly property var agents: service?.agents || []
    readonly property var options: service?.options || ({})
    readonly property bool canBrowse: ready || !!service?.showAgents
    readonly property bool onboarding: !ready && tab !== 2
    property int pageSize: 8
    property int tab: 0
    property bool showDone: false
    property string expanded: ""
    readonly property var sections: {
        if (tab === 1)
            return split(prs, p => p.attention, "Требуют внимания", "Открытые");
        if (tab === 2) {
            const primary = agents.filter(a => !a.nested && a.client !== "process");
            const groups = options.showAgentState === false ? [{label:"Сессии", rows:primary}] :
                [["waiting","Ждут ответа"],["running","В работе"],["unread","Непрочитанные"],
                ["ready","Готовы к разбору"],["failed","Прерваны и ошибки"],["read","Просмотрены"],
                ["unknown","Без сигнала о состоянии"],["archived","В архиве"]]
                .map(([group,label])=>({group,label,rows:primary.filter(a=>a.state===group)}));
            groups.push({ label:"Подагенты и MCP", rows:agents.filter(a => a.nested) });
            groups.push({ label:"Процессы без сессии", rows:agents.filter(a => !a.nested && a.client === "process") });
            return groups.filter(s => s.rows.length);
        }
        return [["active", "В работе"], ["blocked", "Заблокированы"], ["review", "На ревью"],
                ["todo", "В очереди"], ["done", "Готово"]].map(([group, label]) => ({
                    label, group, rows: issues.filter(i => i.group === group)
                })).filter(section => section.rows.length);
    }
    readonly property string warning: {
        const messages = [];
        for (const [name, source] of [["Jira", jira], ["Bitbucket", bb], ["Jenkins", ci]]) {
            if (source.error) messages.push(name + " · " + source.error
                + (source.synced ? " · данные на " + service.timeOf(source.synced) : ""));
        }
        if (service?.snapshot.error) messages.push(service.snapshot.error);
        if (service?.launchError) messages.push(service.launchError);
        if (service?.failed) messages.push("Не удалось запустить sprintctl");
        if (tab === 2 && service?.feed.offline.length)
            messages.push("Нет связи · " + service.feed.offline.join(", "));
        return messages.join("\n");
    }
    function split(data, predicate, first, second) {
        return [{label: first, rows: data.filter(predicate)},
                {label: second, rows: data.filter(i => !predicate(i))}].filter(section => section.rows.length);
    }
    function state(a) {
        if (options.showAgentState === false) return "";
        if (a.raw === "waitingOnApproval") return "Ждёт подтверждения";
        if (a.raw === "queued") return "В очереди";
        const names = { waiting:"Ждёт ответа", ready:"Готов к разбору", read:"Просмотрен",
            unread:"Не прочитан", archived:"В архиве", unknown:"Статус неизвестен",
            active: "Работает", running: "Работает", queued: "В очереди",
            done: "Завершён", idle: "Свободен", failed: "Ошибка", systemError: "Ошибка",
            interrupted: "Прерван", cancelled: "Отменён", waitingOnApproval: "Ждёт подтверждения",
            waitingOnUserInput: "Ждёт ответа" };
        return names[a.state] || a.state;
    }
    function open(url) {
        service?.open(url);
        pluginApi?.closePanel();
    }
    function setup() {
        service?.setup();
        pluginApi?.closePanel();
    }
    function choose(index) {
        tab = index;
        service?.select(index);
    }
    function restoreTab() {
        if (service && service.noticeTab >= 0) {
            tab = service.noticeTab === 2 && !service.showAgents ? 0 : service.noticeTab;
            return;
        }
        const last = service?.lastTab || 0;
        tab = options.rememberTab === false || (last === 2 && !service?.showAgents) ? 0 : last;
    }
    Component.onCompleted: restoreTab()
    Connections {
        target: root.service || null
        function onLastTabChanged() { if (root.active) root.tab = root.service.lastTab; }
        function onNoticeTabChanged() { if (root.active && root.service.noticeTab >= 0) root.restoreTab(); }
        function onShowAgentsChanged() { if (!root.service.showAgents && root.tab === 2) root.choose(0); }
    }
    onActiveChanged: {
        if (active) { restoreTab(); service?.poll(); }
        else if (service) service.noticeTab = -1;
    }
    onTabChanged: {
        expanded = "";
        pageSize = 8;
        list.contentY = 0;
        if (active && options.animateTabs !== false) slide.restart();
        if (tab === 2) service?.poll();
    }
    implicitWidth: widthBudget
    implicitHeight: body.implicitHeight + 24 * s
    ParallelAnimation {
        id: slide
        NumberAnimation { target: list; property:"opacity"; from:0.35; to:1; duration:160; easing.type:Easing.OutCubic }
        NumberAnimation { target: shift; property:"y"; from:8*root.s; to:0; duration:190; easing.type:Easing.OutCubic }
    }

    component Mono: Text {
        color: Theme.faint
        textFormat: Text.PlainText
        font.family: Theme.mono
        font.pixelSize: 10 * root.s
        elide: Text.ElideRight
    }
    component Icon: Text {
        font.family: "Material Symbols Rounded"
        font.pixelSize: 17 * root.s
        renderType: Text.QtRendering
        color: Theme.dim
    }
    component Line: Rectangle {
        width: parent.width
        height: 1
        color: Theme.border
    }
    component Link: Mono {
        required property string url
        visible: url.length > 0
        color: pointer.containsMouse ? Theme.accent : Theme.dim
        font.letterSpacing: 0.8 * root.s
        font.weight: Font.DemiBold
        MouseArea {
            id: pointer
            anchors.fill: parent
            anchors.margins: -4 * root.s
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.open(parent.url)
        }
    }
    component Action: Mono {
        required property string verb
        required property string identity
        color: hit.containsMouse ? Theme.bright : Theme.accent
        font.weight: Font.DemiBold
        MouseArea {
            id: hit
            anchors.fill: parent
            anchors.margins: -4 * root.s
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.service.session(parent.verb, parent.identity)
        }
    }

    Column {
        id: body
        width: Math.max(0, root.width - 24 * root.s)
        x: 12 * root.s
        y: 12 * root.s
        spacing: 10 * root.s

        Item {
            width: parent.width
            height: 18 * root.s
            MicroLabel {
                label: "Sprint"
                s: root.s
                anchors.verticalCenter: parent.verticalCenter
            }
            Mono {
                anchors.right: settings.left
                anchors.rightMargin: 8 * root.s
                anchors.verticalCenter: parent.verticalCenter
                font.letterSpacing: 1.1 * root.s
                text: {
                    if (root.service?.refreshing) return "ОБНОВЛЕНИЕ";
                    if (root.service?.stale) return "НЕТ СВЕЖИХ ДАННЫХ";
                    const times = [root.jira.synced, root.bb.synced, root.ci.synced].filter(Boolean);
                    const at = times.length && Math.min(...times);
                    return at ? "SYNC " + root.service.timeOf(at) : "";
                }
            }
            Icon {
                id: settings
                anchors.right: refresh.left
                anchors.rightMargin: 14 * root.s
                anchors.verticalCenter: parent.verticalCenter
                text: "settings"
                color: setupHit.containsMouse ? Theme.accent : Theme.dim
                MouseArea {
                    id: setupHit
                    anchors.fill: parent
                    anchors.margins: -5 * root.s
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.setup()
                }
            }
            Icon {
                id: refresh
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: "refresh"
                color: refreshHit.containsMouse ? Theme.accent : Theme.dim
                RotationAnimation on rotation {
                    running: root.active && !!root.service?.refreshing
                    loops: Animation.Infinite
                    from: 0; to: 360; duration: 900
                    alwaysRunToEnd: true
                }
                MouseArea {
                    id: refreshHit
                    anchors.fill: parent
                    anchors.margins: -5 * root.s
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.service?.refresh()
                }
            }
        }

        Item {
            width: parent.width
            height: title.implicitHeight
            Text {
                id: title
                anchors.left: parent.left
                anchors.right: progress.left
                anchors.rightMargin: 10 * root.s
                text: root.onboarding ? "Подключите сервисы" : root.tab === 2 ? "Агенты" :
                    root.tab === 1 ? "Мои PR" : root.jira.names?.join(" · ") || "Мой спринт"
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: Theme.bright
                font.family: Theme.display
                font.pixelSize: 23 * root.s
                font.weight: Font.Medium
            }
            Mono {
                id: progress
                anchors.right: parent.right
                anchors.baseline: title.baseline
                text: root.tab === 2 ? "Активны " + root.service.live + " · Основных " + (root.service.snapshot.sessionCount ?? 0) : root.tab === 1 && root.ready ?
                    (root.service.snapshot.attention || 0) + " требуют внимания" :
                    root.jira.synced ? root.service.done + " / " + root.issues.length + " готово" : ""
                color: Theme.accent
                font.pixelSize: 11 * root.s
            }
        }
        Rectangle {
            visible: root.tab === 0 && root.issues.length > 0 && root.options.showDone !== false
            width: parent.width
            height: 4 * root.s
            color: Theme.hair
            Rectangle {
                height: parent.height
                width: parent.width * (root.service?.done || 0) / Math.max(1, root.issues.length)
                color: Theme.accent
                Behavior on width { NumberAnimation { duration: Motion.standard; easing.type: Easing.OutCubic } }
            }
        }
        Mono {
            width: parent.width
            visible: root.warning !== ""
            text: root.warning
            wrapMode: Text.Wrap
            color: Theme.accent
        }
        Text {
            visible: root.onboarding
            width: parent.width
            text: "Задачи из Jira, ваши PR в Bitbucket и сборки Jenkins. Укажите адреса и войдите в каждый сервис в окне Sprint."
            color: Theme.dim
            font.family: Theme.font
            font.pixelSize: 13 * root.s
            wrapMode: Text.Wrap
            lineHeight: 1.24
        }
        Rectangle {
            visible: root.onboarding
            width: parent.width
            height: 36 * root.s
            radius: 5 * root.s
            color: connectHit.containsMouse ? Theme.sheen : Theme.threadBg
            border.color: Theme.border
            Mono {
                anchors.centerIn: parent
                text: "НАСТРОИТЬ ПОДКЛЮЧЕНИЯ  ↗"
                font.letterSpacing: 1.2 * root.s
                font.weight: Font.DemiBold
                font.pixelSize: 11 * root.s
                color: Theme.accent
            }
            MouseArea {
                id: connectHit
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.setup()
            }
        }
        Item {
            visible: root.canBrowse
            width: parent.width
            height: 30 * root.s
            Line { anchors.bottom: parent.bottom }
            Row {
                anchors.fill: parent
                Repeater {
                    id: tabs
                    model: [
                        ["Задачи", root.jira.synced ? root.service.remaining : "–"],
                        ["PR", root.bb.synced ? root.prs.length : "–"],
                        ["Агенты", root.service?.live || 0]
                    ].slice(0, root.service?.showAgents ? 3 : 2)
                    delegate: Item {
                        id: choice
                        required property var modelData
                        required property int index
                        width: parent.width / tabs.count
                        height: parent.height
                        Mono {
                            anchors.centerIn: parent
                            anchors.verticalCenterOffset: -2 * root.s
                            text: choice.modelData.join("  ")
                            font.capitalization: Font.AllUppercase
                            font.weight: Font.DemiBold
                            font.letterSpacing: 1.2 * root.s
                            font.pixelSize: 11 * root.s
                            color: choice.index === root.tab || hit.containsMouse ? Theme.accent : Theme.dim
                        }
                        Rectangle {
                            anchors.bottom: parent.bottom
                            width: parent.width
                            height: 2 * root.s
                            color: Theme.accent
                            visible: choice.index === root.tab
                        }
                        MouseArea {
                            id: hit
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.choose(choice.index)
                        }
                    }
                }
            }
        }
        Text {
            visible: !root.onboarding && !root.sections.length
            width: parent.width
            text: {
                if (root.tab === 2) return "Нет сессий с выбранными фильтрами.";
                const synced = root.tab === 0 ? root.jira.synced : root.bb.synced;
                if (!synced) return root.service?.refreshing ? "Загрузка…" : "Проверьте подключение в настройках Sprint.";
                return root.tab === 0 ? "В открытых спринтах нет задач на вас." : "Нет открытых PR.";
            }
            wrapMode: Text.Wrap
            color: Theme.dim
            font.family: Theme.font
            font.pixelSize: 13 * root.s
            verticalAlignment: Text.AlignVCenter
            height: 54 * root.s
        }
        Flickable {
            id: list
            transform: Translate { id: shift }
            visible: root.sections.length > 0
            width: parent.width
            contentWidth: width
            contentHeight: groups.implicitHeight
            height: Math.min(contentHeight, 458 * root.s)
            boundsBehavior: Flickable.StopAtBounds
            clip: true
            interactive: contentHeight > height
            onContentHeightChanged: if (contentY > contentHeight - height) returnToBounds()
            Column {
                id: groups
                width: list.width
                spacing: 8 * root.s
                Repeater {
                    model: root.sections
                    delegate: Column {
                        id: block
                        required property var modelData
                        width: groups.width
                        readonly property bool done: modelData.group === "done"
                        Item {
                            width: parent.width
                            height: 22 * root.s
                            Mono {
                                anchors.verticalCenter: parent.verticalCenter
                                text: block.modelData.label + "  " + block.modelData.rows.length
                                color: block.done ? Theme.dim : Theme.accent
                                font.capitalization: Font.AllUppercase
                                font.letterSpacing: 1.8 * root.s
                                font.weight: Font.DemiBold
                            }
                            Action {
                                visible: root.tab === 2 && block.modelData.group === "ready"
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Очистить все"
                                verb: "archive"
                                identity: "ready"
                            }
                            Icon {
                                visible: block.done
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                text: root.showDone ? "expand_less" : "expand_more"
                            }
                            MouseArea {
                                anchors.fill: parent
                                enabled: block.done
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.showDone = !root.showDone
                            }
                        }
                        Repeater {
                            model: block.done && !root.showDone ? [] : root.tab === 2 ?
                                block.modelData.rows.slice(0, root.pageSize) : block.modelData.rows
                            delegate: Entry {
                                required property var modelData
                                dataRow: modelData
                                identity: modelData.url || modelData.identity
                                width: block.width
                            }
                        }
                        Mono {
                            visible: root.tab === 2 && block.modelData.rows.length > root.pageSize
                            text: "ЕЩЁ  ·  " + Math.max(0, block.modelData.rows.length - root.pageSize)
                            color: Theme.accent
                            height: 24 * root.s
                            verticalAlignment: Text.AlignVCenter
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.pageSize += 12
                            }
                        }
                    }
                }
            }
        }
        Line { visible: root.ready }
        Row {
            visible: root.ready
            width: parent.width
            spacing: 16 * root.s
            Link { text: "JIRA ↗"; url: root.jira.url || "" }
            Link { text: "BITBUCKET ↗"; url: root.bb.url || "" }
            Link { text: "JENKINS ↗"; url: root.ci.url || "" }
        }
    }

    component Entry: Item {
        id: entry
        required property var dataRow
        required property string identity
        readonly property bool task: !!dataRow.group
        readonly property bool pr: !!dataRow.repo
        readonly property bool agent: !task && !pr
        readonly property bool expanded: identity === root.expanded
        readonly property var linkedPrs: (dataRow.prs || []).map(i => root.prs[i]).filter(Boolean)
        readonly property var workers: (dataRow.workers || []).map(i => root.agents[i]).filter(Boolean)
        readonly property bool prominent: task ? (dataRow.group === "active" || dataRow.group === "blocked")
                                              : pr ? !!dataRow.attention : !!dataRow.live
        readonly property var childrenRows: dataRow.children || []
        height: header.height + more.height + thread.height
        function toggle() { root.expanded = expanded ? "" : identity; }
        function subtitle() {
            if (agent) return [root.state(dataRow), dataRow.nickname, dataRow.project, dataRow.model, dataRow.activity,
                dataRow.nested ? "↳ " + (dataRow.parentTitle || (dataRow.client === "routes" ? "Agent Routes" : "Подагент")) : "",
                dataRow.inferred ? "по ветке" : ""].filter(Boolean).join(" · ");
            const parts = [dataRow.status];
            if (childrenRows.length) parts.push("Подзадач " + childrenRows.length);
            if (dataRow.parent) parts.push("↳ " + dataRow.parent);
            if (pr) {
                parts.push("✓ " + dataRow.approved + "/" + dataRow.reviewers);
                if (dataRow.ci) parts.push("CI · " + dataRow.ci.status);
                else if (expanded) parts.push("CI · нет данных");
                if (dataRow.tasks) parts.push("Открыто замечаний " + dataRow.tasks);
            } else {
                for (const p of linkedPrs) parts.push("PR " + p.id + " · " + p.status);
            }
            for (const a of workers) {
                if (a.live || expanded) parts.push(a.name + " · " + root.state(a) + (a.inferred ? " (по ветке)" : ""));
            }
            return parts.join("  ·  ");
        }
        Rectangle {
            anchors.fill: parent
            color: entry.expanded ? Theme.threadBg : hover.hovered ? Theme.sheen : "transparent"
            Behavior on color { ColorAnimation { duration: Motion.fast } }
        }
        HoverHandler { id: hover }
        Rectangle {
            x: 77 * root.s
            y: 5 * root.s
            width: 2 * root.s
            height: Math.max(0, parent.height - 2 * y)
            color: entry.prominent ? Theme.accent : Theme.hair
        }
        Item {
            id: header
            width: parent.width
            height: Math.max(labels.implicitHeight, 31 * root.s) + 12 * root.s
            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    if (entry.agent && entry.dataRow.open) {
                        root.service.session("open",entry.identity);
                        root.pluginApi?.closePanel();
                    } else entry.toggle();
                }
            }
            Column {
                x: 2 * root.s
                y: 6 * root.s
                width: 72 * root.s
                spacing: 2 * root.s
                Mono {
                    width: parent.width
                    text: entry.agent ? entry.dataRow.keys[0] || entry.dataRow.name : entry.dataRow.id
                    color: entry.prominent ? Theme.accent : Theme.bright
                    font.pixelSize: 11.5 * root.s
                    font.weight: Font.Medium
                }
                Mono {
                    width: parent.width
                    text: entry.pr ? entry.dataRow.repo : entry.agent ? (entry.dataRow.keys.length ?
                        entry.dataRow.name : entry.dataRow.updated ? root.service.timeOf(entry.dataRow.updated) : "")
                        : entry.workers.some(a => a.live) ? "● LIVE" : entry.linkedPrs.length ? "PR" : ""
                    color: entry.workers.some(a => a.live) ? Theme.accent : Theme.faint
                    font.pixelSize: 9.5 * root.s
                }
            }
            Column {
                id: labels
                x: 89 * root.s
                y: 6 * root.s
                width: Math.max(0, parent.width - x - 30 * root.s)
                spacing: 2 * root.s
                Text {
                    width: parent.width
                    text: entry.agent ? (entry.dataRow.nested ? "↳ " : "") + (entry.dataRow.title || entry.dataRow.name) : entry.dataRow.title
                    textFormat: Text.PlainText
                    color: Theme.bright
                    font.family: Theme.font
                    font.weight: entry.prominent ? Font.DemiBold : Font.Normal
                    font.pixelSize: 13 * root.s
                    wrapMode: entry.expanded ? Text.Wrap : Text.NoWrap
                    elide: Text.ElideRight
                }
                Mono {
                    width: parent.width
                    text: entry.subtitle()
                    wrapMode: entry.expanded ? Text.Wrap : Text.NoWrap
                }
            }
            Icon {
                anchors.right: parent.right
                anchors.rightMargin: 3 * root.s
                anchors.verticalCenter: parent.verticalCenter
                text: entry.agent ? "expand_more" : "north_east"
                rotation: entry.agent && entry.expanded ? 180 : 0
                color: go.containsMouse ? Theme.accent : Theme.faint
                MouseArea {
                    id: go
                    anchors.fill: parent
                    anchors.margins: -6 * root.s
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: entry.agent ? entry.toggle() : root.open(entry.dataRow.url)
                }
            }
        }
        Column {
            id: thread
            width: parent.width - 92 * root.s
            x: 89 * root.s
            y: header.height
            height: implicitHeight
            Repeater {
                model: entry.dataRow.merged && !entry.expanded ? [] : entry.childrenRows
                delegate: Link {
                    required property var modelData
                    width: thread.width
                    height: 21 * root.s
                    url: modelData.url
                    text: "↳ " + modelData.id + " · " + modelData.status + " · " + modelData.title
                }
            }
        }
        Column {
            id: more
            x: 89 * root.s
            y: header.height + thread.height
            width: Math.max(0, parent.width - x - 6 * root.s)
            height: entry.expanded ? implicitHeight : 0
            spacing: 7 * root.s
            bottomPadding: 9 * root.s
            clip: true
            Behavior on height { NumberAnimation { duration: Motion.fast; easing.type: Easing.OutCubic } }
            Mono {
                width: parent.width
                visible: !entry.task
                text: entry.pr ? entry.dataRow.branch + " → " + entry.dataRow.target
                        + "\nКомментариев " + entry.dataRow.comments
                    : entry.agent ? [entry.dataRow.open ? entry.dataRow.open + " ↗" : "",
                        entry.dataRow.branch, entry.dataRow.phase, entry.dataRow.effort, entry.dataRow.backend,
                        entry.dataRow.steps ? "Шагов " + entry.dataRow.steps : "",
                        entry.dataRow.tokens ? "Токенов " + entry.dataRow.tokens : "",
                        entry.dataRow.size ? "Контекст " + entry.dataRow.used + " / " + entry.dataRow.size : "",
                        entry.dataRow.elapsed ? "Время " + Math.floor(entry.dataRow.elapsed) + " с" : "",
                        entry.dataRow.updated ? root.service.timeOf(entry.dataRow.updated) : ""
                    ].filter(Boolean).join(" · ") : ""
                wrapMode: Text.Wrap
            }
            Row {
                spacing: 18 * root.s
                visible: entry.agent && !entry.dataRow.live
                Action {
                    identity: entry.identity
                    visible: entry.dataRow.state !== "archived"
                    text: entry.dataRow.state === "read" ? "НЕ ПРОЧИТАНО" : "ПРОЧИТАНО"
                    verb: entry.dataRow.state === "read" ? "unread" : "read"
                }
                Action {
                    identity: entry.identity
                    text: entry.dataRow.state === "archived" ? "ВЕРНУТЬ" : "В АРХИВ"
                    verb: entry.dataRow.state === "archived" ? "restore" : "archived"
                }
            }
            Repeater {
                model: entry.linkedPrs
                delegate: Link {
                    required property var modelData
                    width: more.width
                    text: "PR " + modelData.id + " ↗  ·  " + modelData.repo + "  ·  ✓ " + modelData.approved + "/" + modelData.reviewers
                    url: modelData.url
                }
            }
            Repeater {
                model: entry.dataRow.issueLinks || (entry.dataRow.issues || []).map(i => root.issues[i]).filter(Boolean)
                delegate: Link {
                    required property var modelData
                    width: more.width
                    text: modelData.id + " ↗  ·  " + modelData.title
                    url: modelData.url
                }
            }
            Link {
                text: "JENKINS ↗  ·  " + (entry.dataRow.ci?.status || "")
                url: entry.dataRow.ci?.url || ""
                color: entry.dataRow.ci?.failed ? Theme.accent : Theme.dim
            }
            Link {
                text: entry.task ? "ОТКРЫТЬ В JIRA ↗" : "ОТКРЫТЬ В BITBUCKET ↗"
                url: entry.dataRow.url || ""
            }
        }
    }
}
