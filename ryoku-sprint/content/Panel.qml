pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls as Controls
import Ryoku.PluginKit.Singletons

Item {
    id: root
    property var pluginApi
    property bool active: false
    property real s: 1
    property real widthBudget: 432
    property string density: "full"
    readonly property var service: pluginApi?.mainInstance
    readonly property var snapshot: service?.snapshot || ({})
    readonly property var options: service?.options || ({})
    readonly property var jira: service?.jira || ({})
    readonly property var bb: service?.bitbucket || ({})
    readonly property var ci: service?.jenkins || ({})
    readonly property var issues: service?.issues || []
    readonly property var prs: service?.pulls || []
    readonly property var agents: service?.agents || []
    readonly property bool compact: options.density === "compact"
    readonly property bool motion: options.animateTabs !== false
    readonly property bool light: Theme.bright.hslLightness < .5
    readonly property color amber: light ? "#915009" : "#f5bc78"
    readonly property color coral: light ? "#ac3029" : "#ff928b"
    readonly property color mint: light ? "#127554" : "#79d6b9"
    readonly property color blue: light ? "#195eaa" : "#99befe"
    readonly property color muted: Qt.rgba(Theme.bright.r, Theme.bright.g, Theme.bright.b, .68)
    readonly property real pad: Math.round(16 * s)
    readonly property bool history: subpage === "history"
    readonly property bool filtering: subpage === "filters"
    readonly property bool onboarding: !service?.configured && tab !== 2 && subpage === ""
    readonly property int total: snapshot.sprintTotal ?? issues.length
    readonly property int done: snapshot.sprintDone ?? snapshot.done ?? 0
    readonly property int primary: snapshot.sessionCount ?? 0
    readonly property var hidden: options.hiddenStates || ["archived"]
    property int tab: 0
    property string expanded: ""
    property string expandedChild: ""
    readonly property var ready: agents.filter(a => a.state === "ready" && !a.live && !a.nested && a.client !== "process")
    function rowKey(item) {
        if (item?.event)
            return "event:" + (item.event.sequence ?? JSON.stringify(item.event));
        return item?.row ? link(item.row) : item?.group ? "group:" + item.group : item?.filter ? "filter:" + item.filter[0] : "";
    }
    property var groupViews: ({})
    function toggleGroup(item) {
        const updated = Object.assign({}, groupViews);
        updated[item.group] = !item.folded;
        groupViews = updated;
        if (item.folded)
            Qt.callLater(ensureCurrent);
    }
    property string subpage: ""
    property var menuItem: null
    property real menuY: 0
    property bool keyboard: false
    property bool initialized: false
    property int viewRevision: 0
    property var displayed: []
    // Replacing a JS array resets ListView's viewport. Reapply the offset only
    // if no tab switch, focus change or user scroll superseded this update.
    onRowsChanged: {
        const revision = ++viewRevision;
        const offset = list.contentY - list.originY;
        const old = rowKey(displayed[list.currentIndex]);
        displayed = rows;
        if (!initialized || !active)
            return;
        if (old)
            list.currentIndex = rows.findIndex(x => rowKey(x) === old);
        Qt.callLater(() => {
            if (revision !== viewRevision || list.moving)
                return;
            list.forceLayout();
            list.contentY = list.originY + Math.max(0, Math.min(offset, list.contentHeight - list.height));
            if (keyboard && old && list.currentIndex >= 0 && !expandedChild)
                ensureCurrent();
        });
    }
    // Orpheus also scrolls over-height cards. Keep our only viewport within its budget.
    implicitWidth: widthBudget
    implicitHeight: Math.max(0, Math.min(584 * s, 632, (Screen.height || 1000) - Math.round(36 * s) - 56))
    clip: true
    readonly property var warnings: {
        const out = [];
        for (const [name, source] of [["Jira", jira], ["Bitbucket", bb], ["Jenkins", ci]]) {
            if (source.error)
                out.push(name + " · " + source.error + (source.synced ? " · на " + service.timeOf(source.synced) : ""));
        }
        if (snapshot.error)
            out.push(snapshot.error);
        if (service?.failed)
            out.push("Нет связи со Sprint");
        if (tab === 2 && service?.feed.offline?.length)
            out.push("Недоступны · " + service.feed.offline.join(", "));
        return out;
    }
    function state(a) {
        if (a.raw === "waitingOnApproval")
            return "Нужно подтверждение";
        if (a.raw === "queued")
            return "В очереди";
        return ({
                waiting: "Ждёт ответа",
                running: "Работает",
                ready: "Готов к разбору",
                unread: "Новый результат",
                read: "Просмотрено",
                failed: "Ошибка",
                archived: "В архиве",
                unknown: "Нет данных"
            })[a.state] || a.state || "";
    }
    function link(row) {
        return row?.url || row?.identity || "";
    }
    function setup() {
        service?.setup();
        pluginApi?.closePanel();
    }
    function open(url) {
        if (url) {
            service?.open(url);
            pluginApi?.closePanel();
        }
    }
    function openItem(row) {
        if (row.url)
            open(row.url);
        else if (row.open) {
            service.session("open", row.identity);
            pluginApi?.closePanel();
        } else {
            expanded = link(row);
            service?.flash("Для этой сессии нет ссылки на чат");
        }
    }
    function reveal(row) {
        expandedChild = "";
        expanded = expanded === link(row) ? "" : link(row);
        if (expanded)
            ensureTimer.restart();
    }
    Timer {
        id: ensureTimer
        interval: root.motion ? 165 : 10
        onTriggered: root.ensureCurrent()
    }
    function ensureCurrent() {
        if (list.currentIndex >= 0)
            list.positionViewAtIndex(list.currentIndex, ListView.Contain);
    }
    Timer {
        id: childTimer
        property Item target
        // Wait for the nested columns and linked PR delegates to lay out.
        interval: 50
        onTriggered: root.revealChild(target)
    }
    // A threaded task can be much taller than the viewport. Keep just the
    // selected child and its actions visible without jumping to its parent.
    function revealChild(child) {
        if (!child || !child.unfolded || !active || list.moving)
            return;
        list.forceLayout();
        const top = child.mapToItem(list.contentItem, 0, 0).y;
        const bottom = top + Math.min(child.height, list.height);
        const y = Math.min(top, Math.max(list.contentY, bottom - list.height));
        list.contentY = list.originY + Math.max(0, Math.min(y - list.originY, list.contentHeight - list.height));
    }
    function choose(index) {
        if (subpage)
            subpage = "";
        else
            saveView(tab);
        menuItem = null;
        tab = index;
        restoreView();
        service?.select(index);
        forceActiveFocus();
    }
    function saveView(which) {
        if (!initialized || !service || subpage)
            return;
        service.tabViews[which] = {
            expanded: expanded,
            y: Math.max(0, list.contentY - list.originY),
            focus: rowKey(displayed[list.currentIndex]),
            child: expandedChild,
            groups: groupViews
        };
    }
    function restoreView() {
        const view = service?.tabViews?.[tab] || {};
        expanded = view.expanded || "";
        expandedChild = view.child || "";
        groupViews = view.groups || {};
        list.currentIndex = view.focus ? rows.findIndex(x => rowKey(x) === view.focus) : -1;
        ++viewRevision;
        const activeTab = tab;
        Qt.callLater(() => {
            if (subpage || activeTab !== tab)
                return;
            list.forceLayout();
            list.contentY = list.originY + Math.min(view.y || 0, Math.max(0, list.contentHeight - list.height));
        });
    }
    function switchLayer(next) {
        if (!subpage)
            saveView(tab);
        expanded = "";
        expandedChild = "";
        subpage = next;
        menuItem = null;
        if (!subpage)
            restoreView();
        else {
            ++viewRevision;
            list.currentIndex = -1;
            list.positionViewAtBeginning();
        }
        forceActiveFocus();
    }
    function enter() {
        if (!service)
            return;
        const previous = options.rememberTab === false ? 0 : service.lastTab || 0;
        tab = previous === 2 && !service.showAgents ? 0 : previous;
        initialized = true;
        restoreView();
        if (active) {
            service.poll();
            Qt.callLater(() => {
                if (active)
                    forceActiveFocus();
            });
        }
    }
    Component.onCompleted: {
        displayed = rows;
        enter();
    }
    onServiceChanged: if (service && !initialized)
        Qt.callLater(() => {
            if (!initialized)
                enter();
        })
    onActiveChanged: {
        if (active)
            enter();
        else {
            saveView(tab);
            subpage = "";
            menuItem = null;
        }
    }
    Component.onDestruction: if (active)
        saveView(tab)
    onTabChanged: {
        if (initialized && active && motion)
            slide.restart();
        if (tab === 2 && active)
            service?.poll();
    }
    Connections {
        target: root.service || null
        function onLastTabChanged() {
            if (root.active && root.tab !== root.service.lastTab && root.options.rememberTab !== false)
                root.enter();
        }
        function onShowAgentsChanged() {
            if (root.tab === 2 && !root.service.showAgents)
                root.choose(0);
        }
    }
    function filters() {
        if (tab === 0)
            return [["showActive", "В работе"], ["showBlocked", "Заблокированы"], ["showReview", "На ревью"], ["showTodo", "В очереди"], ["showDone", "Завершённые"]];
        if (tab === 1)
            return [["showDrafts", "Показывать черновики"], ["prioritize", "Сначала важное"]];
        return [["showNested", "Вложенные сессии"], ["showUnlinked", "Без привязки к задаче"], ["running", "Работают"], ["waiting", "Ждут ответа"], ["unread", "Непрочитанные"], ["ready", "Готовы к разбору"], ["failed", "Ошибки"], ["read", "Просмотренные"], ["unknown", "Без статуса"], ["archived", "Архив"]];
    }
    function enabledFilter(k) {
        return tab === 2 && !k.startsWith("show") ? !hidden.includes(k) : (options[k] ?? !["showDrafts", "showNested"].includes(k));
    }
    function change(k) {
        const v = enabledFilter(k);

        if (tab === 2 && !k.startsWith("show"))
            service.patch({
                hiddenStates: v ? hidden.concat([k]) : hidden.filter(x => x !== k)
            });
        else {
            const delta = {};
            delta[k] = !v;
            service.patch(delta);
        }
    }
    // Limits are never sessions. A failed provider stays visible with an
    // explicit missing state instead of looking like zero remaining quota.
    function quotaRows(out) {
        const selected = options.limitProviders || [];
        if (!selected.length)
            return;
        const key = "limits";
        const folded = groupViews[key] ?? false;
        out.push({
            heading: "Остаток лимитов",
            count: "",
            group: key,
            collapsible: true,
            folded
        });
        if (folded)
            return;
        for (const provider of selected) {
            const name = provider === "codex" ? "Codex" : "Antigravity";
            const data = snapshot.limits?.[provider];
            if (!data?.length) {
                out.push({
                    usage: name,
                    usageNote: data ? "Нет данных" : "Обновление…"
                });
                continue;
            }
            const byGroup = new Map();
            for (const sample of data) {
                const group = sample.group.toLowerCase() === provider ? name : name + " · " + sample.group;
                if (!byGroup.has(group))
                    byGroup.set(group, []);
                byGroup.get(group).push(sample);
            }
            byGroup.forEach((items, title) => {
                for (const item of items) {
                    const d = new Date(typeof item.reset === "number" ? item.reset * 1000 : item.reset || "");
                    const valid = isFinite(d.getTime());
                    const expired = valid && d.getTime() <= Date.now();
                    const reset = valid && !expired ? "  ·  Сброс " + service.timeOf(d.getTime() / 1000) : "";
                    out.push({
                        usage: title,
                        usageNote: item.window + reset,
                        remaining: expired ? null : item.remaining
                    });
                }
            });
        }
    }
    readonly property var rows: {
        if (history) {
            const inbox = [];
            if (ready.length) {
                inbox.push({
                    heading: "Готовы к разбору",
                    count: ready.length,
                    group: "ready"
                });
                for (const row of ready)
                    inbox.push({
                        row
                    });
            }
            const events = service?.history || [];
            if (events.length)
                inbox.push({
                    heading: "История",
                    count: events.length,
                    group: "events"
                });
            for (const event of events)
                inbox.push({
                    event
                });
            return inbox;
        }
        if (filtering)
            return filters().map(f => ({
                        filter: f
                    }));
        if (onboarding)
            return [];
        const out = [];
        function group(key, label, items) {
            if (!items.length)
                return;
            const collapsible = ["done", "unknown", "read", "archived", "nested", "process"].includes(key);
            const initiallyClosed = key === "done" || (["unknown", "read", "archived", "nested"].includes(key) && items.length > 3 && !items.some(a => a.live));
            const folded = collapsible && (groupViews[key] ?? initiallyClosed);
            out.push({
                heading: label,
                count: items.length,
                group: key,
                collapsible,
                folded
            });
            if (!folded)
                for (const row of items)
                    out.push({
                        row
                    });
        }
        const first = options.prioritize !== false;
        if (tab === 0) {
            if (first)
                group("important", "Требуют внимания", issues.filter(t => t.urgent && t.group !== "done"));
            for (const [key, name] of [["blocked", "Заблокированы"], ["active", "В работе"], ["review", "На ревью"], ["todo", "В очереди"], ["done", "Готово"]])
                group(key, name, issues.filter(t => t.group === key && (!first || !t.urgent || key === "done")));
        } else if (tab === 1) {
            if (first)
                group("important", "Требуют внимания", prs.filter(p => p.urgent ?? p.attention));
            group("open", "Открытые", prs.filter(p => !first || !(p.urgent ?? p.attention)));
        } else {
            const main = agents.filter(a => !a.nested && a.client !== "process");
            const order = [["waiting", "Ждут ответа"], ["failed", "Прерваны и ошибки"], ["unread", "Непрочитанные"], ["ready", "Готовы к разбору"], ["running", "Работают"], ["unknown", "Без статуса"], ["read", "Просмотрены"], ["archived", "В архиве"]];
            if (!first)
                order.unshift(order.splice(4, 1)[0]);
            for (const [key, label] of order.slice(0, 5))
                group(key, label, main.filter(a => a.state === key));
            quotaRows(out);
            const nested = agents.filter(a => a.nested);
            group("nestedLive", "Активные подагенты", nested.filter(a => a.live));
            for (const [key, label] of order.slice(5))
                group(key, label, main.filter(a => a.state === key));
            group("nested", "Остальные подагенты", nested.filter(a => !a.live));
            group("process", "Процессы без сессии", agents.filter(a => !a.nested && a.client === "process"));
        }
        return out;
    }
    function context(row, y) {
        menuItem = row;
        Qt.callLater(() => {
            if (menuItem)
                (firstMenuAction.visible ? firstMenuAction : detailsMenuAction).forceActiveFocus();
        });
        menuY = Math.max(8 * s, Math.min(y, root.height - menu.height - 12 * s));
    }
    function keyPress(e) {
        const k = e.key;
        if (k === Qt.Key_Escape) {
            if (menuItem)
                menuItem = null;
            else if (subpage)
                switchLayer("");
            else if (expandedChild)
                expandedChild = "";
            else if (expanded)
                expanded = "";
            else
                pluginApi?.closePanel();
        } else if (menuItem) {
            const actions = Array.from(choices.children).filter(item => item.visible && item.enabled);
            const current = actions.findIndex(item => item.activeFocus);
            if ((k === Qt.Key_Up || k === Qt.Key_Down || k === Qt.Key_Tab || k === Qt.Key_Backtab) && actions.length) {
                const delta = k === Qt.Key_Up || k === Qt.Key_Backtab ? -1 : 1;
                actions[(current + actions.length + delta) % actions.length].forceActiveFocus();
            }
            e.accepted = true;
            return;
        } else if (k === Qt.Key_Left || k === Qt.Key_Right) {
            const n = service.showAgents ? 3 : 2;
            choose((tab + n + (k === Qt.Key_Left ? -1 : 1)) % n);
        } else if (k === Qt.Key_Up || k === Qt.Key_Down) {
            const step = k === Qt.Key_Up ? -1 : 1;
            let idx = list.currentIndex < 0 ? (step === 1 ? -1 : rows.length) : list.currentIndex;
            do {
                idx += step;
            } while (rows[idx]?.usage || (rows[idx]?.heading && !rows[idx].collapsible))
            if (rows[idx]) {
                keyboard = true;
                list.currentIndex = idx;
                ensureCurrent();
            }
        } else if (k === Qt.Key_Space || k === Qt.Key_Return || k === Qt.Key_Enter || k === Qt.Key_Menu) {
            const item = rows[list.currentIndex];
            if (!item)
                return;
            if (item.filter)
                change(item.filter[0]);
            else if (item.event)
                follow(item.event);
            else if (item.collapsible)
                toggleGroup(item);
            else if (item.row) {
                if (k === Qt.Key_Menu)
                    context(item.row, height / 2);
                else
                    reveal(item.row);
            }
        } else
            return;
        e.accepted = true;
    }
    onMenuItemChanged: if (!menuItem && active)
        forceActiveFocus()
    Keys.onPressed: event => keyPress(event)
    function follow(event) {
        if (service.follow(event))
            pluginApi?.closePanel();
        else
            service.flash("Источник больше недоступен");
    }
    component Label: Text {
        color: Theme.bright
        font.family: "Inter"
        font.pixelSize: 13 * root.s
        textFormat: Text.PlainText
        elide: Text.ElideRight
        verticalAlignment: Text.AlignVCenter
    }
    component Icon: Label {
        font.family: "Material Symbols Rounded"
        font.pixelSize: 19 * root.s
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideNone
    }
    component SprintMark: SprintRing {
        id: mark
        total: root.total
        done: root.done
        motion: root.active && root.motion
        ink: root.blue
        track: hasSprint ? Qt.rgba(Theme.bright.r, Theme.bright.g, Theme.bright.b, .21) : Theme.bright
        Label {
            readonly property string counts: root.total ? root.done + "/" + root.total : ""
            readonly property bool stacked: counts.length > 5
            anchors.centerIn: parent
            width: mark.width * .7
            horizontalAlignment: Text.AlignHCenter
            text: stacked ? counts.replace("/", "\n") : counts
            Accessible.name: root.total ? "Готово в спринте " + root.done + " из " + root.total : "Sprint"
            font.weight: Font.DemiBold
            font.features: ({ "tnum": 1 })
            font.pixelSize: (stacked ? 9 : 12) * root.s
            fontSizeMode: Text.HorizontalFit
            minimumPixelSize: Math.floor(8 * root.s)
            elide: Text.ElideNone
            Rectangle {
                visible: parent.stacked
                anchors.centerIn: parent
                width: parent.paintedWidth
                height: 1
                color: root.muted
            }
        }
    }
    component Action: Rectangle {
        id: action
        property string glyph: ""
        property string caption: ""
        property string hint: caption
        property color ink: root.muted
        property bool selected: false
        property bool raised: false
        property bool menuOption: false
        signal fire
        implicitHeight: 32 * root.s
        implicitWidth: Math.max(32 * root.s, content.implicitWidth + 16 * root.s)
        radius: 9 * root.s
        activeFocusOnTab: visible && enabled && (!root.menuItem || menuOption)
        Keys.onTabPressed: event => {
            if (menuOption)
                root.keyPress(event);
            else
                event.accepted = false;
        }
        Keys.onBacktabPressed: event => {
            if (menuOption)
                root.keyPress(event);
            else
                event.accepted = false;
        }
        border.color: activeFocus && !menuOption ? Theme.accent : "transparent"
        color: selected ? Theme.threadBg : mouse.containsMouse || raised || (menuOption && activeFocus) ? Theme.sheen : "transparent"
        Accessible.name: hint
        Accessible.role: Accessible.Button
        Accessible.onPressAction: fire()
        Keys.onReturnPressed: fire()
        Keys.onEnterPressed: fire()
        Keys.onSpacePressed: fire()
        Row {
            id: content
            anchors.verticalCenter: parent.verticalCenter
            x: action.menuOption ? 10 * root.s : (parent.width - width) / 2
            spacing: (action.menuOption ? 10 : 4) * root.s
            Icon {
                visible: !!action.glyph
                text: action.glyph
                color: action.ink
                anchors.verticalCenter: parent.verticalCenter
            }
            Label {
                visible: !!action.caption
                text: action.caption
                width: action.menuOption ? Math.max(0, action.width - 50 * root.s) : implicitWidth
                color: action.ink
                font.pixelSize: 12 * root.s
                font.weight: Font.Medium
                anchors.verticalCenter: parent.verticalCenter
            }
        }
        MouseArea {
            id: mouse
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            hoverEnabled: true
            onClicked: action.fire()
        }
    }
    Column {
        id: top
        x: root.pad
        y: 12 * root.s
        width: parent.width - 2 * x
        spacing: 10 * root.s
        Item {
            width: parent.width
            height: 42 * root.s
            SprintMark {
                id: logo
                height: parent.height
            }
            Label {
                anchors.left: logo.right
                anchors.leftMargin: 10 * root.s
                anchors.right: actions.left
                anchors.rightMargin: 4 * root.s
                anchors.verticalCenter: parent.verticalCenter
                text: root.history ? "Уведомления" : root.filtering ? "Фильтры" : root.tab === 2 ? "Агенты" : root.tab === 1 ? "Мои PR" : root.jira.names?.join(" · ") || "Мой спринт"
                font.weight: Font.DemiBold
                font.pixelSize: 19 * root.s
            }
            Row {
                id: actions
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2 * root.s
                Action {
                    glyph: "tune"
                    hint: "Фильтры"
                    selected: root.filtering
                    onFire: root.switchLayer(root.filtering ? "" : "filters")
                }
                Action {
                    glyph: "notifications"
                    hint: "К разбору и уведомления"
                    selected: root.history
                    onFire: root.switchLayer(root.history ? "" : "history")
                    Rectangle {
                        visible: root.ready.length > 0 || (root.service?.history?.length || 0) > 0
                        radius: width / 2
                        width: 6 * root.s
                        height: width
                        color: root.amber
                        x: parent.width - width - 4 * root.s
                        y: 5 * root.s
                    }
                }
                Action {
                    glyph: "settings"
                    hint: "Настройки"
                    onFire: root.setup()
                }
            }
        }
        Item {
            width: parent.width
            height: 34 * root.s
            Rectangle {
                anchors.fill: parent
                radius: 10 * root.s
                color: Theme.sheen
            }
            Rectangle {
                x: 3 * root.s + root.tab * width
                y: 3 * root.s
                height: parent.height - 2 * y
                width: (parent.width - 6 * root.s) / tabs.count
                color: Theme.threadBg
                radius: 8 * root.s
                Behavior on x {
                    enabled: root.motion
                    NumberAnimation {
                        duration: 170
                        easing.type: Easing.OutCubic
                    }
                }
            }
            Row {
                x: 3 * root.s
                width: parent.width - 2 * x
                height: parent.height
                Repeater {
                    id: tabs
                    model: [["Задачи", root.jira.synced ? root.snapshot.remaining : "–"], ["PR", root.bb.synced ? root.prs.length : "–"], ["Агенты", root.primary]].slice(0, root.service?.showAgents ? 3 : 2)
                    delegate: Action {
                        required property var modelData
                        required property int index
                        width: parent.width / tabs.count
                        height: parent.height
                        caption: modelData.join("   ")
                        ink: root.tab === index ? Theme.bright : root.muted
                        onFire: root.choose(index)
                    }
                }
            }
        }
        Item {
            width: parent.width
            visible: !root.onboarding && !!metric.text
            height: 20 * root.s
            Label {
                id: metric
                anchors.verticalCenter: parent.verticalCenter
                text: root.history ? "Входящие" : root.filtering ? "Показывать во вкладке" : root.tab === 2 ? "Работают · " + (root.service?.live || 0) : root.tab === 1 ? "Нужна реакция · " + (root.snapshot.attention || 0) : ""
                color: root.muted
                font.pixelSize: 12 * root.s
            }
            Action {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                visible: root.tab === 2 && !root.subpage && root.ready.length > 0
                glyph: "inbox"
                caption: "К разбору · " + root.ready.length
                ink: root.mint
                onFire: root.switchLayer("history")
            }
            Action {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                visible: !!root.subpage
                caption: root.history && root.service?.history?.length ? "Очистить историю" : "Готово"
                onFire: {
                    if (root.history && root.service.history.length)
                        root.service.history = [];
                    else
                        root.switchLayer("");
                }
            }
        }
        Rectangle {
            visible: root.warnings.length > 0 && !root.subpage
            width: parent.width
            height: visible ? Math.min(70 * root.s, warningText.implicitHeight + 16 * root.s) : 0
            color: Qt.rgba(root.amber.r, root.amber.g, root.amber.b, .1)
            radius: 9 * root.s
            Label {
                id: warningText
                anchors.left: parent.left
                anchors.leftMargin: 10 * root.s
                anchors.right: retry.left
                anchors.verticalCenter: parent.verticalCenter
                wrapMode: Text.Wrap
                maximumLineCount: 3
                text: root.warnings.join("\n")
                font.pixelSize: 12 * root.s
                color: root.amber
            }
            Action {
                id: retry
                anchors.verticalCenter: parent.verticalCenter
                anchors.right: parent.right
                readonly property bool auth: root.warnings.some(w => w.includes("токен") || w.includes("ключей"))
                caption: auth ? "Настроить" : "Повторить"
                onFire: auth ? root.setup() : root.service.refresh()
            }
        }
    }
    ParallelAnimation {
        id: slide
        NumberAnimation {
            target: list
            property: "opacity"
            from: .55
            to: 1
            duration: 150
        }
        NumberAnimation {
            target: shift
            property: "y"
            from: 4 * root.s
            to: 0
            duration: 160
            easing.type: Easing.OutCubic
        }
    }
    ListView {
        id: list
        anchors.top: top.bottom
        anchors.topMargin: 8 * root.s
        anchors.bottom: foot.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: 8 * root.s
        model: root.displayed
        clip: true
        currentIndex: -1
        highlightFollowsCurrentItem: false
        boundsBehavior: Flickable.StopAtBounds
        transform: Translate {
            id: shift
        }
        Controls.ScrollBar.vertical: Controls.ScrollBar {
            policy: Controls.ScrollBar.AsNeeded
        }
        delegate: Column {
            id: line
            required property var modelData
            required property int index
            width: list.width
            readonly property bool focused: root.keyboard && list.currentIndex === index
            Loader {
                active: !!line.modelData.usage
                width: parent.width
                sourceComponent: Component {
                    Item {
                        readonly property var usage: line.modelData
                        readonly property bool measured: typeof usage.remaining === "number"
                        height: 46 * root.s
                        Column {
                            x: 8 * root.s
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.max(0, parent.width - 92 * root.s)
                            spacing: 3 * root.s
                            Label {
                                text: usage?.usage || ""
                                width: parent.width
                                font.weight: Font.Medium
                            }
                            Label {
                                text: usage?.usageNote || ""
                                width: parent.width
                                font.pixelSize: 12 * root.s
                                color: root.muted
                            }
                        }
                        Label {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.right: parent.right
                            anchors.rightMargin: 8 * root.s
                            text: parent.measured ? parent.usage.remaining + "%" : "—"
                            color: !parent.measured ? root.muted : parent.usage.remaining < 10 ? root.coral : parent.usage.remaining < 25 ? root.amber : root.mint
                            font.weight: Font.DemiBold
                        }
                    }
                }
            }
            Loader {
                active: !!line.modelData.row
                width: parent.width
                sourceComponent: Component {
                    Entry {
                        row: line.modelData.row
                        position: line.index
                        selected: line.focused
                    }
                }
            }
            Loader {
                width: parent.width
                active: !line.modelData.row && !line.modelData.usage
                sourceComponent: Component {
                    Rectangle {
                        id: labelRow
                        readonly property var descriptor: line.modelData
                        readonly property bool group: !!descriptor.heading
                        readonly property bool interactive: !group || !!descriptor.collapsible
                        readonly property bool checked: descriptor.filter ? root.enabledFilter(descriptor.filter[0]) : false
                        height: (group ? 34 : 44) * root.s
                        radius: 9 * root.s
                        color: tap.containsMouse && interactive ? Theme.sheen : "transparent"
                        border.color: line.focused ? Theme.accent : "transparent"
                        Accessible.role: interactive ? Accessible.Button : Accessible.StaticText
                        Accessible.name: label.text
                        Accessible.onPressAction: activate()
                        function activate() {
                            if (descriptor.event)
                                root.follow(descriptor.event);
                            else if (descriptor.filter)
                                root.change(descriptor.filter[0]);
                            else if (descriptor.collapsible) {
                                root.keyboard = false;
                                list.currentIndex = line.index;
                                root.toggleGroup(descriptor);
                            }
                        }
                        Label {
                            id: label
                            anchors.left: parent.left
                            anchors.leftMargin: 8 * root.s
                            anchors.right: extra.left
                            anchors.rightMargin: 4 * root.s
                            anchors.verticalCenter: parent.verticalCenter
                            font.pixelSize: (labelRow.group ? 12 : 13) * root.s
                            font.weight: labelRow.group ? Font.DemiBold : Font.Normal
                            text: labelRow.group ? labelRow.descriptor.heading + "   " + labelRow.descriptor.count : labelRow.descriptor.event?.text || labelRow.descriptor.filter?.[1] || ""
                            color: labelRow.descriptor.group === "important" ? root.amber : labelRow.group ? root.muted : Theme.bright
                        }
                        MouseArea {
                            id: tap
                            enabled: labelRow.interactive
                            hoverEnabled: true
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: labelRow.activate()
                        }
                        Row {
                            id: extra
                            anchors.right: parent.right
                            anchors.rightMargin: 8 * root.s
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 6 * root.s
                            Action {
                                visible: labelRow.descriptor.group === "ready" && root.snapshot.readyCount > 0
                                caption: "В архив · " + (root.snapshot.readyCount || 0)
                                ink: Theme.accent
                                onFire: root.service.session("archive", "ready")
                            }
                            Label {
                                visible: !!labelRow.descriptor.event
                                text: labelRow.descriptor.event?.at || ""
                                color: root.muted
                                font.pixelSize: 12 * root.s
                            }
                            Icon {
                                visible: !!labelRow.descriptor.filter || !!labelRow.descriptor.collapsible
                                text: labelRow.descriptor.filter ? (labelRow.checked ? "check_box" : "check_box_outline_blank") : labelRow.descriptor.folded ? "expand_more" : "expand_less"
                                color: labelRow.checked ? root.mint : root.muted
                            }
                        }
                    }
                }
            }
        }
        Column {
            anchors.centerIn: parent
            width: parent.width - 32 * root.s
            spacing: 12 * root.s
            visible: !root.rows.length
            Icon {
                anchors.horizontalCenter: parent.horizontalCenter
                text: root.history ? "notifications_none" : root.onboarding ? "link" : root.warnings.length ? "cloud_off" : "check_circle"

                font.pixelSize: 31 * root.s
                color: root.warnings.length ? root.amber : root.mint
            }
            Label {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                font.pixelSize: 15 * root.s
                font.weight: Font.DemiBold
                text: root.history ? "Здесь пока тихо" : root.onboarding ? "Подключите сервисы" : root.service?.refreshing ? "Обновляем…" : root.tab === 2 ? "Нет подходящих сессий" : root.warnings.length ? "Данные недоступны" : root.tab === 1 ? "Нет открытых PR" : "Нет задач по этим фильтрам"
            }
            Label {
                visible: root.onboarding || root.history || (root.tab === 2 && !root.subpage)
                width: parent.width
                wrapMode: Text.Wrap
                horizontalAlignment: Text.AlignHCenter
                color: root.muted
                text: root.history ? "Здесь будут готовые результаты агентов и события с включённой историей." : root.onboarding ? "Добавьте Jira, Bitbucket или Jenkins. Агентами можно пользоваться без подключений." : "Проверьте фильтры, в том числе архив и сессии без задачи."
            }
            Action {
                anchors.horizontalCenter: parent.horizontalCenter
                visible: !root.service?.refreshing && (root.history || root.onboarding || !root.warnings.length)
                caption: root.history ? "Назад" : root.onboarding ? "Настроить подключения" : root.warnings.length ? "Обновить" : "Фильтры"
                raised: true
                ink: Theme.bright
                onFire: {
                    if (root.history)
                        root.switchLayer("");
                    else if (root.onboarding)
                        root.setup();
                    else if (root.warnings.length)
                        root.service.refresh();
                    else
                        root.switchLayer("filters");
                }
            }
        }
    }
    component Entry: Rectangle {
        id: entry
        required property var row
        required property int position
        required property bool selected
        readonly property bool isTask: !!row.group
        readonly property bool isPr: !!row.repo
        readonly property bool isAgent: !isTask && !isPr
        readonly property bool showing: root.link(row) === root.expanded
        readonly property var linked: (row.prs || []).map(i => root.prs[i]).filter(Boolean)
        readonly property var workers: (row.workers || []).map(i => root.agents[i]).filter(Boolean)
        readonly property var problem: linked.find(p => p.ci?.failed || p.ci?.state === "failed") || linked.find(p => p.urgent) || linked[0]
        readonly property var build: row.ci || problem?.ci
        readonly property bool failed: !!build?.failed || build?.state === "failed" || row.state === "failed"
        readonly property bool waiting: row.state === "waiting" || workers.some(a => a.state === "waiting")
        readonly property bool blocked: row.group === "blocked" || waiting
        readonly property color tone: failed ? root.coral : blocked || row.attention ? root.amber : row.group === "done" || row.state === "ready" || build?.state === "success" ? root.mint : row.live || row.state === "unread" || row.group === "active" ? root.blue : root.muted
        readonly property string glyph: failed ? "error" : waiting ? "chat_bubble_outline" : blocked ? "block" : row.nested ? "subdirectory_arrow_right" : isAgent ? ({
                unread: "mark_email_unread",
                ready: "task_alt",
                read: "drafts",
                archived: "archive",
                running: "motion_photos_on"
            })[row.state] || "smart_toy" : isPr ? "merge" : ({
                done: "check_circle",
                active: "progress_activity",
                review: "rate_review",
                todo: "circle"
            })[row.group] || "task_alt"
        readonly property string label: {
            if (isPr && row.branch && row.title === row.branch && row.issueLinks?.length === 1)
                return row.issueLinks[0].title || row.title;
            return row.title || row.name || row.id || "Сессия";
        }
        readonly property string idText: isAgent ? (row.keys?.[0] || "") : row.id || ""
        readonly property var sub: row.children || []
        function summary() {
            if (isAgent)
                return [row.name === label || label.startsWith(row.name + " · ") ? "" : row.name, root.options.showAgentState === false || row.state === "unknown" ? "" : root.state(row), row.activity || row.project, row.updated ? root.service.timeOf(row.updated) : ""].filter(Boolean).join("  ·  ");
            const parts = [];
            const pr = isPr ? row : problem;
            if (failed)
                parts.push("Сборка упала");
            if (waiting)
                parts.push("Агент ждёт ответа");
            if (row.group === "blocked" && !waiting)
                parts.push("Заблокирована");
            if (pr?.tasks) {
                const n = pr.tasks, suffix = n % 100 >= 11 && n % 100 <= 14 ? "ий" : n % 10 === 1 ? "ие" : n % 10 >= 2 && n % 10 <= 4 ? "ия" : "ий";
                parts.push(n + " замечан" + suffix + (!isPr ? " в PR " + pr.id : ""));
            }
            if (pr && !pr.tasks && !isPr)
                parts.push("PR " + pr.id);
            if (pr && !failed && build)
                parts.push(({
                        running: "Идёт сборка",
                        success: "Сборка прошла",
                        cancelled: "Сборка отменена"
                    })[build.state] || build.status);
            if (pr)
                parts.push(pr.status);
            if (isPr) {
                const goal = row.approvalGoal ?? row.reviewers;
                if (goal)
                    parts.push(row.approved > goal ? "Голосов " + row.approved + " · нужно " + goal : "Одобрили " + row.approved + "/" + goal);
                if (!showing)
                    parts.push(row.repo);
            }
            const result = workers.find(a => !a.live && a.urgent);
            if (result && !failed)
                parts.push(root.state(result));
            const live = workers.find(a => a.live && a.state !== "waiting");
            if (live)
                parts.push(live.name + " работает");
            if (sub.length && row.merged && !showing)
                parts.push("Подзадач · " + sub.length);
            if (!parts.length)
                parts.push(({
                        active: "В разработке",
                        todo: "К выполнению",
                        review: "На ревью",
                        done: "Завершено"
                    })[row.group] || row.status);
            return parts.filter(Boolean).join("  ·  ");
        }
        function details() {
            if (isAgent)
                return [row.activity ? row.project : "", row.branch, row.parentTitle ? "Вложено в " + row.parentTitle : row.orchestrator ? "Через " + row.orchestrator + (row.route ? " · " + row.route : "") : "", row.nickname, row.model, row.effort, row.phase, row.backend, row.inferred ? "Связано по ветке" : "", row.steps ? "Шагов " + row.steps : "", row.tokens ? "Токенов " + row.tokens : "", row.size ? "Контекст " + (row.used || 0) + " / " + row.size : "", row.elapsed ? Math.floor(row.elapsed) + " с" : "", !row.open ? "Ссылка на чат недоступна" : ""].filter(Boolean).join(" · ");
            if (isPr)
                return [row.repo + " · Комментариев " + (row.comments || 0), row.approvalGoal && row.approvalGoal !== row.reviewers ? "Ревьюеров " + row.reviewers + " · Нужно одобрений " + row.approvalGoal : "", row.branch && row.target ? row.branch + " → " + row.target : "", !build ? "Нет данных о сборке" : ""].filter(Boolean).join("\n");
            const generic = ["blocked", "заблокирована", "заблокировано", "на ревью", "in review", "review", "в разработке", "in progress", "done", "завершено"];
            return generic.includes((row.status || "").toLowerCase()) ? "" : row.status || "";
        }
        height: header.height + childrenList.height + more.height
        color: showing ? Theme.sheen : hover.hovered ? Theme.sheen : "transparent"
        radius: 10 * root.s
        border.color: selected ? Theme.accent : "transparent"
        Behavior on color {
            enabled: root.motion
            ColorAnimation {
                duration: 115
            }
        }
        HoverHandler {
            id: hover
        }
        Item {
            id: header
            width: parent.width
            height: Math.max((root.compact ? 46 : 56) * root.s, labels.implicitHeight + (root.compact ? 8 : 14) * root.s)

            Accessible.role: Accessible.Button
            Accessible.name: entry.label + " " + secondary.text
            Accessible.onPressAction: root.reveal(entry.row)
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                cursorShape: Qt.PointingHandCursor
                onClicked: mouse => {
                    root.keyboard = false;
                    list.currentIndex = entry.position;
                    root.forceActiveFocus();
                    if (mouse.button === Qt.RightButton)
                        root.context(entry.row, mapToItem(root, 0, mouse.y).y);
                    else
                        root.reveal(entry.row);
                }
            }
            Icon {
                x: 8 * root.s
                y: root.compact ? 5 * root.s : 8 * root.s
                color: entry.tone
                font.pixelSize: 18 * root.s
                text: entry.glyph
            }
            Column {
                id: labels
                x: 36 * root.s
                anchors.verticalCenter: parent.verticalCenter
                width: Math.max(1, parent.width - x - 38 * root.s)
                spacing: root.compact ? 1 * root.s : 4 * root.s
                Item {
                    width: parent.width
                    height: Math.max(title.implicitHeight, code.implicitHeight)
                    Label {
                        id: title
                        anchors.left: parent.left
                        anchors.right: code.left
                        anchors.rightMargin: 6 * root.s
                        text: entry.label
                        font.weight: Font.Medium
                        font.pixelSize: (root.compact ? 13 : 14) * root.s
                        wrapMode: Text.Wrap
                        maximumLineCount: entry.showing ? 2147483647 : root.compact ? 1 : 2
                    }
                    Label {
                        id: code
                        anchors.right: parent.right
                        anchors.baseline: title.baseline
                        width: Math.min(implicitWidth, parent.width * .32)
                        text: entry.idText
                        font.pixelSize: 11.5 * root.s
                        color: root.muted
                    }
                }
                Label {
                    id: secondary
                    visible: !!text
                    text: entry.summary()
                    width: parent.width
                    color: entry.failed || entry.blocked ? entry.tone : root.muted
                    font.pixelSize: 12 * root.s
                    wrapMode: entry.showing ? Text.Wrap : Text.NoWrap
                }
            }
            Action {
                anchors.verticalCenter: parent.verticalCenter
                anchors.right: parent.right
                hint: entry.showing ? "Свернуть" : "Подробности"
                glyph: entry.showing ? "expand_less" : "expand_more"
                onFire: {
                    list.currentIndex = entry.position;
                    root.reveal(entry.row);
                }
            }
        }
        Column {
            id: childrenList
            x: 36 * root.s
            y: header.height
            width: parent.width - x - 8 * root.s
            Repeater {
                model: entry.row.merged && !entry.showing ? [] : entry.sub
                delegate: Column {
                    id: child
                    required property var modelData
                    readonly property bool unfolded: !!modelData.url && root.expandedChild === modelData.url
                    width: parent.width
                    Detail {
                        text: "↳  " + child.modelData.id + "   " + (child.modelData.title === entry.row.title ? "Подзадача" : child.modelData.title)
                        iconName: child.unfolded ? "expand_less" : "expand_more"
                        onFire: {
                            ensureTimer.stop();
                            list.currentIndex = entry.position;
                            root.expandedChild = child.unfolded ? "" : child.modelData.url;
                            if (child.unfolded) {
                                childTimer.target = child;
                                childTimer.restart();
                            }
                        }
                    }
                    Column {
                        visible: child.unfolded
                        x: 16 * root.s
                        width: parent.width - x
                        bottomPadding: 6 * root.s
                        Label {
                            width: parent.width
                            text: [child.modelData.title, child.modelData.status].filter(Boolean).join("  ·  ")
                            wrapMode: Text.Wrap
                            font.pixelSize: 12 * root.s
                            color: root.muted
                        }
                        Detail {
                            text: "Открыть " + child.modelData.id + " в Jira"
                            onFire: root.open(child.modelData.url)
                        }
                        Repeater {
                            model: child.unfolded ? entry.linked.filter(p => p.keys?.includes(child.modelData.id)) : []
                            delegate: Detail {
                                required property var modelData
                                text: "PR " + modelData.id + " · " + modelData.status
                                onFire: root.open(modelData.url)
                            }
                        }
                    }
                }
            }
        }
        Column {
            id: more
            x: 36 * root.s
            y: header.height + childrenList.height
            width: parent.width - x - 8 * root.s
            height: entry.showing ? implicitHeight : 0
            clip: true
            enabled: entry.showing
            bottomPadding: 8 * root.s
            Behavior on height {
                enabled: root.motion
                NumberAnimation {
                    duration: 145
                    easing.type: Easing.OutCubic
                }
            }
            Label {
                text: entry.details()
                visible: !!text
                width: parent.width
                wrapMode: Text.Wrap
                color: root.muted
                font.pixelSize: 12 * root.s
                bottomPadding: 6 * root.s
            }
            Repeater {
                model: entry.linked.concat(entry.row.issueLinks || [])
                delegate: Detail {
                    required property var modelData
                    text: modelData.repo ? "PR " + modelData.id + "  ·  " + modelData.status + "  ·  " + modelData.repo : [modelData.id, modelData.title].filter(Boolean).join("  ·  ")
                    onFire: root.open(modelData.url)
                }
            }
            Repeater {
                model: entry.workers
                delegate: Detail {
                    required property var modelData
                    text: (modelData.title || modelData.name) + "  ·  " + root.state(modelData)
                    onFire: modelData.open ? root.openItem(modelData) : root.choose(2)
                }
            }
            Detail {
                visible: !!entry.build?.url
                text: "Jenkins  ·  " + (entry.build?.status || "")
                onFire: root.open(entry.build.url)
            }
            Detail {
                visible: !!entry.row.url || !!entry.row.open
                text: entry.isAgent ? entry.row.open || "" : entry.isPr ? "Открыть PR в Bitbucket" : "Открыть задачу в Jira"
                onFire: root.openItem(entry.row)
            }
            Row {
                visible: entry.isAgent && !entry.row.live && entry.row.client !== "process"
                spacing: 8 * root.s
                Action {
                    visible: entry.row.state !== "archived"
                    caption: entry.row.state === "read" ? "Не прочитано" : "Прочитано"
                    raised: true
                    onFire: root.service.session(entry.row.state === "read" ? "unread" : "read", entry.row.identity)
                }
                Action {
                    caption: entry.row.state === "archived" ? "Вернуть" : "В архив"
                    raised: true
                    onFire: root.service.session(entry.row.state === "archived" ? "restore" : "archived", entry.row.identity)
                }
            }
        }
    }
    component Detail: Item {
        id: detail
        property string text
        property string iconName: "north_east"
        signal fire
        width: parent.width
        height: Math.max(30 * root.s, detailTitle.implicitHeight + 8 * root.s)
        activeFocusOnTab: visible && enabled
        Accessible.name: text
        Accessible.role: Accessible.Link
        Accessible.onPressAction: fire()
        Keys.onReturnPressed: fire()
        Keys.onEnterPressed: fire()
        Label {
            id: detailTitle
            width: parent.width - 28 * root.s
            height: parent.height
            text: detail.text
            wrapMode: Text.Wrap
            maximumLineCount: root.compact ? 1 : 2
            font.pixelSize: 12 * root.s
            color: Theme.accent
            font.underline: clickLink.containsMouse || detail.activeFocus
        }
        Icon {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: detail.iconName
            font.pixelSize: 15 * root.s
            color: root.muted
        }
        MouseArea {
            id: clickLink
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            hoverEnabled: true
            onClicked: detail.fire()
        }
    }
    Item {
        id: foot
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: root.pad
        anchors.rightMargin: root.pad
        height: 44 * root.s
        Rectangle {
            width: parent.width
            height: 1
            color: Theme.hair
        }
        Row {
            visible: !feedback.visible
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            Repeater {
                model: [["Jira", root.jira.url], ["Bitbucket", root.bb.url], ["Jenkins", root.ci.url]]
                delegate: Action {
                    required property var modelData
                    visible: !!modelData[1]
                    caption: modelData[0]
                    onFire: root.open(modelData[1])
                }
            }
        }
        Action {
            visible: !feedback.visible
            anchors.verticalCenter: parent.verticalCenter
            anchors.right: parent.right
            glyph: "refresh"
            hint: "Обновить"
            caption: {
                const times = [root.jira.synced, root.bb.synced, root.ci.synced].filter(Boolean);
                if (root.service?.refreshing)
                    return "Обновление";
                return times.length ? root.service.timeOf(Math.min(...times)) : "Обновить";
            }
            onFire: root.service?.refresh()
        }
        Item {
            id: feedback
            anchors.fill: parent
            visible: !!message.text
            Label {
                id: message
                anchors.left: parent.left
                anchors.right: undo.left
                anchors.verticalCenter: parent.verticalCenter
                text: root.service?.feedback || root.service?.launchError || root.service?.notice?.text || ""
                font.pixelSize: 12 * root.s
            }
            MouseArea {
                anchors.fill: message
                cursorShape: Qt.PointingHandCursor
                enabled: !!root.service?.notice && !root.service.feedback && !root.service.launchError
                onClicked: root.follow(root.service.notice)
            }
            Action {
                id: undo
                visible: !!root.service?.archivedCount
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                caption: "Отменить"
                raised: true
                ink: Theme.accent
                onFire: {
                    root.service.session("undo", "archive");
                    root.service.flash("");
                }
            }
        }
    }
    MouseArea {
        anchors.fill: parent
        visible: !!root.menuItem
        acceptedButtons: Qt.AllButtons
        onClicked: root.menuItem = null
        Rectangle {
            anchors.fill: parent
            color: "#30000000"
        }
        Rectangle {
            id: menu
            anchors.right: parent.right
            anchors.rightMargin: root.pad
            y: root.menuY
            width: Math.min(root.width - 2 * root.pad, 272 * root.s)
            height: choices.implicitHeight + 12 * root.s
            radius: 12 * root.s
            color: Theme.tileBg
            border.color: Theme.hair
            Column {
                id: choices
                x: 6 * root.s
                y: x
                width: parent.width - 2 * x
                Action {
                    id: firstMenuAction
                    menuOption: true
                    glyph: "open_in_new"
                    ink: Theme.bright
                    width: parent.width
                    caption: root.menuItem?.open || (root.menuItem?.repo ? "Открыть PR" : "Открыть в Jira")
                    visible: !!(root.menuItem?.url || root.menuItem?.open)
                    onFire: {
                        const item = root.menuItem;
                        root.menuItem = null;
                        root.openItem(item);
                    }
                }
                Action {
                    id: detailsMenuAction
                    width: parent.width
                    menuOption: true
                    glyph: "subject"
                    ink: Theme.bright
                    caption: root.menuItem && root.expanded === root.link(root.menuItem) ? "Свернуть" : "Подробности"
                    onFire: {
                        root.reveal(root.menuItem);
                        root.menuItem = null;
                    }
                }
                Action {
                    width: parent.width
                    visible: !!root.menuItem?.ci?.url
                    menuOption: true
                    glyph: "build"
                    ink: Theme.bright
                    caption: "Открыть сборку"
                    onFire: {
                        const url = root.menuItem.ci.url;
                        root.menuItem = null;
                        root.open(url);
                    }
                }
                Action {
                    width: parent.width
                    visible: !!root.menuItem?.identity && !root.menuItem.live && root.menuItem.client !== "process"
                    menuOption: true
                    glyph: root.menuItem?.state === "archived" ? "unarchive" : "archive"
                    ink: Theme.bright
                    caption: root.menuItem?.state === "archived" ? "Вернуть из архива" : "В архив"
                    onFire: {
                        root.service.session(root.menuItem.state === "archived" ? "restore" : "archived", root.menuItem.identity);
                        root.menuItem = null;
                    }
                }
            }
        }
    }
}
