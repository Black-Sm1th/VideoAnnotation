import QtQuick 2.15
import QtQuick.Controls 2.15
import QtQuick.Layouts 1.15
import "./components"

Column {
    id: root

    property var library
    property real duration: 0
    property real position: 0
    property bool seekable: false
    property string videoName: ""
    property var thumbnails: []
    property bool savingClip: false
    signal seekRequested(real time)
    signal clipRequested(real start, real end)
    signal notification(string text, bool error)

    readonly property bool editing: editor.visible || noteEditor.visible
    readonly property var splits: library ? library.timelineEdits.splits || [] : []
    readonly property var notes: library ? library.timelineEdits.notes || [] : []
    readonly property bool hasVideo: library && library.currentViewPath !== "" && duration > 0
    readonly property string phaseColor: "#944630"
    readonly property string actionColor: "#354658"
    property var phaseSegments: library ? library.timelineSegments("phase", duration) : []
    property var actionSegments: library ? library.timelineSegments("action", duration) : []

    spacing: 0

    function shortTime(ms) {
        var seconds = Math.floor(ms / 1000)
        var minutes = Math.floor(seconds / 60)
        return ("0" + minutes).slice(minutes >= 100 ? 1 : -2) + ":" + ("0" + seconds % 60).slice(-2)
    }

    function saveTimelineField(name, value) {
        var updated = Object.assign({}, library.timelineEdits)
        updated[name] = value
        if (library.saveTimelineData(updated)) return true
        notification("无法保存，请检查标注目录。", true)
        return false
    }

    function splitAtPosition() {
        var at = Math.round(position)
        if (at < 500 || at > duration - 500) {
            notification("请先把播放头移到视频中间位置", false)
            return
        }
        if (splits.some(function(time) { return Math.abs(time - at) < 600 })) {
            notification("该位置已经分割过", false)
            return
        }
        var updated = splits.concat([at]).sort(function(a, b) { return a - b })
        if (saveTimelineField("splits", updated))
            notification("已在 " + shortTime(at) + " 处分割视频，当前共 " + (updated.length + 1) + " 段", false)
    }

    function showNote(index, time, button) {
        if (!hasVideo) return
        noteEditor.entry = index
        noteEditor.time = index >= 0 ? notes[index].time : Math.round(time)
        noteEditor.videoPath = library.currentViewPath
        noteEditor.anchorItem = button || noteLane
        noteEditor.anchorRatio = button ? 0.5 : noteEditor.time / duration
        noteInput.text = index >= 0 ? notes[index].text : ""
        noteEditor.open()
        noteInput.forceActiveFocus()
    }

    function pixelsAt(ms) {
        return duration > 0 ? Math.max(0, Math.min(1, ms / duration)) * timelineContent.width : 0
    }

    function timeAt(x) {
        return timelineContent.width > 0 ? Math.max(0, Math.min(1, x / timelineContent.width)) * duration : 0
    }

    function formatTime(ms) {
        ms = Math.round(ms)
        var seconds = Math.floor(ms / 1000)
        var minutes = Math.floor(seconds / 60)
        return minutes + ":" + ("0" + seconds % 60).slice(-2) + "." + ("00" + Math.round(ms % 1000)).slice(-3)
    }

    function parseTime(text) {
        var parts = text.trim().split(":")
        if (parts.length > 3 || parts.some(function(part, index) {
            return index === parts.length - 1 ? !/^\d+(\.\d{1,3})?$/.test(part) : !/^\d+$/.test(part)
        }))
            return NaN
        return Math.round(parts.reduce(function(total, part) { return total * 60 + Number(part) }, 0) * 1000)
    }

    function editCurrentFrame(kind, anchor) {
        var frame = library && library.currentFrameRange(duration)
        if (!frame) {
            notification("无法确定当前结果帧的时间范围，请等待视频加载完成。", true)
            return
        }
        // 片段可能在一帧内被手动拆分，初始选项要与播放头处的标注一致。
        frame.position = library.activePositionMs
        editRange(kind, frame.start, frame.end, anchor, 0, anchor.width, frame)
    }

    function editRange(kind, start, end, anchor, left, right, frame) {
        if (!editor.parent || !library || !library.currentAnalysis) return
        editor.anchorItem = anchor || root
        editor.anchorRatio = anchor && anchor.width > 0 && left !== undefined && right !== undefined
                           ? (left + right) / (2 * anchor.width) : 0.5
        editor.kind = kind
        editor.videoPath = library.currentViewPath
        editor.start = start
        editor.end = end
        editor.resultFrame = frame || null
        editor.section = ""
        editor.error = ""
        editor.customOpen = false
        if (editor.singleFrame) editor.toggle(kind)
        editor.open()
    }

    Connections {
        target: root.library
        function onCurrentViewPathChanged() {
            editor.close()
            noteEditor.close()
            viewport.zoom = 1
            viewport.contentX = 0
        }
        function onCurrentAnalysisChanged() {
            if (!root.library.currentAnalysis || editor.singleFrame) editor.close()
        }
    }

    Rectangle {
        width: root.width
        height: header.implicitHeight + 6
        color: "#222222"

        Flow {
            id: header
            x: 8
            y: 3
            width: parent.width - 16
            spacing: 5
            Row {
                height: 30
                spacing: 8
                Text { anchors.verticalCenter: parent.verticalCenter; text: "时间轴"; color: "#D8DFE5"; font.pixelSize: 14 }
                Repeater {
                    model: [{ name: "手术阶段", color: root.phaseColor }, { name: "手术动作", color: root.actionColor },
                            { name: "医生标注", color: "#E9AB42" }]
                    delegate: Row {
                        height: 30
                        spacing: 3
                        Rectangle { anchors.verticalCenter: parent.verticalCenter; width: 7; height: 7; radius: 1; color: modelData.color }
                        Text { anchors.verticalCenter: parent.verticalCenter; text: modelData.name; color: "#ABAEB2"; font.pixelSize: 14 }
                    }
                }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: root.width >= 910
                    text: viewport.zoom > 1 ? "拖动缩略图或按住右键拖动可平移时间轴"
                                            : "点击片段可重新定义目标、保存为大师镜头或删除"
                    color: "#989898"
                    font.pixelSize: 14
                }
            }
            Item { width: Math.max(0, header.width - headerButtons.width - header.children[0].width - 2 * header.spacing); height: 30 }
            Row {
                id: headerButtons
                spacing: 5
                TimelineButton { text: "✂ 分割视频"; enabled: root.hasVideo; onClicked: root.splitAtPosition() }
                TimelineButton {
                    id: addNoteButton
                    objectName: "addNoteButton"
                    text: "＋ 添加标注"
                    enabled: root.hasVideo
                    onClicked: root.showNote(-1, root.position, addNoteButton)
                }
                TimelineButton {
                    text: "适应窗口"
                    enabled: root.hasVideo
                    onClicked: {
                        viewport.zoom = 1
                        viewport.contentX = 0
                        root.notification("时间轴已适应窗口宽度", false)
                    }
                }
            }
        }
    }

    Flickable {
        id: viewport
        objectName: "timelineViewport"
        x: 8
        width: root.width - 16
        height: timelineContent.height + 4
        contentWidth: timelineContent.width
        contentHeight: height
        flickableDirection: Flickable.HorizontalFlick
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        property real zoom: 1
        ScrollBar.horizontal: ScrollBar {
            objectName: "timelineScrollBar"
            policy: viewport.zoom > 1 ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
            height: 6
        }

        WheelHandler {
            target: null
            enabled: root.hasVideo
            onWheel: {
                var cursor = Math.max(0, Math.min(viewport.width, event.x))
                var ratio = (viewport.contentX + cursor) / timelineContent.width
                viewport.zoom = Math.max(1, Math.min(8, viewport.zoom * Math.pow(1.25, event.angleDelta.y / 120)))
                viewport.contentX = Math.max(0, Math.min(viewport.contentWidth - viewport.width,
                                                        ratio * viewport.contentWidth - cursor))
            }
        }

        Column {
            id: timelineContent
            width: viewport.width * viewport.zoom
            spacing: 3

            Rectangle {
                id: ruler
                objectName: "timelineRuler"
                width: parent.width
                height: 24
                color: "#222222"
                Canvas {
                    anchors.fill: parent
                    onWidthChanged: requestPaint()
                    property real duration: root.duration
                    onDurationChanged: requestPaint()
                    onPaint: {
                        var ctx = getContext("2d")
                        ctx.reset()
                        ctx.clearRect(0, 0, width, height)
                        if (duration <= 0 || width <= 0) return
                        var interval = duration * 110 / width
                        var magnitude = Math.pow(10, Math.floor(Math.log(Math.max(1000, interval)) / Math.LN10))
                        var step = Math.max(1000, magnitude * (interval <= magnitude ? 1 :
                                            interval <= 2 * magnitude ? 2 : interval <= 5 * magnitude ? 5 : 10))
                        ctx.font = "14px sans-serif"
                        ctx.fillStyle = "#B5BAC2"
                        ctx.strokeStyle = "#454545"
                        ctx.beginPath()
                        for (var time = 0; time < duration; time += step / 2) {
                            var x = root.pixelsAt(time)
                            ctx.moveTo(x + 0.5, 0)
                            ctx.lineTo(x + 0.5, height)
                            if (time % step === 0 && x + 4 + ctx.measureText(root.shortTime(time)).width <= width)
                                ctx.fillText(root.shortTime(time), x + 4, 16)
                        }
                        ctx.stroke()
                    }
                }
                MouseArea {
                    anchors.fill: parent
                    enabled: root.seekable
                    preventStealing: true
                    cursorShape: Qt.PointingHandCursor
                    onPressed: root.seekRequested(root.timeAt(mouse.x))
                    onPositionChanged: if (pressed) root.seekRequested(root.timeAt(mouse.x))
                }
            }

            Repeater {
                model: ["phase", "action"]
                delegate: Item {
                    id: track
                    width: timelineContent.width
                    height: 26
                    property string kind: modelData
                    property var segments: kind === "phase" ? root.phaseSegments : root.actionSegments
                    property real dragStart: -1
                    property real dragEnd: -1
                    function xAt(time) { return root.duration > 0 ? time * trackArea.width / root.duration : 0 }
                    onSegmentsChanged: bands.requestPaint()

                    Rectangle {
                        id: trackArea
                        anchors.fill: parent
                        color: "#222222"
                        clip: true

                        Canvas {
                            id: bands
                            objectName: "timelineTrackCanvas_" + track.kind
                            anchors.fill: parent
                            onWidthChanged: requestPaint()
                            onPaint: {
                                var ctx = getContext("2d")
                                ctx.reset()
                                ctx.clearRect(0, 0, width, height)
                                if (root.duration <= 0) return
                                ctx.font = "14px \"Alibaba PuHuiTi 3.0\""
                                ctx.textBaseline = "middle"
                                var trackColor = track.kind === "phase" ? root.phaseColor : root.actionColor
                                for (var i = 0; i < track.segments.length; ++i) {
                                    var segment = track.segments[i]
                                    var x = segment.start * width / root.duration
                                    var end = segment.end * width / root.duration
                                    ctx.fillStyle = segment.value ? trackColor : "#222222"
                                    ctx.fillRect(x, 1, end - x - (end - x > 3 ? 1 : 0), height - 2)
                                    if (segment.value && end - x >= 25) {
                                        ctx.save()
                                        ctx.beginPath()
                                        ctx.rect(x + 4, 0, end - x - 8, height)
                                        ctx.clip()
                                        ctx.fillStyle = "#FFFFFF"
                                        ctx.fillText(root.library.timelineLabel(track.kind, segment.value), x + 4, height / 2)
                                        ctx.restore()
                                    }
                                }
                            }
                        }
                        Rectangle {
                            x: Math.min(track.dragStart, track.dragEnd)
                            width: Math.abs(track.dragEnd - track.dragStart)
                            height: parent.height
                            visible: track.dragStart >= 0
                            color: "#663C7EFF"
                            border.color: "#8EB5FF"
                        }
                        Rectangle {
                            visible: editor.visible && (editor.kind === track.kind || editor.kind === "both")
                            x: track.xAt(editor.start)
                            width: Math.max(2, track.xAt(editor.end) - x)
                            height: parent.height
                            color: "transparent"
                            border.color: "#8FB4E6"
                            radius: 3
                        }
                        MouseArea {
                            objectName: "timelineTrackInteraction_" + track.kind
                            anchors.fill: parent
                            enabled: root.hasVideo && !!root.library.currentAnalysis
                            preventStealing: true
                            cursorShape: Qt.PointingHandCursor
                            function timeAt(x) {
                                return Math.round(Math.max(0, Math.min(width, x)) * root.duration / width)
                            }
                            onPressed: {
                                track.dragStart = mouse.x
                                track.dragEnd = mouse.x
                            }
                            onPositionChanged: {
                                if (pressed)
                                    track.dragEnd = Math.max(0, Math.min(width, mouse.x))
                            }
                            onCanceled: track.dragStart = -1
                            onReleased: {
                                var from = timeAt(track.dragStart)
                                var to = timeAt(mouse.x)
                                var dragged = Math.abs(mouse.x - track.dragStart) >= 4 && from !== to
                                track.dragStart = -1
                                var segment = track.segments.find(function(entry) {
                                    return entry.start <= from && (from < entry.end || (from === root.duration && entry.end === from))
                                })
                                if (!dragged && !segment) return
                                var start = dragged ? Math.min(from, to) : segment.start
                                var end = dragged ? Math.max(from, to) : segment.end
                                root.editRange(track.kind, start, end, trackArea, track.xAt(start), track.xAt(end))
                            }
                        }
                    }
                }
            }

            Rectangle {
                width: parent.width
                height: 62
                color: "#12272C"

                Rectangle {
                    width: parent.width
                    height: 22
                    color: "#00525B"
                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 4
                        anchors.rightMargin: 4
                        Text {
                            Layout.fillWidth: true
                            text: root.videoName
                            elide: Text.ElideMiddle
                            color: "#E4FAFF"
                            font.pixelSize: 14
                        }
                        Text {
                            text: root.shortTime(root.duration) + (root.splits.length ? " · 已分割 " + (root.splits.length + 1) + " 段" : "")
                            color: "#E4FAFF"
                            font.pixelSize: 14
                        }
                    }
                }
                Row {
                    y: 22
                    width: parent.width
                    height: parent.height - y
                    Repeater {
                        model: 12
                        delegate: Image {
                            width: timelineContent.width / 12
                            height: 40
                            source: root.thumbnails[index] || ""
                            asynchronous: true
                            fillMode: Image.PreserveAspectCrop
                            clip: true
                        }
                    }
                }
                MouseArea {
                    id: thumbnailInteraction
                    objectName: "timelineThumbnailInteraction"
                    anchors.fill: parent
                    enabled: root.seekable || (root.hasVideo && viewport.zoom > 1)
                    preventStealing: true
                    cursorShape: viewport.zoom > 1 ? (panning ? Qt.ClosedHandCursor : Qt.OpenHandCursor)
                                                   : Qt.PointingHandCursor
                    property bool panGesture: false
                    property bool panning: false
                    property real pressX: 0
                    property real startContentX: 0

                    onPressed: {
                        panGesture = root.hasVideo && viewport.zoom > 1
                        panning = false
                        if (panGesture) {
                            viewport.cancelFlick()
                            pressX = mapToItem(viewport, mouse.x, mouse.y).x
                            startContentX = viewport.contentX
                        } else if (root.seekable) {
                            root.seekRequested(root.timeAt(mouse.x))
                        }
                    }
                    onPositionChanged: {
                        if (!pressed) return
                        if (!panGesture) {
                            if (root.seekable) root.seekRequested(root.timeAt(mouse.x))
                            return
                        }
                        var delta = mapToItem(viewport, mouse.x, mouse.y).x - pressX
                        if (Math.abs(delta) >= 4) panning = true
                        if (panning)
                            viewport.contentX = Math.max(0, Math.min(viewport.contentWidth - viewport.width,
                                                                    startContentX - delta))
                    }
                    onReleased: {
                        if (panGesture && !panning && root.seekable)
                            root.seekRequested(root.timeAt(mouse.x))
                        panGesture = false
                        panning = false
                    }
                    onCanceled: { panGesture = false; panning = false }
                }
            }

            Rectangle {
                id: noteLane
                objectName: "timelineNoteLane"
                width: parent.width
                height: 25
                color: "#222222"
                MouseArea {
                    anchors.fill: parent
                    enabled: root.hasVideo
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.showNote(-1, root.timeAt(mouse.x))
                }
                Repeater {
                    model: root.notes
                    delegate: TimelineButton {
                        id: noteButton
                        x: Math.max(0, Math.min(root.pixelsAt(modelData.time), noteLane.width - width))
                        text: "⚑ " + modelData.text + "   " + root.shortTime(modelData.time)
                        textColor: "#F5CB78"
                        borderColor: "#7A5A2B"
                        backgroundColor: "#45351D"
                        onClicked: root.showNote(index, modelData.time, noteButton)
                    }
                }
            }
        }

        Item {
            x: 0
            y: 0
            width: timelineContent.width
            height: timelineContent.height
            z: 5
            Repeater {
                model: root.splits
                delegate: Rectangle {
                    x: root.pixelsAt(modelData)
                    y: ruler.height
                    height: timelineContent.height - y
                    width: 1
                    color: "#FFCB73"
                }
            }
            Rectangle {
                visible: root.hasVideo
                x: Math.min(parent.width - 2, root.pixelsAt(root.position))
                width: 2
                height: parent.height
                color: "white"
                Rectangle {
                    width: 9
                    height: 9
                    x: -3
                    radius: 3
                    color: "white"
                }
            }
        }

        // Right or middle drag pans from any lane without changing its left-button action.
        MouseArea {
            objectName: "timelinePanInteraction"
            x: 0
            y: 0
            width: timelineContent.width
            height: timelineContent.height
            z: 6
            enabled: root.hasVideo && viewport.zoom > 1
            acceptedButtons: Qt.RightButton | Qt.MiddleButton
            preventStealing: true
            property real pressX: 0
            property real startContentX: 0

            onPressed: {
                viewport.cancelFlick()
                pressX = mapToItem(viewport, mouse.x, mouse.y).x
                startContentX = viewport.contentX
            }
            onPositionChanged: {
                if (!pressed) return
                var delta = mapToItem(viewport, mouse.x, mouse.y).x - pressX
                viewport.contentX = Math.max(0, Math.min(viewport.contentWidth - viewport.width,
                                                        startContentX - delta))
            }
        }
    }

    AnchoredPopup {
        id: noteEditor
        objectName: "timelineNotePopup"
        focus: true
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        padding: 10
        preferredWidth: 265

        property string videoPath: ""
        property int entry: -1
        property real time: 0

        function update(remove) {
            if (!root.hasVideo || videoPath !== root.library.currentViewPath) return
            var text = noteInput.text.trim()
            if (!remove && !text) {
                noteInput.forceActiveFocus()
                return
            }
            var updated = root.notes.slice()
            var note = { time: time, text: text }
            if (remove) updated.splice(entry, 1)
            else if (entry >= 0) updated[entry] = note
            else updated.push(note)
            updated.sort(function(a, b) { return a.time - b.time })
            if (root.saveTimelineField("notes", updated)) {
                close()
                root.notification(remove ? "标注已删除" : "标注已保存", false)
            }
        }

        background: Rectangle { color: "#242424"; border.color: "#404040"; radius: 6 }
        body: ColumnLayout {
            width: noteEditor.availableWidth
            spacing: 6
            Label { text: "医生标注 · " + root.shortTime(noteEditor.time); color: "#EEEEEE" }
            SegmentMenuInput {
                id: noteInput
                Layout.fillWidth: true
                maximumLength: 200
                placeholderText: "输入标注内容"
                onAccepted: noteEditor.update(false)
            }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                TimelineButton { visible: noteEditor.entry >= 0; text: "删除"; onClicked: noteEditor.update(true) }
                TimelineButton { text: "保存"; onClicked: noteEditor.update(false) }
            }
        }
    }

    AnchoredPopup {
        id: editor
        objectName: "timelineSegmentPopup"
        focus: true
        padding: 10
        gap: 8
        margins: 12
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

        property string kind: "phase"
        property var resultFrame: null
        readonly property bool singleFrame: resultFrame !== null
        property string videoPath: ""
        property real start: 0
        property real end: 0
        property string section: ""
        property string error: ""
        property bool customOpen: false
        property var actionBits: []
        readonly property string phase: valueAt(root.phaseSegments)
        readonly property string action: valueAt(root.actionSegments)

        function valueAt(segments) {
            var at = singleFrame && resultFrame.position >= start && resultFrame.position < end
                    ? resultFrame.position : start
            var segment = segments.find(function(entry) { return entry.start <= at && at < entry.end })
            return segment ? segment.value : ""
        }

        function toggle(name) {
            section = section === name ? "" : name
            error = ""
            customOpen = false
            if (section === "time") {
                fromField.text = root.formatTime(start)
                toField.text = root.formatTime(end)
            }
            if (section === "copy") destination.clear()
            if (section === "action") {
                var bits = action.indexOf(root.library.customTimelineLabelPrefix) === 0 ? [] : action.trim().split(/\s+/)
                actionBits = root.library.actionChoices.map(function(_, i) { return bits[i] === "1" })
            }
        }

        function save(track, value, copyTo) {
            if (!root.library || !root.library.currentAnalysis || videoPath !== root.library.currentViewPath ||
                    !root.library.saveTimelineRange(track, start, end, value, copyTo, root.duration)) {
                error = "无法保存，请检查标注目录。"
                contentItem.contentY = 0
                return false
            }
            error = ""
            return true
        }

        function applyLabel(track, label) {
            var value = {}
            value[track] = label
            if (!save(track, value, -1)) return
            if (singleFrame) close()
            else section = ""
        }

        function updateRange() {
            var from = root.parseTime(fromField.text)
            var to = root.parseTime(toField.text)
            if (!isFinite(from) || !isFinite(to) || from < 0 || to <= from || to > root.duration) {
                error = "请输入视频内有效的起止时间。"
                return
            }
            start = from
            end = to
            section = ""
            error = ""
        }

        function copyRange() {
            var copyTo = root.parseTime(destination.text)
            if (!isFinite(copyTo) || copyTo < 0 || copyTo + end - start > root.duration) {
                error = "复制后的区间须完全位于视频内。"
                return
            }
            if (save(kind, {}, copyTo)) close()
        }

        background: Rectangle {
            color: "#1F1F1F"
            border.color: "#3B3B3B"
            radius: 7
        }

        body: ColumnLayout {
            width: editor.availableWidth
            spacing: 2

            Text {
                text: root.formatTime(editor.start) + " – " + root.formatTime(editor.end)
                color: "#E8E8E8"
                font.pixelSize: 16
                font.weight: Font.DemiBold
            }
            Text {
                text: editor.singleFrame ? "结果帧 " + (editor.resultFrame.index + 1) + " · "
                      + (editor.kind === "action" ? "当前动作（可多选）" : "手术阶段")
                     : (editor.kind === "phase" ? "手术阶段片段"
                     : editor.kind === "action" ? "手术动作片段" : "阶段与动作区间") + " · 点击字段重定义"
                color: "#A6A6A6"
                font.pixelSize: 14
                Layout.bottomMargin: 6
            }

            Text {
                visible: text.length > 0
                Layout.fillWidth: true
                text: editor.error
                wrapMode: Text.Wrap
                color: "#FF9D92"
                font.pixelSize: 14
            }
            Repeater {
                model: ["action", "phase"]
                delegate: ColumnLayout {
                    id: field
                    readonly property string kind: modelData
                    readonly property bool isAction: kind === "action"
                    readonly property string labelValue: isAction ? editor.action : editor.phase
                    objectName: "timelineField_" + kind
                    visible: !editor.singleFrame || editor.kind === kind
                    Layout.fillWidth: true
                    spacing: 0

                    SegmentMenuRow {
                        objectName: "timelineFieldButton_" + field.kind
                        visible: !editor.singleFrame
                        text: field.isAction ? "动作指令" : "手术阶段"
                        value: root.library ? root.library.timelineLabel(field.kind, field.labelValue) : ""
                        onClicked: editor.toggle(field.kind)
                    }
                    ColumnLayout {
                        visible: editor.section === field.kind
                        Layout.fillWidth: true
                        Layout.leftMargin: 8
                        spacing: 0

                        Repeater {
                            model: field.isAction ? (root.library ? root.library.actionChoices : [])
                                                  : field.kind === "phase" ? ["P0", "P1", "P2", "P3", "P4", "P5", "P6"] : []
                            delegate: SegmentMenuRow {
                                text: modelData
                                selected: field.isAction ? !!editor.actionBits[index] : editor.phase === String(index)
                                value: selected ? qsTr("已选") : ""
                                onClicked: {
                                    if (field.isAction) {
                                        var bits = editor.actionBits.slice()
                                        bits[index] = !bits[index]
                                        editor.actionBits = bits
                                    } else {
                                        editor.applyLabel("phase", String(index))
                                    }
                                }
                            }
                        }
                        SegmentMenuRow {
                            visible: field.isAction
                            text: "应用所选动作"
                            selected: true
                            onClicked: editor.applyLabel("action", editor.actionBits.map(function(bit) {
                                return bit ? "1" : "0"
                            }).join(" "))
                        }
                        Text {
                            text: "自定义标签（单选）"
                            color: "#A6A6A6"
                            font.pixelSize: 14
                            Layout.topMargin: 8
                            Layout.bottomMargin: 4
                        }
                        Repeater {
                            model: root.library ? root.library.timelineChoices(field.kind) : []
                            delegate: SegmentMenuRow {
                                objectName: "customTimelineChoice_" + field.kind + "_" + index
                                text: modelData
                                selected: field.labelValue === root.library.customTimelineLabelPrefix + modelData
                                value: selected ? qsTr("已选") : ""
                                onClicked: editor.applyLabel(field.kind, root.library.customTimelineLabelPrefix + modelData)
                            }
                        }
                        SegmentMenuRow {
                            objectName: "addCustomTimelineLabel_" + field.kind
                            text: "＋ 添加自定义标签"
                            selected: editor.customOpen
                            onClicked: editor.customOpen = !editor.customOpen
                        }
                        Row {
                            Layout.fillWidth: true
                            Layout.maximumWidth: editor.availableWidth - 8
                            spacing: 5
                            visible: editor.customOpen && editor.section === field.kind
                            onVisibleChanged: {
                                if (visible) {
                                    customName.clear()
                                    customName.forceActiveFocus()
                                    if (editor.singleFrame) Qt.callLater(function() {
                                        if (customName.visible)
                                            editor.contentItem.contentY = Math.max(0, editor.contentItem.contentHeight - editor.availableHeight)
                                    })
                                }
                            }
                            SegmentMenuInput {
                                id: customName
                                objectName: "customTimelineName_" + field.kind
                                width: Math.max(0, parent.width - customApply.width - parent.spacing)
                                placeholderText: "输入自定义名称"
                                function apply() {
                                    var name = text.trim()
                                    if (name) editor.applyLabel(field.kind, root.library.customTimelineLabelPrefix + name)
                                    else forceActiveFocus()
                                }
                                onAccepted: apply()
                            }
                            CustomButton { id: customApply; objectName: "applyCustomTimelineLabel_" + field.kind; buttonWidth: 48; buttonHeight: 32; fontSize: 14; text: "应用"; onClicked: customName.apply() }
                        }
                    }
                }
            }
            Rectangle {
                visible: !editor.singleFrame
                Layout.fillWidth: true
                Layout.topMargin: 4
                Layout.bottomMargin: 4
                height: 1
                color: "#333333"
            }
            SegmentMenuRow {
                visible: !editor.singleFrame
                text: "调整起止时间"
                onClicked: editor.toggle("time")
            }
            Row {
                Layout.fillWidth: true
                Layout.maximumWidth: editor.availableWidth
                spacing: 5
                visible: editor.section === "time"
                property real timeFieldWidth: Math.max(0, (width - timeApply.width - 2 * spacing) / 2)
                SegmentMenuInput { id: fromField; width: parent.timeFieldWidth; placeholderText: "开始" }
                SegmentMenuInput { id: toField; width: parent.timeFieldWidth; placeholderText: "结束"; onAccepted: editor.updateRange() }
                CustomButton { id: timeApply; buttonWidth: 48; buttonHeight: 32; fontSize: 14; text: "应用"; onClicked: editor.updateRange() }
            }
            SegmentMenuRow {
                visible: !editor.singleFrame
                text: "复制区间"
                onClicked: editor.toggle("copy")
            }
            Row {
                Layout.fillWidth: true
                Layout.maximumWidth: editor.availableWidth
                spacing: 5
                visible: editor.section === "copy"
                SegmentMenuInput {
                    id: destination
                    width: Math.max(0, parent.width - copyApply.width - parent.spacing)
                    placeholderText: "目标开始时间，例如 1:40"
                    onAccepted: editor.copyRange()
                }
                CustomButton { id: copyApply; buttonWidth: 48; buttonHeight: 32; fontSize: 14; text: "复制"; onClicked: editor.copyRange() }
            }
            SegmentMenuRow {
                visible: !editor.singleFrame
                text: root.savingClip ? "正在保存…" : "保存为大师镜头片段"
                enabled: !root.savingClip && root.seekable
                onClicked: {
                    root.clipRequested(editor.start, editor.end)
                    editor.close()
                }
            }
            SegmentMenuRow {
                visible: !editor.singleFrame
                text: editor.kind === "both" ? "删除区间标注" : "删除片段"
                danger: true
                onClicked: {
                    if (editor.save(editor.kind, { phase: "", action: "" }, -1)) editor.close()
                }
            }
        }
    }
}
