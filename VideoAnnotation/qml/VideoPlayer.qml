import QtQuick 2.15
import QtQuick.Window 2.15
import QtQuick.Controls 2.15
import QtMultimedia 5.15
import QtQml 2.15
import "./components"

Column {
    id: root

    // 注入的共享视频库（main.qml 中实例化的 VideoLibrary）
    property var library: null

    width: parent.width
    height: parent.height

    // 画笔标注工具（背景和器械工具），名称与颜色一一对应
    property var brushTools: [
        { name: "背景", color: "#000000" },
        { name: "抓取器", color: "#F53F3F" },
        { name: "双极 bipolar", color: "#FF5C26" },
        { name: "钩 hook", color: "#FF7D00" },
        { name: "剪刀 scissors", color: "#FFAB00" },
        { name: "夹子 clipper", color: "#FFE03C" },
        { name: "冲洗器 irrigator", color: "#C6E83C" },
        { name: "纱布 gauze", color: "#FFB3C6" }
    ]
    readonly property var brushToolNames: brushTools.map(function(t) { return t.name })
    readonly property var brushToolColors: brushTools.map(function(t) { return t.color })
    readonly property var eraserSizeOptions: ["细 8px", "中 16px", "粗 28px", "特粗 44px"]
    readonly property var eraserSizeValues: [8, 16, 28, 44]
    property int eraserSizeIndex: 1

    // 当前选中的画笔工具索引（下拉框与颜色选择器共用，双向同步）
    property int brushIndex: 0
    onBrushIndexChanged: {
        brushToolSelect.currentIndex = brushIndex
        brushColorSelect.currentIndex = brushIndex
    }
    // 当前画笔颜色
    readonly property color currentBrushColor:
        (brushIndex >= 0 && brushIndex < brushToolColors.length)
            ? brushToolColors[brushIndex] : "#FFFFFF"

    // 是否处于标注（涂画）模式，仅分析完成后可用
    property bool annotateMode: false
    onAnnotateModeChanged: {
        if (annotateMode && player.playbackState === MediaPlayer.PlayingState)
            player.pause()
    }

    // 图层显隐：AI 标注层（分割叠加图）与用户标注层（手绘）
    property bool showAiLayer: true
    property bool showUserLayer: true
    property bool pendingSourceAutoPlay: false
    property string playbackFallbackRequestedPath: ""
    property var playbackSourcesByPath: ({})
    property string currentFirstFramePreviewUrl: ""
    property var previewUrlByPath: ({})

    function normalizedVideoPath(path) {
        return String(path || "").replace(/\\/g, "/").toLowerCase()
    }

    function requestPlaybackFallback(failedPlaybackSource) {
        if (!root.library || !root.library.currentViewPath)
            return
        var originalPathKey = root.normalizedVideoPath(root.library.currentViewPath)
        if (!originalPathKey || root.playbackFallbackRequestedPath === originalPathKey)
            return
        var expectedPlaybackSource = root.playbackSourcesByPath[originalPathKey] || root.library.currentSource
        if (failedPlaybackSource && expectedPlaybackSource !== failedPlaybackSource)
            return
        root.playbackFallbackRequestedPath = originalPathKey
        fileHelper.prepareVideoForPlayback(root.library.currentViewPath)
    }

    // 视频播放器，由共享库的 currentSource 驱动
    MediaPlayer {
        id: player
        autoPlay: false
        // Update the time-aligned segmentation overlay frequently enough to
        // follow individual decoded frames during normal video playback.
        notifyInterval: 16
        source: {
            if (!root.library) return ""
            var originalPath = root.normalizedVideoPath(root.library.currentViewPath)
            return root.playbackSourcesByPath[originalPath] || root.library.currentSource
        }
        onPositionChanged: {
            if (root.library) root.library.activePositionMs = position
        }

        onStatusChanged: {
            var currentOriginalKey = root.library
                    ? root.normalizedVideoPath(root.library.currentViewPath) : ""
            var expectedPlaybackSource = currentOriginalKey !== ""
                    ? (root.playbackSourcesByPath[currentOriginalKey] || root.library.currentSource) : ""
            if (status === MediaPlayer.InvalidMedia && currentOriginalKey !== "" &&
                    expectedPlaybackSource === source)
                root.requestPlaybackFallback(source)
            if ((status === MediaPlayer.LoadedMedia || status === MediaPlayer.BufferedMedia) &&
                    root.library && expectedPlaybackSource === source) {
                if (root.pendingSourceAutoPlay) {
                    root.pendingSourceAutoPlay = false
                    root.currentFirstFramePreviewUrl = ""
                    player.play()
                }
            }
        }

        onError: {
            if (error !== MediaPlayer.NoError) {
                console.warn("视频加载失败:", source, errorString)
                root.requestPlaybackFallback(source)
            }
        }

        onDurationChanged: {
            // MediaPlayer reports duration 0 briefly while a new source loads.
            // Keep the imported/probed duration until the actual value arrives.
            if (root.library && root.library.currentIndex >= 0 && duration > 0) {
                root.library.updateDuration(root.library.currentIndex, duration)
            }
        }
    }

    // 切换视频后从时间零点加载；需要播放时等媒体就绪后再启动，
    // 暂停选择则短暂解码首帧，避免停在黑屏。
    Connections {
        target: root.library
        ignoreUnknownSignals: true
        function onHistoryViewTabChanged() {
            if (!root.library) return
            if (root.library.historyViewTab !== 1)
                root.annotateMode = false
            if (root.library.historyViewTab === 2 &&
                    player.playbackState === MediaPlayer.PlayingState)
                player.pause()
        }
        function onCurrentSourceChanged() {
            if (!root.library) return
            // 切换视频时清空标注并退出标注模式
            root.annotateMode = false
            annotationCanvas.loadForVideo(root.library.currentViewPath)
            var shouldPlay = root.library.playbackOnSelection
            root.library.playbackOnSelection = false
            var videoPath = root.library.currentViewPath || ""
            var originalPathKey = root.normalizedVideoPath(videoPath)
            root.playbackFallbackRequestedPath = ""
            root.currentFirstFramePreviewUrl = previewUrlByPath[root.normalizedVideoPath(videoPath)] || ""
            if (root.library.activeHistoryVideoPath.length > 0)
                root.library.historyViewTab = 1
            player.stop()
            var hasSource = root.library.currentSource && root.library.currentSource.length > 0
            root.pendingSourceAutoPlay = shouldPlay && !root.library.historyLoading && hasSource
            if (root.pendingSourceAutoPlay) {
                if (player.status === MediaPlayer.LoadedMedia ||
                        player.status === MediaPlayer.BufferedMedia) {
                    root.pendingSourceAutoPlay = false
                    root.currentFirstFramePreviewUrl = ""
                    player.play()
                }
            } else if (hasSource && !root.library.historyLoading && videoPath.length > 0) {
                fileHelper.requestVideoPreview(videoPath)
            }
        }
        function onHistoryLoadingChanged() {
            if (!root.library) return
            if (root.library.historyLoading) {
                player.stop()
                root.pendingSourceAutoPlay = false
                root.currentFirstFramePreviewUrl = ""
                root.annotateMode = false
                annotationCanvas.flushAnnotations()
                annotationCanvas.clearAll()
                // 当前帧已清空但仍在等待历史结果，解除旧视频键，避免后续空状态覆盖旧标注。
                annotationCanvas.loadedAnnotationPath = ""
                return
            }
            annotationCanvas.loadForVideo(root.library.currentViewPath)
            if (root.library.currentAnalysis && root.library.activeHistoryVideoPath) {
                fileHelper.requestVideoPreview(root.library.currentViewPath)
                if (root.library.historyViewTab !== 2)
                    player.play()
            }
        }
    }

    Connections {
        target: fileHelper
        function onVideoPlaybackReady(videoPath, playbackUrl) {
            if (!root.library || root.normalizedVideoPath(root.library.currentViewPath) !==
                    root.normalizedVideoPath(videoPath))
                return
            var playbackSources = root.playbackSourcesByPath
            playbackSources[root.normalizedVideoPath(videoPath)] = playbackUrl
            root.playbackSourcesByPath = playbackSources
            var shouldPlay = root.pendingSourceAutoPlay
            root.pendingSourceAutoPlay = shouldPlay
            if (shouldPlay)
                root.currentFirstFramePreviewUrl = ""
        }
        function onVideoPlaybackPreparing(videoPath) {
            if (root.library && root.normalizedVideoPath(root.library.currentViewPath) ===
                    root.normalizedVideoPath(videoPath))
                messageBox.info(qsTr("正在为当前电脑转换 H.265 视频，首次打开需要等待…"), 60000)
        }
        function onVideoPlaybackFailed(videoPath, reason) {
            if (root.library && root.normalizedVideoPath(root.library.currentViewPath) ===
                    root.normalizedVideoPath(videoPath))
                messageBox.error(qsTr("H.265 视频兼容处理失败：%1").arg(reason), 12000)
        }
        function onVideoPreviewReady(videoPath, previewUrl) {
            var previews = root.previewUrlByPath
            var normalizedPath = root.normalizedVideoPath(videoPath)
            previews[normalizedPath] = previewUrl
            root.previewUrlByPath = previews
            if (root.library && root.normalizedVideoPath(root.library.currentViewPath) === normalizedPath &&
                    player.playbackState !== MediaPlayer.PlayingState && player.position <= 100) {
                root.currentFirstFramePreviewUrl = previewUrl
            }
        }
    }

    Column {
        id: videoArea
        padding: 10
        height: parent.height - operateCol.height
        width: parent.width
        Rectangle {
            id: videoFrame
            width: parent.width - 20
            height: parent.height - 20
            color: "#232323"
            radius: 10
            clip: true

            // 是否已有有效视频源
            property bool hasVideoSource:
                root.library && root.library.currentSource && root.library.currentSource.length > 0

            readonly property int topBarHeight: 28
            readonly property int bottomBarHeight: 36

            // 顶部视频名称栏
            Rectangle {
                id: topNameBar
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: videoFrame.topBarHeight
                color: "#1A1A1A"
                radius: videoFrame.radius
                // 用一个矩形遮住底部圆角，让上方圆角，下方为直角
                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: parent.radius
                    color: parent.color
                }
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 12
                    anchors.right: layerToggles.left
                    anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    text: videoFrame.hasVideoSource && root.library
                          ? root.library.currentName : ""
                    font.pixelSize: 12
                    font.family: "Alibaba PuHuiTi 3.0"
                    color: "#FFFFFF"
                    elide: Text.ElideMiddle
                }

                // 右侧图层显隐开关：AI 标注层 / 用户标注层
                Row {
                    id: layerToggles
                    anchors.right: parent.right
                    anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 16
                    height: parent.height
                    visible: videoFrame.hasVideoSource

                    // AI 标注层（分割叠加图）
                    Item {
                        height: parent.height
                        width: aiRow.width
                        Row {
                            id: aiRow
                            spacing: 6
                            anchors.verticalCenter: parent.verticalCenter
                            Image {
                                anchors.verticalCenter: parent.verticalCenter
                                source: root.showAiLayer ? "qrc:/images/eye.png" : "qrc:/images/eyeclose.png"
                                width: 16
                                height: 16
                                fillMode: Image.PreserveAspectFit
                                opacity: root.showAiLayer ? 1.0 : 0.5
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: qsTr("AI标注层")
                                font.pixelSize: 12
                                font.family: "Alibaba PuHuiTi 3.0"
                                color: root.showAiLayer ? "#FFFFFF" : "#78787A"
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.showAiLayer = !root.showAiLayer
                        }
                    }

                    // 用户标注层（手绘标注）
                    Item {
                        height: parent.height
                        width: userRow.width
                        Row {
                            id: userRow
                            spacing: 6
                            anchors.verticalCenter: parent.verticalCenter
                            Image {
                                anchors.verticalCenter: parent.verticalCenter
                                source: root.showUserLayer ? "qrc:/images/eye.png" : "qrc:/images/eyeclose.png"
                                width: 16
                                height: 16
                                fillMode: Image.PreserveAspectFit
                                opacity: root.showUserLayer ? 1.0 : 0.5
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: qsTr("用户标注层")
                                font.pixelSize: 12
                                font.family: "Alibaba PuHuiTi 3.0"
                                color: root.showUserLayer ? "#FFFFFF" : "#78787A"
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.showUserLayer = !root.showUserLayer
                        }
                    }
                }
            }

            Rectangle {
                id: historyTabs
                anchors.top: topNameBar.bottom
                anchors.left: parent.left
                anchors.right: parent.right
                // 暂时隐藏历史查看器的三个分类标签，保留 historyViewTab
                // 状态及其内容切换逻辑，方便后续重新启用。
                height: 0
                visible: false
                color: "#232323"
                z: 20

                Row {
                    anchors.left: parent.left
                    anchors.leftMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    Repeater {
                        model: [qsTr("原始视频"), qsTr("分析结果"), qsTr("大师镜头")]
                        delegate: Item {
                            width: tabLabel.implicitWidth + 28
                            height: historyTabs.height
                            Text {
                                id: tabLabel
                                anchors.centerIn: parent
                                text: modelData
                                font.pixelSize: 13
                                font.family: "Alibaba PuHuiTi 3.0"
                                color: root.library.historyViewTab === index ? "#3C7EFF" : "#8A8A8A"
                            }
                            Rectangle {
                                width: 1
                                height: 14
                                color: "#424244"
                                anchors.left: parent.left
                                anchors.verticalCenter: parent.verticalCenter
                                visible: index > 0
                            }
                            Rectangle {
                                height: 2
                                width: tabLabel.implicitWidth
                                color: "#3C7EFF"
                                anchors.horizontalCenter: tabLabel.horizontalCenter
                                anchors.bottom: parent.bottom
                                visible: root.library.historyViewTab === index
                            }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.library.historyViewTab = index
                            }
                        }
                    }
                }
            }

            // 中间视频画面区域
            Item {
                id: videoCanvasArea
                anchors.top: historyTabs.visible ? historyTabs.bottom : topNameBar.bottom
                anchors.bottom: bottomControlBar.top
                anchors.left: parent.left
                anchors.right: parent.right

                VideoOutput {
                    id: videoOutput
                    anchors.fill: parent
                    anchors.margins: 4
                    source: player
                    fillMode: VideoOutput.PreserveAspectFit
                    visible: videoFrame.hasVideoSource && !(root.library &&
                             root.library.activeHistoryVideoPath.length > 0 &&
                             (root.library.historyLoading || root.library.historyViewTab === 2))
                }

                // WMF can clear its paused video surface after a source change.
                // Keep an FFmpeg-decoded first-frame image underneath playback
                // until the user starts the video.
                Image {
                    id: firstFramePreview
                    anchors.fill: videoOutput
                    fillMode: Image.PreserveAspectFit
                    asynchronous: true
                    cache: true
                    smooth: true
                    source: root.currentFirstFramePreviewUrl
                    visible: videoFrame.hasVideoSource && source !== "" &&
                             player.playbackState !== MediaPlayer.PlayingState &&
                             player.position <= 100 && !(root.library && root.library.historyLoading) &&
                             !(root.library && root.library.activeHistoryVideoPath.length > 0 &&
                               root.library.historyViewTab === 2)
                    z: 1
                }

                Rectangle {
                    anchors.fill: parent
                    z: 10
                    visible: root.library && root.library.historyLoading
                    color: "#CC111111"
                    Column {
                        anchors.centerIn: parent
                        spacing: 14
                        BusyIndicator {
                            width: 42
                            height: 42
                            running: parent.parent.visible
                            anchors.horizontalCenter: parent.horizontalCenter
                        }
                        Text {
                            text: qsTr("正在加载历史分析标注…")
                            color: "#E6E6E6"
                            font.pixelSize: 14
                            font.family: "Alibaba PuHuiTi 3.0"
                            anchors.horizontalCenter: parent.horizontalCenter
                        }
                    }
                }

                // 分割结果叠加层：按播放进度在所有分割图间均匀切换
                Image {
                    id: segOverlay
                    anchors.fill: videoOutput
                    fillMode: Image.PreserveAspectFit
                    opacity: 0.5
                    asynchronous: true
                    cache: true
                    smooth: true

                    property var frames: root.library ? root.library.currentFrames : []
                    property int frameCount: frames ? frames.length : 0
                    property int frameIndex: {
                        if (frameCount <= 0) return 0
                        var analysis = root.library ? root.library.currentAnalysis : null
                        var times = analysis ? analysis.timestampsMs : null
                        if (times && times.length === frameCount) {
                            var targetMs = root.library.activePositionMs
                            var low = 0
                            var high = frameCount - 1
                            while (low < high) {
                                var mid = Math.floor((low + high + 1) / 2)
                                if (Number(times[mid]) <= targetMs) low = mid
                                else high = mid - 1
                            }
                            return low
                        }
                        if (player.duration <= 0) return 0
                        return Math.min(frameCount - 1,
                                        Math.max(0, Math.floor(player.position / player.duration * frameCount)))
                    }
                    onFrameIndexChanged: {
                        if (root.library) root.library.activeFrameIndex = frameIndex
                    }

                    visible: videoFrame.hasVideoSource && frameCount > 0 && root.showAiLayer &&
                             !(root.library && root.library.activeHistoryVideoPath.length > 0 &&
                               root.library.historyViewTab !== 1)
                    source: frameCount > 0 ? frames[frameIndex] : ""
                    z: 1
                }

                // 标注涂画层：分析完成并开启标注后，可按当前颜色自由绘制
                // 标注与每一张分割图（帧）绑定，切换分割图时只显示对应帧的标注
                Canvas {
                    id: annotationCanvas
                    anchors.fill: parent
                    visible: videoFrame.hasVideoSource && root.showUserLayer &&
                             !(root.library && root.library.activeHistoryVideoPath.length > 0 &&
                               root.library.historyViewTab !== 1)
                    z: 2

                    // 按帧索引存储笔画：{ frameIndex: [ { color, width, points:[{x,y}] }, ... ] }
                    property var strokesByFrame: ({})
                    // 标注绑定视频本地路径，切换视频时先保存旧路径再恢复新路径。
                    property string loadedAnnotationPath: ""
                    // 当前正在绘制的笔画
                    property var current: null
                    property int currentStrokeFrame: 0
                    property bool eraserMode: false
                    property real eraserWidth: root.eraserSizeValues[root.eraserSizeIndex]
                    property int nextAnnotationOrder: 1
                    // 当前分割图帧索引（跟随播放进度）
                    property int currentFrame: segOverlay.frameIndex

                    Component.onDestruction: flushAnnotations()

                    // 切到另一张分割图时，丢弃未完成笔画并重绘对应帧标注
                    onCurrentFrameChanged: {
                        // Keep a stroke if playback or a seek changes frames
                        // while the pointer is down; store it on its start frame.
                        if (current) finishCurrentStroke()
                        requestPaint()
                    }

                    Timer {
                        id: annotationSaveTimer
                        interval: 250
                        repeat: false
                        onTriggered: annotationCanvas.flushAnnotations()
                    }

                    function framesStrokes() {
                        return strokesByFrame[currentFrame] || []
                    }

                    function drawStroke(ctx, st) {
                        if (!st || !st.points || st.points.length === 0)
                            return
                        ctx.globalCompositeOperation = st.erase ? "destination-out" : "source-over"
                        ctx.strokeStyle = st.erase ? "#000000" : st.color
                        ctx.lineWidth = st.width
                        ctx.fillStyle = st.erase ? "#000000" : st.color
                        ctx.beginPath()
                        ctx.moveTo(st.points[0].x, st.points[0].y)
                        for (var i = 1; i < st.points.length; i++)
                            ctx.lineTo(st.points[i].x, st.points[i].y)
                        if (st.points.length === 1) {
                            ctx.arc(st.points[0].x, st.points[0].y, st.width / 2, 0, Math.PI * 2)
                            ctx.fill()
                        }
                        ctx.stroke()
                        ctx.globalCompositeOperation = "source-over"
                    }

                    function finishCurrentStroke() {
                        if (!current) return
                        var map = strokesByFrame
                        var key = currentStrokeFrame
                        if (!map[key]) map[key] = []
                        current.order = nextAnnotationOrder++
                        map[key].push(current)
                        strokesByFrame = map
                        current = null
                        scheduleSave()
                    }

                    function clearAll() {
                        strokesByFrame = ({})
                        current = null
                        requestPaint()
                    }

                    function scheduleSave() {
                        if (loadedAnnotationPath.length > 0)
                            annotationSaveTimer.restart()
                    }

                    // 保存归一化坐标，窗口大小变化后标注仍落在原视频位置。
                    function serializedStrokes() {
                        var result = ({})
                        var w = Math.max(1, width)
                        var h = Math.max(1, height)
                        var scale = Math.max(1, Math.min(w, h))
                        for (var frame in strokesByFrame) {
                            var sourceList = strokesByFrame[frame] || []
                            var normalizedList = []
                            for (var i = 0; i < sourceList.length; ++i) {
                                var stroke = sourceList[i]
                                var points = []
                                for (var p = 0; p < stroke.points.length; ++p)
                                    points.push({ x: stroke.points[p].x / w, y: stroke.points[p].y / h })
                                normalizedList.push({
                                    color: stroke.color,
                                    erase: !!stroke.erase,
                                    width: stroke.width / scale,
                                    order: Number(stroke.order) || 0,
                                    points: points
                                })
                            }
                            result[frame] = normalizedList
                        }
                        return JSON.stringify(result)
                    }

                    function flushAnnotations() {
                        annotationSaveTimer.stop()
                        if (loadedAnnotationPath.length === 0 ||
                                typeof fileHelper === "undefined" || !fileHelper)
                            return
                        fileHelper.saveUserAnnotations(loadedAnnotationPath, serializedStrokes())
                    }

                    function loadForVideo(videoPath) {
                        var path = videoPath || ""
                        if (path === loadedAnnotationPath) {
                            requestPaint()
                            return
                        }
                        flushAnnotations()
                        clearAll()
                        loadedAnnotationPath = path
                        if (path.length > 0 && typeof fileHelper !== "undefined" && fileHelper) {
                            var saved = fileHelper.loadUserAnnotations(path)
                            if (saved && saved.length > 0) {
                                try {
                                    var restored = JSON.parse(saved)
                                    var w = Math.max(1, width)
                                    var h = Math.max(1, height)
                                    var scale = Math.max(1, Math.min(w, h))
                                    var maxOrder = 0
                                    for (var frame in restored) {
                                        var list = restored[frame] || []
                                        for (var i = 0; i < list.length; ++i) {
                                            var stroke = list[i]
                                            if (stroke.order === undefined)
                                                stroke.order = ++maxOrder
                                            else
                                                maxOrder = Math.max(maxOrder, Number(stroke.order) || 0)
                                            stroke.width = Number(stroke.width) * scale
                                            for (var p = 0; p < stroke.points.length; ++p) {
                                                stroke.points[p].x = Number(stroke.points[p].x) * w
                                                stroke.points[p].y = Number(stroke.points[p].y) * h
                                            }
                                        }
                                    }
                                    nextAnnotationOrder = maxOrder + 1
                                    strokesByFrame = restored
                                } catch (error) {
                                    console.warn("无法读取用户标注：", error)
                                }
                            }
                        }
                        requestPaint()
                    }

                    function pointSegmentDistance(px, py, ax, ay, bx, by) {
                        var dx = bx - ax
                        var dy = by - ay
                        var lengthSquared = dx * dx + dy * dy
                        if (lengthSquared <= 0.0001)
                            return Math.sqrt((px - ax) * (px - ax) + (py - ay) * (py - ay))
                        var t = Math.max(0, Math.min(1, ((px - ax) * dx + (py - ay) * dy) / lengthSquared))
                        var x = ax + t * dx
                        var y = ay + t * dy
                        return Math.sqrt((px - x) * (px - x) + (py - y) * (py - y))
                    }

                    // Ctrl+Z 删除当前视频中最近完成的一笔（画笔或橡皮擦）。
                    function undoLastOperation() {
                        if (current) finishCurrentStroke()
                        var latestFrame = ""
                        var latestIndex = -1
                        var latestOrder = -1
                        for (var frame in strokesByFrame) {
                            var list = strokesByFrame[frame] || []
                            for (var i = 0; i < list.length; ++i) {
                                var order = Number(list[i].order) || 0
                                if (order > latestOrder) {
                                    latestOrder = order
                                    latestFrame = frame
                                    latestIndex = i
                                }
                            }
                        }
                        if (latestIndex < 0) return
                        var map = strokesByFrame
                        var updated = (map[latestFrame] || []).slice(0)
                        updated.splice(latestIndex, 1)
                        map[latestFrame] = updated
                        strokesByFrame = map
                        requestPaint()
                        scheduleSave()
                    }

                    onPaint: {
                        var ctx = getContext("2d")
                        ctx.reset()
                        ctx.lineCap = "round"
                        ctx.lineJoin = "round"
                        var list = framesStrokes()
                        for (var s = 0; s < list.length; s++)
                            drawStroke(ctx, list[s])
                        drawStroke(ctx, current)
                    }

                    MouseArea {
                        id: annotationMouseArea
                        anchors.fill: parent
                        z: 3
                        enabled: root.annotateMode && videoFrame.hasVideoSource && root.showUserLayer
                        acceptedButtons: Qt.LeftButton
                        hoverEnabled: false
                        cursorShape: annotationCanvas.eraserMode ? Qt.BlankCursor : Qt.CrossCursor
                        onPressed: {
                            if (annotationCanvas.eraserMode) {
                                annotationCanvas.currentStrokeFrame = annotationCanvas.currentFrame
                                annotationCanvas.current = {
                                    erase: true,
                                    width: annotationCanvas.eraserWidth,
                                    points: [{ x: mouse.x, y: mouse.y }]
                                }
                                annotationCanvas.requestPaint()
                                return
                            }
                            annotationCanvas.currentStrokeFrame = annotationCanvas.currentFrame
                            annotationCanvas.current = {
                                color: String(root.currentBrushColor),
                                width: 4,
                                points: [{ x: mouse.x, y: mouse.y }, { x: mouse.x, y: mouse.y }]
                            }
                            annotationCanvas.requestPaint()
                        }
                        onPositionChanged: {
                            if (annotationCanvas.current) {
                                annotationCanvas.current.points.push({ x: mouse.x, y: mouse.y })
                                annotationCanvas.requestPaint()
                            }
                        }
                        onReleased: {
                            annotationCanvas.finishCurrentStroke()
                            annotationCanvas.requestPaint()
                        }
                        onCanceled: {
                            annotationCanvas.finishCurrentStroke()
                            annotationCanvas.requestPaint()
                        }
                    }

                    Rectangle {
                        z: 4
                        width: annotationCanvas.eraserWidth
                        height: width
                        radius: width / 2
                        x: annotationMouseArea.mouseX - width / 2
                        y: annotationMouseArea.mouseY - height / 2
                        color: "#3389B4FF"
                        border.color: "#CC89B4FF"
                        border.width: 1
                        visible: annotationCanvas.eraserMode && annotationMouseArea.containsMouse
                        enabled: false
                    }
                }

                Rectangle {
                    anchors.fill: parent
                    color: "#111111"
                    visible: root.library && root.library.activeHistoryVideoPath.length > 0 &&
                             root.library.historyViewTab === 2
                    z: 5
                }

                // 占位提示
                Rectangle {
                    width: 232
                    height: 232
                    color: "#111111"
                    anchors.centerIn: parent
                    visible: !videoFrame.hasVideoSource
                    Column {
                        anchors.centerIn: parent
                        spacing: 10
                        width: Math.max(emptyImage.width, emptyText.width)
                        Image {
                            id: emptyImage
                            source: "qrc:/images/videoEmpty.png"
                            anchors.horizontalCenter: parent.horizontalCenter
                        }
                        Text {
                            id: emptyText
                            text: qsTr("待上传视频")
                            font.pixelSize: 14
                            font.family: "Alibaba PuHuiTi 3.0"
                            color: "#78787A"
                            anchors.horizontalCenter: parent.horizontalCenter
                        }
                    }
                }
            }

            // 底部时间 + 播放/暂停控制栏
            Rectangle {
                id: bottomControlBar
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                anchors.right: parent.right
                height: root.library && root.library.activeHistoryVideoPath.length > 0 &&
                        root.library.historyViewTab === 2 ? 0 : videoFrame.bottomBarHeight
                color: "#1A1A1A"
                radius: videoFrame.radius
                // 同上：上半部分用直角
                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    height: parent.radius
                    color: parent.color
                }

                // 左侧当前播放时间
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    text: root._formatTime(player.position)
                    font.pixelSize: 12
                    font.family: "Alibaba PuHuiTi 3.0"
                    color: "#7AA2FF"
                }

                // 中间播放/暂停按钮
                Item {
                    id: playPauseBtn
                    width: 32
                    height: 32
                    anchors.centerIn: parent

                    property bool isPlaying: player.playbackState === MediaPlayer.PlayingState
                    onIsPlayingChanged: {
                        if (isPlaying) root.currentFirstFramePreviewUrl = ""
                        else if (root.library && player.position <= 100)
                            root.currentFirstFramePreviewUrl = root.previewUrlByPath[
                                        root.normalizedVideoPath(root.library.currentViewPath)] || ""
                    }

                    Canvas {
                        id: playIcon
                        anchors.centerIn: parent
                        width: 16
                        height: 16
                        visible: !playPauseBtn.isPlaying
                        onPaint: {
                            var ctx = getContext("2d")
                            ctx.reset()
                            ctx.fillStyle = playMouseArea.containsMouse ? "#FFFFFF" : "#E5E7EB"
                            ctx.beginPath()
                            ctx.moveTo(2, 1)
                            ctx.lineTo(14, height / 2)
                            ctx.lineTo(2, height - 1)
                            ctx.closePath()
                            ctx.fill()
                        }
                    }

                    // 监听 hover 状态变化重绘
                    Connections {
                        target: playMouseArea
                        function onContainsMouseChanged() { playIcon.requestPaint() }
                    }

                    Row {
                        anchors.centerIn: parent
                        spacing: 4
                        visible: playPauseBtn.isPlaying
                        Rectangle {
                            width: 4
                            height: 14
                            color: playMouseArea.containsMouse ? "#FFFFFF" : "#E5E7EB"
                            radius: 1
                        }
                        Rectangle {
                            width: 4
                            height: 14
                            color: playMouseArea.containsMouse ? "#FFFFFF" : "#E5E7EB"
                            radius: 1
                        }
                    }

                    MouseArea {
                        id: playMouseArea
                        anchors.fill: parent
                        hoverEnabled: true
                        enabled: videoFrame.hasVideoSource &&
                                 !(root.library && (root.library.historyLoading ||
                                   (root.library.activeHistoryVideoPath.length > 0 &&
                                    root.library.historyViewTab === 2)))
                        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: {
                            if (player.playbackState === MediaPlayer.PlayingState) {
                                player.pause()
                            } else {
                                player.play()
                            }
                        }
                    }
                }

                // 右侧视频总时间
                Text {
                    anchors.right: parent.right
                    anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    text: root._formatTime(player.duration)
                    font.pixelSize: 12
                    font.family: "Alibaba PuHuiTi 3.0"
                    color: "#7AA2FF"
                }
            }
        }
    }

    // 把毫秒格式化为 hh:mm:ss / mm:ss
    function _formatTime(ms) {
        if (!ms || ms < 0) ms = 0
        var totalSec = Math.floor(ms / 1000)
        var h = Math.floor(totalSec / 3600)
        var m = Math.floor((totalSec % 3600) / 60)
        var s = totalSec % 60
        function pad(n) { return n < 10 ? "0" + n : "" + n }
        return pad(h) + ":" + pad(m) + ":" + pad(s)
    }

    Rectangle {
        height: 1
        width: parent.width
        color: "#1E2939"
    }

    Column {
        id: operateCol
        height: 222 - 1
        width: parent.width
        padding: 10
        spacing: 16

        Row {
            height: 32
            width: parent.width - 20
            spacing: 16
            visible: !(root.library && root.library.activeHistoryVideoPath.length > 0 &&
                       root.library.historyViewTab === 2)
            CustomButton {
                iconSource: "qrc:/images/edit.png"
                width: 82
                height: 32
                text: root.annotateMode ? "标注中" : "编辑"
                backgroundColor: root.annotateMode ? "#3C7EFF" : "#29FFFFFF"
                textColor: "#FFFFFF"
                enabled: root.library && root.library.currentAnalyzed
                onClicked: {
                    root.annotateMode = !root.annotateMode
                    annotationCanvas.eraserMode = false
                }
            }
            CustomButton {
                width: 82
                height: 32
                text: annotationCanvas.eraserMode ? "擦除中" : "橡皮擦"
                backgroundColor: annotationCanvas.eraserMode ? "#3C7EFF" : "#29FFFFFF"
                textColor: "#FFFFFF"
                enabled: root.annotateMode && root.library && root.library.currentAnalyzed
                onClicked: annotationCanvas.eraserMode = !annotationCanvas.eraserMode
            }
            Text {
                visible: annotationCanvas.eraserMode
                text: qsTr("橡皮擦粗细")
                font.pixelSize: 12
                font.family: "Alibaba PuHuiTi 3.0"
                color: "#99A1AF"
                anchors.verticalCenter: parent.verticalCenter
            }
            DropdownSelect {
                id: eraserSizeSelect
                visible: annotationCanvas.eraserMode
                width: 108
                height: 32
                anchors.verticalCenter: parent.verticalCenter
                currentIndex: root.eraserSizeIndex
                borderWidth: 1
                borderColor: "#2E2E30"
                alignment: Qt.AlignLeft
                model: root.eraserSizeOptions
                textColor: "#FFFFFF"
                chevronColor: "#9A9A9A"
                popupBackgroundColor: "#2B2B2B"
                popupBorderColor: "#3A3A3A"
                hoverColor: "#22FFFFFF"
                pressedColor: "#33FFFFFF"
                selectedItemColor: "#333C7EFF"
                onSelected: function(index) { root.eraserSizeIndex = index }
            }
            Row {
                visible: !annotationCanvas.eraserMode
                height: parent.height
                spacing: 10
                Text {
                    text: qsTr("选择画笔颜色")
                    font.pixelSize: 12
                    font.family: "Alibaba PuHuiTi 3.0"
                    color: "#99A1AF"
                    anchors.verticalCenter: parent.verticalCenter
                }
                // 工具下拉框：选择背景和器械工具
                DropdownSelect {
                    id: brushToolSelect
                    width: 140
                    height: parent.height
                    anchors.verticalCenter: parent.verticalCenter
                    borderWidth: 1
                    borderColor: "#2E2E30"
                    alignment: Qt.AlignLeft
                    model: root.brushToolNames
                    textColor: "#FFFFFF"
                    chevronColor: "#9A9A9A"
                    popupBackgroundColor: "#2B2B2B"
                    popupBorderColor: "#3A3A3A"
                    hoverColor: "#22FFFFFF"
                    pressedColor: "#33FFFFFF"
                    selectedItemColor: "#333C7EFF"
                    onSelected: function(index, text) {
                        root.brushIndex = index
                        annotationCanvas.eraserMode = false
                    }
                }
                // 颜色选择器：平铺一行色块，与工具下拉框同步
                ColorPickerSelect {
                    id: brushColorSelect
                    anchors.verticalCenter: parent.verticalCenter
                    colors: root.brushToolColors
                    onSelected: function(index) {
                        root.brushIndex = index
                        annotationCanvas.eraserMode = false
                    }
                }
            }
        }

        // 时间轴进度条
        TimelineBar {
            id: timeline
            visible: !(root.library && root.library.activeHistoryVideoPath.length > 0 &&
                       root.library.historyViewTab === 2)
            width: parent.width - 20
            height: 56
            duration: player.duration
            position: player.position
            seekable: player.seekable && player.duration > 0 &&
                      !(root.library && (root.library.historyLoading ||
                        (root.library.activeHistoryVideoPath.length > 0 &&
                         root.library.historyViewTab === 2)))
            onSeekRequested: function(ms) {
                if (player.seekable) player.seek(Math.round(ms))
            }
        }
    }

    Shortcut {
        sequence: "Ctrl+Z"
        context: Qt.WindowShortcut
        enabled: root.annotateMode
        onActivated: annotationCanvas.undoLastOperation()
    }
}
