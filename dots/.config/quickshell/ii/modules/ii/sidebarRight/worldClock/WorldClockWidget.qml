pragma ComponentBehavior: Bound
import qs.services
import qs.modules.common
import qs.modules.common.functions
import qs.modules.common.widgets
import qs.modules.ii.sidebarRight.todo
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

/**
 * Shows the time in a list of time zones at one moment: now, or one set by hand (the edit
 * toggle on the Local row). While editing, every row's date and time can be changed and the
 * others follow it. GNU date does the time zone math with the system tz
 * database, so daylight saving changes come from the tzdata package.
 *
 * Saved entries are {zone, name, id}. Cities that aren't a zone's own name (Milan is in
 * Europe/Rome) are looked up online with Open-Meteo's geocoding API while adding, and
 * their GeoNames id is saved with the zone, so the clock itself needs no network.
 * Once per boot (and from the refresh button) each id's zone is fetched again and
 * updated if it changed. Entries without an id, and plain zone strings, are zones already.
 */
Item {
    id: root
    readonly property var entries: Array.from(Config.options.sidebar.worldClock.zones)
        .map(e => typeof e === "string" ? { zone: e, name: cityName(e) } : e)
    readonly property var zones: [...new Set(entries.map(e => e.zone))]
    property var results: ({}) // zone ("" = local) -> {offset, time, date, abbrev, isoDate, hour, minute}
    property bool refreshPending: false

    property bool manual: false
    property var manualTime: ({ zone: "", isoDate: "", hour: 0, minute: 0 }) // In the zone of the row edited last
    property bool pickerOpen: false

    property bool checkFailed: false

    property int replaceIndex: -1 // Entry the next picked city replaces, -1 = add a new one
    property int dragFrom: -1 // Entry being dragged
    property real dragDy: 0
    property bool dropping: false // Rows jump to their new places without animating back
    readonly property real rowStep: 52 + 4 // Row height + list spacing
    readonly property int dragTo: dragFrom < 0 ? -1 : Math.max(0, Math.min(entries.length - 1, dragFrom + Math.round(dragDy / rowStep)))

    property list<string> allZones: []
    property var onlineResults: []
    property string lookupQuery: ""
    property bool lookupPending: false
    readonly property bool adding: addField.text.length > 0
    readonly property string query: addField.text.trim().toLowerCase().replace(/ /g, "_")
    readonly property var suggestions: !adding ? [] : onlineResults
        .concat(allZones.filter(z => z.toLowerCase().includes(query)).map(z => ({ zone: z, name: cityName(z), detail: "" })))
        .filter(s => !entries.some(e => e.zone === s.zone && e.name === s.name))
        .map(s => Object.assign({ key: `${s.zone}|${s.name}|${s.detail}` }, s))
        .slice(0, 50)

    readonly property int minute: Math.floor(DateTime.clock.date.getTime() / 60000)
    readonly property string timeFormat: /a/i.test(Config.options.time.format) ? "%-I:%M %p" : "%H:%M"

    onMinuteChanged: if (!manual) refresh()
    onZonesChanged: refresh()
    onTimeFormatChanged: refresh()
    onManualTimeChanged: refresh()
    onManualChanged: {
        if (manual) { // Start from the current local time
            const now = new Date();
            manualTime = {
                zone: "",
                isoDate: `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}`,
                hour: now.getHours(),
                minute: now.getMinutes()
            };
        } else {
            refresh();
        }
    }
    Component.onCompleted: {
        refresh();
        zoneListProc.running = true;
        bootCheckDelay.start();
    }

    function pad(n) {
        return n.toString().padStart(2, "0");
    }

    function cityName(zone) {
        return zone.split("/").pop().replace(/_/g, " ");
    }

    // Date and time shown in a zone's row. The row edited last has them before date has run
    function shownTime(zone) {
        if (manual && manualTime.zone === zone) return manualTime;
        const { isoDate, hour, minute } = results[zone] ?? { isoDate: "", hour: 0, minute: 0 };
        return { zone, isoDate, hour, minute };
    }

    function edit(zone, change) { // change: any of {isoDate, hour, minute}
        if (manual && results[zone]) manualTime = Object.assign({}, shownTime(zone), change);
    }

    function refresh() {
        if (dateProc.running) {
            refreshPending = true;
            return;
        }
        dateProc.command = ["bash", "-c", `
            t=$(env \${3:+"TZ=$3"} date -d "$1" +%s) || exit 1
            fmt="%z|$2|%a %d %b|%Z|%F|%H|%M"
            shift 3
            echo "|$(date -d @$t "+$fmt")"
            for z; do echo "$z|$(TZ=$z date -d @$t "+$fmt")"; done
        `, "_", manual ? `${manualTime.isoDate} ${pad(manualTime.hour)}:${pad(manualTime.minute)}` : "now", timeFormat,
            manual ? manualTime.zone : ""].concat(zones);
        dateProc.running = true;
    }

    function offsetMinutes(z) { // "+0530" -> 330
        const sign = z[0] === "-" ? -1 : 1;
        return sign * (parseInt(z.slice(1, 3)) * 60 + parseInt(z.slice(3, 5)));
    }

    function diffText(zone) {
        const r = results[zone], local = results[""];
        if (!r || !local) return "";
        const d = offsetMinutes(r.offset) - offsetMinutes(local.offset);
        if (d === 0) return Translation.tr("same time");
        const h = Math.trunc(Math.abs(d) / 60), m = Math.abs(d) % 60;
        return `${d > 0 ? "+" : "−"}${h}h${m ? pad(m) : ""}`;
    }

    function addEntry(s) {
        if (!s) return;
        const entry = s.id ? { zone: s.zone, name: s.name, id: s.id } : { zone: s.zone, name: s.name };
        const list = Array.from(Config.options.sidebar.worldClock.zones);
        if (replaceIndex >= 0) list[replaceIndex] = entry;
        else list.push(entry);
        Config.options.sidebar.worldClock.zones = list;
        replaceIndex = -1;
        addField.text = "";
    }

    function startReplace(index) {
        replaceIndex = index;
        addField.forceActiveFocus();
    }

    function moveEntry(from, to) {
        const list = Array.from(Config.options.sidebar.worldClock.zones);
        list.splice(to, 0, list.splice(from, 1)[0]);
        replaceIndex = -1;
        Config.options.sidebar.worldClock.zones = list;
    }

    function endDrag() {
        if (dragFrom < 0) return;
        const from = dragFrom, to = dragTo;
        dropping = true;
        if (to !== from) moveEntry(from, to);
        dragFrom = -1;
        dragDy = 0;
        Qt.callLater(() => dropping = false);
    }

    // force = false: skipped if this boot already had a successful check
    function checkZones(force) {
        if (checkProc.running) return;
        const ids = entries.filter(e => e.id).map(e => String(e.id));
        checkProc.command = ["bash", "-c", `
            marker="$1"; force="$2"; shift 2
            b=$(cat /proc/sys/kernel/random/boot_id)
            [ "$force" = 1 ] || [ "$(cat "$marker" 2>/dev/null)" != "$b" ] || exit 0
            ok=1
            for id; do
                curl -sf --max-time 10 "https://geocoding-api.open-meteo.com/v1/get?id=$id" || ok=0
                echo
            done
            [ $ok = 1 ] && echo "$b" > "$marker"
            [ $ok = 1 ]
        `, "_", FileUtils.trimFileProtocol(`${Directories.state}/user/world-clock-boot`), force ? "1" : "0"].concat(ids);
        checkProc.running = true;
        refresh();
    }

    function removeEntry(index) {
        replaceIndex = -1;
        Config.options.sidebar.worldClock.zones = Array.from(Config.options.sidebar.worldClock.zones).filter((_, i) => i !== index);
    }

    function lookup() {
        if (lookupProc.running) {
            lookupPending = true;
            return;
        }
        lookupQuery = addField.text.trim();
        if (lookupQuery.length < 2) {
            onlineResults = [];
            return;
        }
        lookupProc.command = ["curl", "-s", "--max-time", "5", "-G", "https://geocoding-api.open-meteo.com/v1/search",
            "--data-urlencode", `name=${lookupQuery}`, "-d", "count=10", "-d", "language=en", "-d", "format=json"];
        lookupProc.running = true;
    }

    Process {
        id: dateProc
        stdout: StdioCollector {
            onStreamFinished: {
                const res = {};
                for (const line of text.trim().split("\n").filter(l => l.length > 0)) {
                    const [zone, offset, time, date, abbrev, isoDate, hour, minute] = line.split("|");
                    res[zone] = { offset, time, date, abbrev, isoDate, hour: parseInt(hour), minute: parseInt(minute) };
                }
                if (res[""]) root.results = res;
            }
        }
        onExited: if (root.refreshPending) {
            root.refreshPending = false;
            root.refresh();
        }
    }

    Timer {
        id: lookupDebounce
        interval: 400
        onTriggered: root.lookup()
    }

    Process {
        id: lookupProc
        stdout: StdioCollector {
            onStreamFinished: {
                if (root.lookupQuery !== addField.text.trim()) return; // Superseded, the pending lookup follows
                let found = [];
                try {
                    found = JSON.parse(text).results ?? [];
                } catch (e) {} // Offline or bad reply: zone name matches still work
                root.onlineResults = found.filter(r => r.timezone).map(r => ({
                    id: r.id,
                    zone: r.timezone,
                    name: r.name,
                    detail: [r.admin1, r.country].filter(x => x).join(", ")
                }));
            }
        }
        onExited: if (root.lookupPending) {
            root.lookupPending = false;
            root.lookup();
        }
    }

    Timer { // Gives the network time to come up when the shell starts at boot
        id: bootCheckDelay
        interval: 15000
        onTriggered: root.checkZones(false)
    }

    Process {
        id: checkProc
        stdout: StdioCollector {
            onStreamFinished: {
                const fresh = {};
                for (const line of text.split("\n")) {
                    try {
                        const r = JSON.parse(line);
                        if (r.id && r.timezone) fresh[r.id] = r.timezone;
                    } catch (e) {} // Blank line or a failed request
                }
                const list = Array.from(Config.options.sidebar.worldClock.zones);
                const updated = list.map(e => e.id && fresh[e.id] && fresh[e.id] !== e.zone ? Object.assign({}, e, { zone: fresh[e.id] }) : e);
                if (updated.some((e, i) => e !== list[i])) Config.options.sidebar.worldClock.zones = updated;
            }
        }
        onExited: exitCode => root.checkFailed = exitCode !== 0
    }

    Process {
        id: zoneListProc
        command: ["timedatectl", "list-timezones"]
        stdout: StdioCollector {
            onStreamFinished: root.allZones = text.trim().split("\n")
        }
    }

    MouseArea { // Clicking outside the time fields finishes editing
        anchors.fill: parent
        onPressed: root.forceActiveFocus()
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.topMargin: 10
        anchors.rightMargin: 10
        spacing: 8

        StyledListView {
            id: list
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 4
            model: ScriptModel {
                objectProp: "key"
                values: root.adding ? root.suggestions
                    : [{ zone: "", name: Translation.tr("Local"), key: "" }].concat(root.entries.map((e, i) => Object.assign({ key: `${e.zone}|${e.name}`, index: i }, e)))
            }
            delegate: RippleButton {
                id: row
                required property var modelData
                readonly property string zone: modelData.zone
                readonly property bool isLocal: !root.adding && zone === ""
                readonly property bool editing: isLocal && root.manual
                readonly property bool timeEditable: !root.adding && root.manual
                // In 24h format the time is always shown in the fields, so starting to edit only adds the frames
                readonly property bool fieldTime: timeEditable || (!root.adding && root.timeFormat === "%H:%M")
                readonly property var shownTime: root.shownTime(zone)
                readonly property var info: root.results[zone]
                readonly property color textColor: isLocal ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colOnLayer1
                readonly property color subtextColor: isLocal ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colSubtext
                readonly property int entryIndex: !root.adding && modelData.index !== undefined ? modelData.index : -1
                readonly property bool isCity: entryIndex >= 0
                // The dragged row follows the pointer, the rows it passes slide over by one place
                readonly property real dragOffset: !isCity || root.dragFrom < 0 ? 0
                    : entryIndex === root.dragFrom ? root.dragDy
                    : root.dragFrom < entryIndex && entryIndex <= root.dragTo ? -root.rowStep
                    : root.dragTo <= entryIndex && entryIndex < root.dragFrom ? root.rowStep : 0
                z: entryIndex === root.dragFrom ? 1 : 0
                transform: Translate {
                    y: row.dragOffset
                    Behavior on y {
                        enabled: !root.dropping && row.entryIndex !== root.dragFrom
                        NumberAnimation {
                            duration: Appearance.animation.elementMoveFast.duration
                            easing.type: Appearance.animation.elementMoveFast.type
                            easing.bezierCurve: Appearance.animation.elementMoveFast.bezierCurve
                        }
                    }
                }
                width: ListView.view.width
                implicitHeight: 52
                buttonRadius: Appearance.rounding.small
                colBackground: isLocal ? Appearance.colors.colPrimaryContainer : Appearance.colors.colLayer2
                colBackgroundHover: root.adding ? Appearance.colors.colLayer2Hover : colBackground
                rippleEnabled: root.adding
                pointingHandCursor: root.adding
                onClicked: if (root.adding) root.addEntry(modelData)
                altAction: () => { // Right click anywhere on a city row
                    if (row.isCity) root.startReplace(row.entryIndex);
                }

                Rectangle { // Marks the row a picked city will replace
                    anchors.fill: parent
                    visible: row.isCity && root.replaceIndex === row.entryIndex
                    radius: row.buttonRadius
                    color: "transparent"
                    border.width: 2
                    border.color: Appearance.colors.colPrimary
                }

                leftPadding: 12
                rightPadding: 6
                contentItem: RowLayout {
                    spacing: 8
                    Item { // Name and date. On city rows: drag to reorder, double click (or right click the row) to replace the city
                        Layout.fillWidth: true
                        implicitHeight: nameColumn.implicitHeight
                        ColumnLayout {
                            id: nameColumn
                            z: 1 // Above the drag area, so the date button gets its clicks
                            anchors.fill: parent
                            spacing: 0
                            StyledText {
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                font.pixelSize: Appearance.font.pixelSize.normal
                                color: row.textColor
                                text: row.modelData.name
                            }
                            RowLayout {
                                spacing: 6
                                RippleButton { // Date, opens the picker; as tall as the subtitle, so the row doesn't shift
                                    visible: row.timeEditable
                                    implicitHeight: subtitle.implicitHeight
                                    topPadding: 0
                                    bottomPadding: 0
                                    leftPadding: 4
                                    rightPadding: 6
                                    buttonRadius: Appearance.rounding.full
                                    colBackground: Appearance.colors.colSecondaryContainer
                                    colBackgroundHover: Appearance.colors.colSecondaryContainerHover
                                    onClicked: {
                                        datePicker.zone = row.zone;
                                        datePicker.value = row.shownTime.isoDate;
                                        datePicker.showMonthOf(row.shownTime.isoDate);
                                        root.pickerOpen = true;
                                    }
                                    contentItem: RowLayout {
                                        spacing: 4
                                        MaterialSymbol {
                                            text: "calendar_month"
                                            iconSize: Appearance.font.pixelSize.smaller
                                            color: Appearance.colors.colOnSecondaryContainer
                                        }
                                        StyledText {
                                            font.pixelSize: Appearance.font.pixelSize.smaller
                                            color: Appearance.colors.colOnSecondaryContainer
                                            text: row.info?.date ?? row.shownTime.isoDate
                                        }
                                    }
                                }
                                StyledText {
                                    id: subtitle
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: row.subtextColor
                                    text: root.adding ? [row.modelData.detail, row.zone.replace(/_/g, " ")].filter(s => s).join("  •  ")
                                        : row.info ? [row.timeEditable ? "" : row.info.date, /^[A-Za-z]/.test(row.info.abbrev) ? row.info.abbrev : "", row.zone ? root.diffText(row.zone) : ""].filter(s => s).join("  •  ") : ""
                                }
                            }
                        }
                        MouseArea {
                            property real startY: 0
                            function listY(mouse) {
                                return mapToItem(list, mouse.x, mouse.y).y; // The row itself moves while dragged
                            }
                            anchors.fill: parent
                            enabled: row.isCity
                            preventStealing: true // Vertical drags reorder instead of scrolling the list
                            cursorShape: root.dragFrom === row.entryIndex ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                            onPressed: mouse => startY = listY(mouse)
                            onPositionChanged: mouse => {
                                const dy = listY(mouse) - startY;
                                if (root.dragFrom < 0 && Math.abs(dy) < 6) return;
                                root.dragFrom = row.entryIndex;
                                root.dragDy = dy;
                            }
                            onReleased: root.endDrag()
                            onCanceled: root.endDrag()
                            onDoubleClicked: root.startReplace(row.entryIndex)
                        }
                    }
                    Item { // hh:mm, scroll or type to edit. The frame is drawn outside it, so the time doesn't move
                        visible: row.fieldTime
                        Layout.leftMargin: 6 // Room for the frame next to the name
                        implicitWidth: timeFields.implicitWidth
                        implicitHeight: timeFields.implicitHeight
                        Rectangle {
                            readonly property bool focused: hourField.activeFocus || minuteField.activeFocus
                            visible: row.timeEditable
                            anchors.fill: parent
                            anchors.leftMargin: -5
                            anchors.rightMargin: -5
                            anchors.topMargin: -2
                            anchors.bottomMargin: -2
                            radius: Appearance.rounding.verysmall
                            color: "transparent"
                            border.width: focused ? 2 : 1
                            border.color: focused ? Appearance.colors.colPrimary : Appearance.m3colors.m3outline
                        }
                        RowLayout {
                            id: timeFields
                            anchors.fill: parent
                            spacing: 0
                            TimeField {
                                id: hourField
                                value: row.shownTime.hour
                                max: 23
                                color: row.textColor
                                onEdited: v => root.edit(row.zone, { hour: v })
                                KeyNavigation.tab: minuteField
                            }
                            StyledText {
                                font.pixelSize: Appearance.font.pixelSize.huge
                                color: row.textColor
                                text: ":"
                            }
                            TimeField {
                                id: minuteField
                                value: row.shownTime.minute
                                max: 59
                                color: row.textColor
                                onEdited: v => root.edit(row.zone, { minute: v })
                            }
                        }
                    }
                    StyledText {
                        visible: !root.adding && !row.fieldTime
                        font.pixelSize: Appearance.font.pixelSize.huge
                        color: row.textColor
                        text: row.info?.time ?? ""
                    }
                    IconButton { // Local: manual date and time toggle. Others: remove
                        visible: !root.adding
                        symbol: row.isLocal ? "edit" : "close"
                        symbolSize: row.isLocal ? Appearance.font.pixelSize.normal : Appearance.font.pixelSize.larger
                        // Local's toggle circle is smaller; the margins keep the same 30px slot as the remove buttons
                        implicitWidth: row.isLocal ? 22 : 30
                        implicitHeight: implicitWidth
                        Layout.leftMargin: (30 - implicitWidth) / 2
                        Layout.rightMargin: (30 - implicitWidth) / 2
                        toggled: row.editing
                        symbolColor: toggled ? Appearance.m3colors.m3onPrimary : row.textColor
                        tooltip: !row.isLocal ? Translation.tr("Remove")
                            : root.manual ? Translation.tr("Back to now") : Translation.tr("Set a date and time")
                        onClicked: {
                            if (row.isLocal) root.manual = !root.manual;
                            else root.removeEntry(row.modelData.index);
                        }
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.bottomMargin: 10
            spacing: 5
            TextField {
                id: addField
                Layout.fillWidth: true
                padding: 10
                color: activeFocus ? Appearance.m3colors.m3onSurface : Appearance.m3colors.m3onSurfaceVariant
                renderType: Text.NativeRendering
                selectedTextColor: Appearance.m3colors.m3onSecondaryContainer
                selectionColor: Appearance.colors.colSecondaryContainer
                placeholderTextColor: Appearance.m3colors.m3outline
                font.family: Appearance.font.family.main
                font.pixelSize: Appearance.font.pixelSize.small
                placeholderText: root.replaceIndex >= 0 ? Translation.tr("Replace %1 with…").arg(root.entries[root.replaceIndex]?.name ?? "")
                    : Translation.tr("Add a city")
                onTextChanged: lookupDebounce.restart()
                onAccepted: {
                    if (root.suggestions.length > 0) root.addEntry(root.suggestions[0]);
                    else if (!root.adding) root.replaceIndex = -1; // Empty field: keep the old city
                }
                onActiveFocusChanged: if (!activeFocus && text === "") root.replaceIndex = -1
                Keys.onEscapePressed: {
                    text = "";
                    root.replaceIndex = -1;
                }
                background: Rectangle {
                    radius: Appearance.rounding.verysmall
                    border.width: addField.activeFocus ? 2 : 1
                    border.color: addField.activeFocus ? Appearance.colors.colPrimary : Appearance.m3colors.m3outline
                    color: "transparent"
                }
                cursorDelegate: Rectangle {
                    width: 1
                    color: addField.activeFocus ? Appearance.colors.colPrimary : "transparent"
                    radius: 1
                }
            }
            IconButton {
                enabled: !checkProc.running
                opacity: enabled ? 1 : 0.5
                symbol: "refresh"
                symbolColor: root.checkFailed ? Appearance.colors.colError : Appearance.colors.colOnLayer1
                tooltip: root.checkFailed ? Translation.tr("Couldn't check the cities' time zones online. Click to retry")
                    : Translation.tr("Check the cities' time zones online")
                onClicked: root.checkZones(true)
            }
        }
    }

    Item { // Date picker
        anchors.fill: parent
        z: 10000
        visible: opacity > 0
        opacity: root.pickerOpen ? 1 : 0
        Behavior on opacity {
            NumberAnimation {
                duration: Appearance.animation.elementMoveFast.duration
                easing.type: Appearance.animation.elementMoveFast.type
                easing.bezierCurve: Appearance.animation.elementMoveFast.bezierCurve
            }
        }

        Rectangle { // Scrim
            anchors.fill: parent
            radius: Appearance.rounding.small
            color: Appearance.colors.colScrim
            MouseArea {
                anchors.fill: parent
                onClicked: root.pickerOpen = false
            }
        }

        ObsidianDatePicker {
            id: datePicker
            property string zone // Row the picked date is for
            anchors.centerIn: parent
            onPicked: date => {
                if (date) root.edit(zone, { isoDate: date }); // "" is its Clear button, nothing to clear here
                root.pickerOpen = false;
            }
            onDismissed: root.pickerOpen = false
        }
    }

    // Two-digit hour or minute: type it, or scroll to step it with wrap-around
    component TimeField: StyledTextInput {
        id: field
        property int value
        property int max
        signal edited(int value)
        readOnly: !root.manual
        activeFocusOnPress: !readOnly
        validator: RegularExpressionValidator { regularExpression: /[0-9]{0,2}/ }
        text: root.pad(value)
        font.pixelSize: Appearance.font.pixelSize.huge
        font.hintingPreference: Font.PreferDefaultHinting // Same as StyledText, so the time looks like the other rows'
        // The default secondary-container tint barely shows on the Local row's primary container
        selectionColor: Appearance.colors.colPrimary
        selectedTextColor: Appearance.m3colors.m3onPrimary

        onActiveFocusChanged: if (activeFocus) selectAll()
        // Leaving another row's field recalculates this one just after it got focus, and new text drops the selection
        onValueChanged: Qt.callLater(() => {
            if (field.activeFocus) field.selectAll();
        })
        onEditingFinished: {
            const n = Math.min(parseInt(text), max);
            if (!isNaN(n) && n !== value) edited(n);
            text = Qt.binding(() => root.pad(value));
            focus = false;
        }

        selectByMouse: !readOnly

        // First click selects all so typing replaces the value, a double click selects all again,
        // other clicks fall through to the field to place the cursor or drag a selection
        MouseArea {
            property real lastPress: 0
            anchors.fill: parent
            enabled: !field.readOnly
            cursorShape: Qt.IBeamCursor
            onPressed: mouse => {
                const now = Date.now();
                const double = now - lastPress < Qt.styleHints.mouseDoubleClickInterval;
                lastPress = now;
                if (!field.activeFocus || double) {
                    field.forceActiveFocus();
                    field.selectAll();
                } else {
                    mouse.accepted = false;
                }
            }
            onWheel: event => field.edited((field.value + (event.angleDelta.y > 0 ? 1 : -1) + field.max + 1) % (field.max + 1))
        }
    }

    component IconButton: RippleButton {
        id: btn
        property string symbol
        property string tooltip
        property color symbolColor: Appearance.colors.colOnLayer1
        property real symbolSize: Appearance.font.pixelSize.larger
        implicitWidth: 30
        implicitHeight: 30
        buttonRadius: Appearance.rounding.full
        contentItem: MaterialSymbol {
            horizontalAlignment: Text.AlignHCenter
            text: btn.symbol
            iconSize: btn.symbolSize
            color: btn.symbolColor
        }
        StyledToolTip {
            text: btn.tooltip
        }
    }
}
