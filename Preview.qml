//@ pragma UseQApplication
pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Window
import Quickshell
import Ryoku.PluginKit.Singletons
import "ryoku-sprint/content" as Content
import "ryoku-sprint/service" as Service

ShellRoot {
    id: demo
    readonly property string out: Quickshell.env("SPRINT_PREVIEW")
    readonly property string liveDir: Quickshell.env("SPRINT_LIVE")
    QtObject {
        id: api
        readonly property var mainInstance: data
        readonly property var pluginSettings: ({})
        readonly property string pluginDir: demo.liveDir
        function closePanel() {}
        function togglePanel() {}
    }
    Service.Main {
        id: data
        pluginApi: api
        Component.onCompleted: {
            if (demo.liveDir) return;
            function issue(id, title, group, status) {
                return {id: "TASK-" + id, title, group, status, url:"https://example.org/" + id};
            }
            const now = Math.floor(Date.now()/1000);
            const sample = { configured:true, done:4, remaining:6, live:1, sessionCount:2,
                jira: {synced:now, names:["Mobile · Sprint 42"], url:"https://example.org/", rows:[
                    issue(3308, "Добавить быстрый поиск по проектам", "active", "Development"),
                    issue(3314, "Сохранять позицию прокрутки", "active", "Development"),
                    issue(3322, "Настроить сборку для тестирования", "blocked", "Blocked"),
                    issue(3317, "Тёмная тема для календаря", "review", "Review"),
                    issue(3336, "Уведомления о встречах", "review", "Review"),
                    issue(3328, "Обновить экран настроек", "todo", "Backlog"),
                    issue(3302, "Прототип поиска", "done", "Done"),
                    issue(3303, "Новый экран профиля", "done", "Done"),
                    issue(3304, "Фильтры", "done", "Done"),
                    issue(3310, "Восстановление сессии", "done", "Done")
                ]},
                bitbucket: {synced:now, url:"https://example.org/", rows:[
                    {id:"#124",title:"Уведомления о встречах",keys:["TASK-3336"],repo:"calendar",status:"Нужны правки",
                    branch:"feature/TASK-3336-reminders",target:"main",tasks:3,comments:4,approved:1,reviewers:2,attention:true,url:"https://example.org/pr124"},
                    {id:"#128",title:"Тёмная тема для календаря",keys:["TASK-3317"],repo:"mobile",status:"Одобрен",
                    branch:"feature/TASK-3317-dark",target:"main",tasks:0,comments:1,approved:2,reviewers:2,url:"https://example.org/pr128"}
                ]}
            };
            sample.feed = {offline:[],rows:[
                {identity:"a",name:"Codex",keys:["TASK-3308"],title:"Проверка поиска",state:"running",open:"Открыть чат",live:true,branch:"feature/TASK-3308-search",project:"mobile"},
                {identity:"b",name:"Hermes",provider:"hermes",orchestrator:"Agent Routes",keys:["TASK-3322"],title:"Проверить сборку",state:"waiting",nested:true,client:"routes",live:true,branch:"build/TASK-3322",project:"mobile"},
                {identity:"c",name:"Codex",keys:["TASK-3336"],title:"Анализ падения при входе",state:"unread",live:false,branch:"feature/TASK-3336-reminders",project:"calendar"}
            ]};
            sample.jira.rows[0].workers = [0];
            sample.jira.rows[0].children = [{id:"TASK-3331", title:"Поиск по названию", status:"В работе", url:"https://example.org/3331"}];
            sample.attention=1;
            sample.needsAttention=2;
            sample.readyCount=0;
            sample.jira.rows[2].urgent=true;
            sample.jira.rows[4].urgent=true;
            sample.bitbucket.rows[0].urgent=true;
            sample.bitbucket.rows[0].issueLinks=[sample.jira.rows[4]];
            sample.jira.rows[2].workers = [1];
            sample.jira.rows[3].prs = [1];
            sample.jira.rows[4].prs = [0];
            sample.bitbucket.rows[0].issues = [4];
            sample.bitbucket.rows[0].ci = {url:"https://example.org/job/demo/1", status:"Ошибка",state:"failed", failed:true};
            sample.bitbucket.rows[1].issues = [3];
            sample.bitbucket.rows[1].ci={status:"Успешно",state:"success"};
            sample.jenkins = {synced:now, url:"https://example.org/ci"};
            snapshot = sample;
        }
    }
    Window {
        visible: true
        width: surface.width
        height: surface.height
        color: Theme.cardBot
        Rectangle {
            id: surface
            color: Theme.cardBot
            width: panel.width+40
            height: panel.height + 80
            Rectangle {
                x: 8; y: 8
                width: parent.width - 16
                height: 34
                color: Theme.cardTop
                Content.Widget { id: meter; anchors.centerIn: parent; pluginApi: api; active: true }
            }
            Rectangle {
                x: 8; y: 50
                color: Theme.cardTop
                width: parent.width - 16
                height: panel.height + 22
                Content.Panel { id: panel; x:12; y:11; pluginApi:api; active:true; s:Number(Quickshell.env("SPRINT_SCALE"))||1; widthBudget: Math.min(560,432*s) }
            }
        }
        Timer {
            property int step: 0
            property real steadyWidth: 0
            interval: 450; running: Quickshell.env("SPRINT_INTERACTIVE")!== "1"; repeat: true
            onTriggered: {
                if (demo.liveDir && (!data.snapshot.jira || data.refreshing)) return;
                console.log("Sprint view", step, panel.width, panel.height, data.remaining, data.pulls.length, data.agents.length, data.feed.offline.length);
                if (demo.liveDir) {
                    if (step === 2) Qt.quit();
                    else panel.tab = ++step;
                    return;
                }
                stop();
                surface.grabToImage(result => {
                    if (!result.saveToFile(demo.out + "/" + step + ".png")) console.error("Save failed");
                    if (step === 0) { steadyWidth=meter.width; panel.choose(1); }
                    if (step === 1) panel.expanded = data.pulls[0].url;
                    if (step === 2) { panel.choose(2); panel.expanded = "c"; }
                    if (step === 3) {
                        panel.choose(1);
                        if(panel.expanded!==data.pulls[0].url) console.error("Lost PR selection");
                        panel.choose(0); panel.expanded = data.issues[0].url;
                    }
                    if (step === 4) {
                        const ready = {identity:"d", name:"Antigravity", title:"Проверка календаря", state:"ready", live:false, open:"Открыть чат"};
                        data.snapshot = Object.assign({}, data.snapshot, {readyCount:1,
                            feed:{offline:[], rows:data.agents.concat([ready])}});
                        data.announce([{tab:1,kind:"notifyBuildFailure",target:data.pulls[0].url,
                            text:"Сборка упала · calendar #124",bar:true,desktop:false,history:true}]);
                        panel.switchLayer("history");
                    }
                    if (step === 5){
                        if (!panel.rows.some(x => x.row?.identity === "d") ||
                            !panel.rows.some(x => x.event && panel.rowKey(x) === "event:1"))
                            console.error("Lost pending results or event identity");
                        if(Math.abs(meter.width-steadyWidth)>.5 || data.history.length!==1)console.error("Notice layout changed");
                        data.notices=[]; data.history=[]; panel.switchLayer("filters");
                        meter.widthBudget=168;
                        data.snapshot = Object.assign({}, data.snapshot, {options:{barStyle:"detail"}, barIssues:102, barPrs:29, barAgents:11});
                    }
                    if (step === 6) {
                        if(meter.withNames || meter.width > 168) console.error("Notice display overflow");
                        meter.widthBudget=220;
                        panel.switchLayer("");
                        data.snapshot = { configured:true, jira: { error:"Нет связи" }, bitbucket: { error:"Нет связи" } };
                    }
                    if (step === 7) { data.snapshot = {}; }
                    if (step++ === 8) Qt.quit();
                    else start();
                });
            }
        }
    }
}
