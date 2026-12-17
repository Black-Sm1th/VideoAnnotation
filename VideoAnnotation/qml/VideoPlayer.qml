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

    // 手绘标注颜色对应分割类别。
    readonly property var brushTools: [
        { name: "背景", color: "#6B6B6B" },
        { name: "持针器", color: "#E8492F" },
        { name: "抓钳", color: "#F08A3C" },
        { name: "无损伤钳", color: "#F5A623" },
        { name: "电钩", color: "#EFC93D" },
        { name: "剪刀", color: "#C3D94E" },
        { name: "吸引器", color: "#7DDC4A" },
        { name: "纱布", color: "#F0A0B0" },
        { name: "抓取器", color: "#F53F3F" },
        { name: "双极 bipolar", color: "#FF5C26" },
        { name: "钩 hook", color: "#FF7D00" },
        { name: "剪刀 scissors", color: "#FFAB00" },
        { name: "夹子 clipper", color: "#FFE03C" },
        { name: "冲洗器 irrigator", color: "#C6E83C" },
        { name: "纱布 gauze", color: "#FFB3C6" },
        { name: "胆囊", color: "#AAFF33" },
        { name: "肝脏", color: "#3399FF" },
        { name: "标本袋", color: "#9933FF" }
    ]
    readonly property var allBrushTools: brushTools.concat(library ? library.timelineEdits.customTools || [] : [])
    readonly property var brushToolNames: allBrushTools.map(function(t) { return t.name })
    readonly property var brushToolColors: allBrushTools.map(function(t) { return t.color })
    property int strokeSize: 6

    // 当前选中的画笔工具索引（下拉框与颜色选择器共用，双向同步）
    property int brushIndex: 1
    // 当前画笔颜色
    readonly property color currentBrushColor:
        (brushIndex >= 0 && brushIndex < brushToolColors.length)
            ? brushToolColors[brushIndex] : "#FFFFFF"

    // 是否处于标注（涂画）模式，仅分析完成后可用
    property bool annotateMode: false
    onAnnotateModeChanged: {
        if (annotateMode) {
            playbackRequested = false
            pendingSourceAutoPlay = false
            if (player.playbackState === MediaPlayer.PlayingState)
                player.pause()
        }
    }

    // 图层显隐：AI 标注层（分割叠加图）与用户标注层（手绘）
    property bool showAiLayer: true
    property bool showUserLayer: true
    property bool pendingSourceAutoPlay: false
    property bool playbackRequested: false
    property bool playbackPreparing: false
    property string indexedVideoSource: ""
    property var frameTimes: []
    property int pendingStep: 0
    property var pendingMasterShot: null
    property bool savingMasterShot: false
    property real lastStepTarget: -1
    property real pendingPlaybackPosition: 0
    property real pendingMasterSeek: -1
    property string playbackFallbackRequestedPath: ""
    property var playbackSourcesByPath: ({})
    property string currentFirstFramePreviewUrl: ""
    property var previewUrlByPath: ({})
    property var timelineThumbnails: []
    property string thumbnailRequestKey: ""
    property bool savingClip: false
    property real zoomScale: 1.0
    property real zoomOffsetX: 0
    property real zoomOffsetY: 0

    function resetVideoZoom() {
        zoomScale = 1.0
        zoomOffsetX = 0
        zoomOffsetY = 0
    }

    function clampVideoZoomOffsets() {
        if (zoomScale <= 1.0 || videoCanvasArea.width <= 0 || videoCanvasArea.height <= 0) {
            zoomOffsetX = 0
            zoomOffsetY = 0
            return
        }
        zoomOffsetX = Math.max(videoCanvasArea.width * (1.0 - zoomScale),
                               Math.min(0, zoomOffsetX))
        zoomOffsetY = Math.max(videoCanvasArea.height * (1.0 - zoomScale),
                               Math.min(0, zoomOffsetY))
    }

    function zoomVideoAt(x, y, wheelDelta) {
        if (!videoFrame.hasVideoSource || wheelDelta === 0)
            return
        var nextScale = Math.max(1.0, Math.min(4.0,
            zoomScale * Math.pow(1.15, wheelDelta / 120.0)))
        if (Math.abs(nextScale - zoomScale) < 0.001)
            return
        var ratio = nextScale / zoomScale
        zoomOffsetX = x - (x - zoomOffsetX) * ratio
        zoomOffsetY = y - (y - zoomOffsetY) * ratio
        zoomScale = nextScale
        clampVideoZoomOffsets()
    }

    function normalizedVideoPath(path) {
        return String(path || "").replace(/\\/g, "/").toLowerCase()
    }

    function prepareCurrentVideo() {
        if (Qt.platform.os === "windows" && root.library &&
                root.library.currentSource && root.library.currentViewPath)
            fileHelper.prepareVideoForPlayback(root.library.currentViewPath, false)
    }

    function pauseForMasterView() {
        playbackRequested = false
        pendingSourceAutoPlay = false
        annotateMode = false
        player.pause()
    }

    function seekToMasterShot(positionMs) {
        pauseForMasterView()
        pendingPlaybackPosition = 0
        pendingMasterSeek = Math.max(0, positionMs)
        Qt.callLater(applyMasterSeek)
    }

    function applyMasterSeek() {
        if (pendingMasterSeek < 0 || playbackPreparing || !library || !player.seekable ||
                (player.status !== MediaPlayer.Loaded && player.status !== MediaPlayer.Buffered))
            return
        var path = normalizedVideoPath(library.currentViewPath)
        var expectedSource = playbackSourcesByPath[path] || library.currentSource
        if (String(player.source) !== String(expectedSource)) return
        player.seek(Math.round(pendingMasterSeek))
        pendingMasterSeek = -1
    }

    function requestTimelineThumbnails() {
        if (!root.library || !root.library.currentViewPath || player.duration <= 0) return
        var key = root.normalizedVideoPath(root.library.currentViewPath) + "|" + player.duration
        if (thumbnailRequestKey === key) return
        thumbnailRequestKey = key
        timelineThumbnails = []
        fileHelper.requestTimelineThumbnails(root.library.currentViewPath, player.duration)
    }

    function playWhenReady() {
        if (!root.pendingSourceAutoPlay || root.playbackPreparing || !root.library)
            return
        var path = root.normalizedVideoPath(root.library.currentViewPath)
        var expectedSource = root.playbackSourcesByPath[path] || root.library.currentSource
        if (String(player.source) !== String(expectedSource) ||
                (player.status !== MediaPlayer.Loaded && player.status !== MediaPlayer.Buffered))
            return
        root.pendingSourceAutoPlay = false
        root.currentFirstFramePreviewUrl = ""
        player.play()
    }

    function requestPlaybackFallback(failedPlaybackSource) {
        if (!root.library || !root.library.currentViewPath)
            return
        var originalPathKey = root.normalizedVideoPath(root.library.currentViewPath)
        if (!originalPathKey || root.playbackFallbackRequestedPath === originalPathKey)
            return
        var expectedPlaybackSource = root.playbackSourcesByPath[originalPathKey] || root.library.currentSource
        if (failedPlaybackSource && String(expectedPlaybackSource) !== String(failedPlaybackSource))
            return
        root.playbackFallbackRequestedPath = originalPathKey
        fileHelper.prepareVideoForPlayback(root.library.currentViewPath, true)
    }

    function togglePlayback() {
        if (root.playbackPreparing) {
            root.playbackRequested = !root.playbackRequested
            root.pendingSourceAutoPlay = root.playbackRequested
        } else if (player.playbackState === MediaPlayer.PlayingState) {
            root.playbackRequested = false
            root.pendingSourceAutoPlay = false
            player.pause()
        } else {
            root.playbackRequested = true
            player.play()
        }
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
        onSourceChanged: {
            if (root.pendingMasterShot) {
                root.pendingMasterShot = null
                root.savingMasterShot = false
            }
            root.indexedVideoSource = ""
            root.frameTimes = []
            root.pendingStep = 0
            root.lastStepTarget = -1
        }
        onPlaybackStateChanged: {
            if (playbackState === MediaPlayer.PlayingState) {
                root.pendingStep = 0
                root.lastStepTarget = -1
            }
        }
        onPositionChanged: {
            // 时间轴采用左闭右开区间，停在片尾时仍显示最后一帧的手动标注。
            if (root.library) root.library.activePositionMs = duration > 0 ? Math.min(position, duration - 1) : position
        }

        onStatusChanged: {
            var currentOriginalKey = root.library
                    ? root.normalizedVideoPath(root.library.currentViewPath) : ""
            var expectedPlaybackSource = currentOriginalKey !== ""
                    ? (root.playbackSourcesByPath[currentOriginalKey] || root.library.currentSource) : ""
            if (status === MediaPlayer.InvalidMedia && currentOriginalKey !== "" &&
                    String(expectedPlaybackSource) === String(source))
                root.requestPlaybackFallback(source)
            if ((status === MediaPlayer.Loaded || status === MediaPlayer.Buffered) &&
                    !root.playbackPreparing && root.library &&
                    String(expectedPlaybackSource) === String(source)) {
                root.requestTimelineThumbnails()
                if (root.pendingPlaybackPosition > 0 && player.seekable)
                    player.seek(Math.round(root.pendingPlaybackPosition))
                root.pendingPlaybackPosition = 0
                root.applyMasterSeek()
                root.playWhenReady()
            }
        }

        onSeekableChanged: root.applyMasterSeek()

        onError: {
            if (error !== MediaPlayer.NoError) {
                console.warn("视频加载失败:", source, errorString)
                root.requestPlaybackFallback(source)
            }
        }

        onDurationChanged: {
            // MediaPlayer reports duration 0 briefly while a new source loads.
            // Keep the imported/probed duration until the actual value arrives.
            if (root.library && duration > 0 && !root.playbackPreparing) {
                root.library.updateDurationByPath(root.library.currentViewPath, duration)
                root.requestTimelineThumbnails()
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
            if (root.library.historyViewTab === 2) {
                root.playbackRequested = false
                root.pendingSourceAutoPlay = false
                if (player.playbackState === MediaPlayer.PlayingState)
                    player.pause()
            }
        }
        function onCurrentSourceChanged() {
            if (!root.library) return
            // 切换视频时清空标注并退出标注模式
            root.resetVideoZoom()
            root.annotateMode = false
            root.brushIndex = 1
            root.thumbnailRequestKey = ""
            root.timelineThumbnails = []
            annotationCanvas.loadForVideo(root.library.currentViewPath)
            var shouldPlay = root.library.playbackOnSelection
            root.library.playbackOnSelection = false
            var videoPath = root.library.currentViewPath || ""
            root.playbackFallbackRequestedPath = ""
            root.playbackPreparing = false
            root.playbackRequested = shouldPlay
            root.pendingPlaybackPosition = 0
            root.pendingMasterSeek = -1
            root.currentFirstFramePreviewUrl = previewUrlByPath[root.normalizedVideoPath(videoPath)] || ""
            if (root.library.activeHistoryVideoPath.length > 0)
                root.library.historyViewTab = 1
            player.stop()
            var hasSource = root.library.currentSource && root.library.currentSource.length > 0
            root.pendingSourceAutoPlay = shouldPlay && !root.library.historyLoading && hasSource
            if (!root.pendingSourceAutoPlay && hasSource &&
                    !root.library.historyLoading && videoPath.length > 0) {
                fileHelper.requestVideoPreview(videoPath)
            }
            Qt.callLater(root.playWhenReady)
            Qt.callLater(root.prepareCurrentVideo)
        }
        function onCurrentViewPathChanged() {
            root.resetVideoZoom()
            newToolPopup.close()
            Qt.callLater(root.prepareCurrentVideo)
        }
        function onHistoryLoadingChanged() {
            if (!root.library) return
            if (root.library.historyLoading) {
                player.stop()
                root.pendingSourceAutoPlay = false
                root.playbackRequested = false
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
                if (root.library.historyViewTab !== 2) {
                    root.playbackRequested = true
                    if (root.playbackPreparing)
                        root.pendingSourceAutoPlay = true
                    else
                        player.play()
                }
            }
        }
    }

    Connections {
        target: fileHelper
        function onFrameTimesReady(source, timestampsMs) {
            if (String(source) !== String(player.source) || (!root.pendingStep && !root.pendingMasterShot))
                return
            var direction = root.pendingStep
            root.pendingStep = 0
            var shot = root.pendingMasterShot
            root.pendingMasterShot = null
            if (!timestampsMs.length) {
                if (shot) root.savingMasterShot = false
                messageBox.error(qsTr("无法读取视频逐帧时间戳，请检查 FFprobe 或视频文件。"), 5000)
                return
            }
            root.indexedVideoSource = String(source)
            root.frameTimes = timestampsMs
            if (shot)
                fileHelper.saveMasterShot(shot.videoPath, source, timestampsMs[root.frameIndexAt(shot.position)])
            if (direction)
                root.stepVideoFrame(direction)
        }
        function onMasterShotSaved(path) {
            root.savingMasterShot = false
            messageBox.success(qsTr("大师镜头已保存：%1").arg(path), 7000)
        }
        function onMasterShotFailed(reason) {
            root.savingMasterShot = false
            messageBox.error(qsTr("大师镜头保存失败：%1").arg(reason), 8000)
        }
        function onVideoPlaybackReady(videoPath, playbackUrl) {
            if (!root.library || root.normalizedVideoPath(root.library.currentViewPath) !==
                    root.normalizedVideoPath(videoPath))
                return
            if (String(player.source) === String(playbackUrl)) {
                root.playbackPreparing = false
                root.requestTimelineThumbnails()
                Qt.callLater(root.applyMasterSeek)
                Qt.callLater(root.playWhenReady)
                return
            }
            if (!root.playbackPreparing && root.pendingMasterSeek < 0)
                root.pendingPlaybackPosition = player.position
            root.pendingSourceAutoPlay = root.pendingSourceAutoPlay || root.playbackRequested ||
                    player.playbackState === MediaPlayer.PlayingState
            root.playbackPreparing = false
            var playbackSources = {}
            for (var path in root.playbackSourcesByPath)
                playbackSources[path] = root.playbackSourcesByPath[path]
            playbackSources[root.normalizedVideoPath(videoPath)] = playbackUrl
            root.playbackSourcesByPath = playbackSources
            if (root.pendingSourceAutoPlay)
                root.currentFirstFramePreviewUrl = ""
            Qt.callLater(root.playWhenReady)
        }
        function onVideoPlaybackPreparing(videoPath) {
            if (root.library && root.normalizedVideoPath(root.library.currentViewPath) ===
                    root.normalizedVideoPath(videoPath)) {
                if (!root.playbackPreparing) {
                    if (root.pendingMasterSeek < 0)
                        root.pendingPlaybackPosition = player.position
                    root.playbackRequested = root.playbackRequested || root.pendingSourceAutoPlay ||
                            player.playbackState === MediaPlayer.PlayingState
                    root.pendingSourceAutoPlay = root.playbackRequested
                    root.playbackPreparing = true
                    player.pause()
                }
                messageBox.info(qsTr("正在生成兼容播放的视频，首次打开需要等待…"), 5000)
            }
        }
        function onVideoPlaybackFailed(videoPath, reason) {
            if (root.library && root.normalizedVideoPath(root.library.currentViewPath) ===
                    root.normalizedVideoPath(videoPath)) {
                root.playbackPreparing = false
                root.pendingSourceAutoPlay = false
                messageBox.error(qsTr("视频播放失败：%1").arg(reason), 12000)
            }
        }
        function onVideoPreviewReady(videoPath, previewUrl) {
            var previews = root.previewUrlByPath
            var normalizedPath = root.normalizedVideoPath(videoPath)
            previews[normalizedPath] = previewUrl
            root.previewUrlByPath = previews
            if (root.library && root.normalizedVideoPath(root.library.currentViewPath) === normalizedPath &&
                    player.playbackState !== MediaPlayer.PlayingState && player.position === 0) {
                root.currentFirstFramePreviewUrl = previewUrl
            }
        }
        function onTimelineThumbnailsReady(videoPath, durationMs, urls) {
            if (root.library && durationMs === player.duration &&
                    root.normalizedVideoPath(videoPath) === root.normalizedVideoPath(root.library.currentViewPath))
                root.timelineThumbnails = urls
        }
        function onMasterClipSaved(path) {
            root.savingClip = false
            messageBox.success(qsTr("大师镜头片段已保存：%1").arg(path), 7000)
        }
        function onMasterClipFailed(reason) {
            root.savingClip = false
            messageBox.error(qsTr("大师镜头片段保存失败：%1").arg(reason), 8000)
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
                    font.pixelSize: 14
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

                    CustomButton {
                        height: parent.height; width: 48; fontSize: 14
                        text: "撤销"; visible: root.annotateMode
                        backgroundColor: "transparent"; hoverBackgroundColor: "#15FFFFFF"
                        onClicked: annotationCanvas.undoLastOperation()
                    }
                    CustomButton {
                        height: parent.height; width: 48; fontSize: 14
                        text: "重做"; visible: root.annotateMode
                        enabled: annotationCanvas.redoOperations.length > 0
                        backgroundColor: "transparent"; hoverBackgroundColor: "#15FFFFFF"
                        disabledBackgroundColor: "transparent"; disabledTextColor: "#777777"
                        onClicked: annotationCanvas.redoLastOperation()
                    }

                    CustomButton {
                        height: parent.height
                        text: qsTr("AI标注层")
                        fontSize: 14
                        iconSource: root.showAiLayer ? "qrc:/images/eye.png" : "qrc:/images/eyeclose.png"
                        iconSize: 16
                        iconOpacity: root.showAiLayer ? 1.0 : 0.5
                        iconSpacing: 6
                        backgroundColor: "transparent"
                        hoverBackgroundColor: "#15FFFFFF"
                        pressedBackgroundColor: "#25FFFFFF"
                        textColor: root.showAiLayer ? "#FFFFFF" : "#78787A"
                        onClicked: root.showAiLayer = !root.showAiLayer
                    }

                    CustomButton {
                        height: parent.height
                        text: qsTr("用户标注层")
                        fontSize: 14
                        iconSource: root.showUserLayer ? "qrc:/images/eye.png" : "qrc:/images/eyeclose.png"
                        iconSize: 16
                        iconOpacity: root.showUserLayer ? 1.0 : 0.5
                        iconSpacing: 6
                        backgroundColor: "transparent"
                        hoverBackgroundColor: "#15FFFFFF"
                        pressedBackgroundColor: "#25FFFFFF"
                        textColor: root.showUserLayer ? "#FFFFFF" : "#78787A"
                        onClicked: root.showUserLayer = !root.showUserLayer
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
                                font.pixelSize: 15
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
                clip: true
                onWidthChanged: root.clampVideoZoomOffsets()
                onHeightChanged: root.clampVideoZoomOffsets()

                Item {
                    id: zoomContent
                    x: root.zoomOffsetX
                    y: root.zoomOffsetY
                    width: videoCanvasArea.width
                    height: videoCanvasArea.height
                    scale: root.zoomScale
                    transformOrigin: Item.TopLeft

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
                             player.position === 0 && !(root.library && root.library.historyLoading) &&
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
                            font.pixelSize: 16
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

                    property bool layerEnabled: videoFrame.hasVideoSource && frameCount > 0 && root.showAiLayer &&
                                                !(root.library && (root.library.historyLoading ||
                                                  root.library.historyViewTab !== 1))
                    visible: layerEnabled && !aiCanvas.hasErasure && !annotationCanvas.aiCleared
                    opacity: 0.5
                    source: frameCount > 0 ? frames[frameIndex] : ""
                }

                Canvas {
                    id: aiCanvas
                    anchors.fill: parent
                    z: 1
                    opacity: 0.5
                    property bool hasErasure: {
                        var strokes = annotationCanvas.framesStrokes()
                        return (annotationCanvas.current && annotationCanvas.current.eraseAi) ||
                               strokes.some(function(stroke) { return stroke.eraseAi })
                    }
                    visible: segOverlay.layerEnabled && hasErasure && !annotationCanvas.aiCleared
                    property url frameUrl: visible ? segOverlay.source : ""
                    property url loadedUrl: ""
                    onFrameUrlChanged: {
                        if (String(loadedUrl) !== "") unloadImage(loadedUrl)
                        loadedUrl = frameUrl
                        if (String(frameUrl) !== "") loadImage(frameUrl)
                        requestPaint()
                    }
                    onImageLoaded: requestPaint()
                    Connections {
                        target: segOverlay
                        function onPaintedWidthChanged() { aiCanvas.requestPaint() }
                        function onPaintedHeightChanged() { aiCanvas.requestPaint() }
                    }
                    onPaint: {
                        var ctx = getContext("2d")
                        ctx.reset()
                        ctx.clearRect(0, 0, width, height)
                        if (String(frameUrl) === "" || !isImageLoaded(frameUrl) ||
                                segOverlay.paintedWidth <= 0 || segOverlay.paintedHeight <= 0)
                            return
                        var x = segOverlay.x + (segOverlay.width - segOverlay.paintedWidth) / 2
                        var y = segOverlay.y + (segOverlay.height - segOverlay.paintedHeight) / 2
                        ctx.drawImage(frameUrl, x, y, segOverlay.paintedWidth, segOverlay.paintedHeight)
                        ctx.lineCap = "round"
                        ctx.lineJoin = "round"
                        var strokes = annotationCanvas.framesStrokes()
                        for (var i = 0; i < strokes.length; ++i) {
                            if (strokes[i].eraseAi) annotationCanvas.drawStroke(ctx, strokes[i])
                        }
                        if (annotationCanvas.current && annotationCanvas.current.eraseAi)
                            annotationCanvas.drawStroke(ctx, annotationCanvas.current)
                    }
                }

                // 标注涂画层：分析完成并开启标注后，可按当前颜色自由绘制
                // 标注与每一张分割图（帧）绑定，切换分割图时只显示对应帧的标注
                Canvas {
                    id: annotationCanvas
                    anchors.fill: parent
                    visible: videoFrame.hasVideoSource && (root.showUserLayer || root.annotateMode) &&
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
                    property real eraserWidth: root.strokeSize
                    readonly property bool aiCleared: {
                        var strokes = framesStrokes()
                        var cleared = false
                        for (var i = 0; i < strokes.length; ++i) {
                            if (strokes[i].clearAi !== undefined) cleared = strokes[i].clearAi
                        }
                        return cleared
                    }
                    property int nextAnnotationOrder: 1
                    property var redoOperations: []
                    property bool annotationsDirty: false
                    // 当前分割图帧索引（跟随播放进度）
                    property int currentFrame: segOverlay.frameIndex

                    Component.onDestruction: flushAnnotations()

                    // 切换分割帧时先保存当前笔画，再重绘对应帧标注。
                    onCurrentFrameChanged: {
                        // Keep a stroke if playback or a seek changes frames
                        // while the pointer is down; store it on its start frame.
                        if (current) finishCurrentStroke()
                        repaintLayers()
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

                    function repaintLayers() {
                        requestPaint()
                        aiCanvas.requestPaint()
                    }

                    function normalizedPoint(x, y) {
                        return { x: x / Math.max(1, width), y: y / Math.max(1, height) }
                    }

                    function drawStroke(ctx, st) {
                        if (!st || !st.points || st.points.length === 0)
                            return
                        ctx.globalCompositeOperation = st.erase ? "destination-out" : "source-over"
                        ctx.strokeStyle = st.erase ? "#000000" : st.color
                        ctx.lineWidth = st.width * Math.max(1, Math.min(width, height))
                        ctx.fillStyle = ctx.strokeStyle
                        var x = st.points[0].x * width
                        var y = st.points[0].y * height
                        ctx.beginPath()
                        if (st.points.length === 1) {
                            ctx.arc(x, y, ctx.lineWidth / 2, 0, Math.PI * 2)
                            ctx.fill()
                        } else {
                            ctx.moveTo(x, y)
                            for (var i = 1; i < st.points.length; i++)
                                ctx.lineTo(st.points[i].x * width, st.points[i].y * height)
                            ctx.stroke()
                        }
                        ctx.globalCompositeOperation = "source-over"
                    }

                    function finishCurrentStroke() {
                        if (!current) return
                        var map = Object.assign({}, strokesByFrame)
                        var key = currentStrokeFrame
                        current.order = nextAnnotationOrder++
                        redoOperations = []
                        map[key] = (map[key] || []).concat([current])
                        strokesByFrame = map
                        current = null
                        scheduleSave()
                    }

                    function toggleAiPrediction() {
                        var map = Object.assign({}, strokesByFrame)
                        var key = currentFrame
                        redoOperations = []
                        map[key] = (map[key] || []).concat([{ clearAi: !aiCleared, order: nextAnnotationOrder++ }])
                        strokesByFrame = map
                        repaintLayers()
                        scheduleSave()
                    }

                    function clearAll() {
                        strokesByFrame = ({})
                        redoOperations = []
                        annotationsDirty = false
                        current = null
                        repaintLayers()
                    }

                    function scheduleSave() {
                        annotationsDirty = true
                        if (loadedAnnotationPath.length > 0)
                            annotationSaveTimer.restart()
                    }

                    function flushAnnotations() {
                        if (current) finishCurrentStroke()
                        annotationSaveTimer.stop()
                        if (!annotationsDirty || loadedAnnotationPath.length === 0 ||
                                typeof fileHelper === "undefined" || !fileHelper)
                            return
                        if (fileHelper.saveUserAnnotations(loadedAnnotationPath, JSON.stringify(strokesByFrame)))
                            annotationsDirty = false
                        else
                            messageBox.error(qsTr("无法保存手绘标注，请检查标注目录的权限和可用空间。"))
                    }

                    function loadForVideo(videoPath) {
                        var path = videoPath || ""
                        if (path === loadedAnnotationPath) {
                            repaintLayers()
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
                                    var maxOrder = 0
                                    for (var frame in restored) {
                                        var list = restored[frame] || []
                                        for (var i = 0; i < list.length; ++i) {
                                            var stroke = list[i]
                                            if (stroke.order === undefined)
                                                stroke.order = ++maxOrder
                                            else
                                                maxOrder = Math.max(maxOrder, Number(stroke.order) || 0)
                                        }
                                    }
                                    nextAnnotationOrder = maxOrder + 1
                                    strokesByFrame = restored
                                } catch (error) {
                                    console.warn("无法读取用户标注：", error)
                                }
                            }
                        }
                        repaintLayers()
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
                        var map = Object.assign({}, strokesByFrame)
                        var updated = (map[latestFrame] || []).slice(0)
                        var removed = updated.splice(latestIndex, 1)[0]
                        redoOperations = redoOperations.concat([{ frame: latestFrame, stroke: removed }])
                        map[latestFrame] = updated
                        strokesByFrame = map
                        repaintLayers()
                        scheduleSave()
                    }

                    function redoLastOperation() {
                        if (!redoOperations.length) return
                        var history = redoOperations.slice()
                        var operation = history.pop()
                        var map = Object.assign({}, strokesByFrame)
                        map[operation.frame] = (map[operation.frame] || []).concat([operation.stroke])
                        redoOperations = history
                        strokesByFrame = map
                        repaintLayers()
                        scheduleSave()
                    }

                    onVisibleChanged: repaintLayers()
                    Connections {
                        target: root
                        function onShowUserLayerChanged() { annotationCanvas.repaintLayers() }
                    }

                    onPaint: {
                        var ctx = getContext("2d")
                        ctx.reset()
                        ctx.clearRect(0, 0, width, height)
                        if (!root.showUserLayer) return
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
                        enabled: root.annotateMode && videoFrame.hasVideoSource &&
                                 (annotationCanvas.eraserMode ? (root.showAiLayer || root.showUserLayer) : root.showUserLayer)
                        acceptedButtons: Qt.LeftButton
                        hoverEnabled: annotationCanvas.eraserMode
                        cursorShape: annotationCanvas.eraserMode ? Qt.BlankCursor : Qt.CrossCursor
                        onPressed: {
                            annotationCanvas.currentStrokeFrame = annotationCanvas.currentFrame
                            var erase = annotationCanvas.eraserMode
                            var size = root.strokeSize
                            annotationCanvas.current = {
                                erase: erase,
                                eraseAi: erase,
                                color: erase ? "#000000" : String(root.currentBrushColor),
                                width: size / Math.max(1, Math.min(width, height)),
                                points: [annotationCanvas.normalizedPoint(mouse.x, mouse.y)]
                            }
                            annotationCanvas.repaintLayers()
                        }
                        onPositionChanged: {
                            if (annotationCanvas.current) {
                                annotationCanvas.current.points.push(annotationCanvas.normalizedPoint(mouse.x, mouse.y))
                                annotationCanvas.repaintLayers()
                            }
                        }
                        onReleased: {
                            annotationCanvas.finishCurrentStroke()
                            annotationCanvas.repaintLayers()
                        }
                        onCanceled: {
                            annotationCanvas.finishCurrentStroke()
                            annotationCanvas.repaintLayers()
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
                            font.pixelSize: 16
                            font.family: "Alibaba PuHuiTi 3.0"
                            color: "#78787A"
                            anchors.horizontalCenter: parent.horizontalCenter
                        }
                    }
                }
                }

                Text {
                    anchors.centerIn: parent
                    z: 30
                    visible: root.playbackPreparing
                    text: qsTr("正在转换视频，请稍候…")
                    color: "white"
                    style: Text.Outline
                    styleColor: "black"
                }

                // 滚轮用于缩放；放大后左键拖动画面，标注模式下让左键交给画布。
                MouseArea {
                    anchors.fill: parent
                    z: 20
                    enabled: videoFrame.hasVideoSource
                    acceptedButtons: root.zoomScale > 1.0 && !root.annotateMode
                                     ? Qt.LeftButton : Qt.NoButton
                    property bool panning: false
                    property real panStartX: 0
                    property real panStartY: 0
                    property real panStartOffsetX: 0
                    property real panStartOffsetY: 0
                    cursorShape: panning ? Qt.ClosedHandCursor
                                          : (root.zoomScale > 1.0 && !root.annotateMode
                                             ? Qt.OpenHandCursor : Qt.ArrowCursor)
                    onPressed: {
                        if (root.zoomScale <= 1.0) {
                            mouse.accepted = false
                            return
                        }
                        panning = true
                        panStartX = mouse.x
                        panStartY = mouse.y
                        panStartOffsetX = root.zoomOffsetX
                        panStartOffsetY = root.zoomOffsetY
                    }
                    onPositionChanged: {
                        if (!panning) return
                        root.zoomOffsetX = panStartOffsetX + mouse.x - panStartX
                        root.zoomOffsetY = panStartOffsetY + mouse.y - panStartY
                        root.clampVideoZoomOffsets()
                    }
                    onReleased: panning = false
                    onCanceled: panning = false
                    onWheel: {
                        if (wheel.angleDelta.y !== 0) {
                            root.zoomVideoAt(wheel.x, wheel.y, wheel.angleDelta.y)
                            wheel.accepted = true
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
                    text: root._formatTime(player.position) + "   帧 " +
                          (root.indexedVideoSource === String(player.source) && root.frameTimes.length
                           ? ("0000" + root.frameIndexAt(player.position)).slice(-4)
                           : root.library && root.library.currentFrames.length
                             ? ("0000" + root.library.activeFrameIndex).slice(-4) : "--")
                    font.pixelSize: 14
                    font.family: "Alibaba PuHuiTi 3.0"
                    color: "#E6E6E6"
                }
                CustomButton {
                    width: 26; height: 24
                    anchors.right: playPauseBtn.left
                    anchors.rightMargin: 5
                    anchors.verticalCenter: parent.verticalCenter
                    text: "|‹"
                    fontSize: 17
                    accessibleName: qsTr("上一帧")
                    backgroundColor: "transparent"
                    hoverBackgroundColor: "#323232"
                    disabledBackgroundColor: "transparent"
                    enabled: root.playbackShortcutsEnabled() && player.seekable && player.duration > 0
                    onClicked: root.stepVideoFrame(-1)
                }

                // 中间播放/暂停按钮
                CustomButton {
                    id: playPauseBtn
                    width: 30
                    height: 24
                    anchors.centerIn: parent
                    text: ""
                    accessibleName: isPlaying ? qsTr("暂停") : qsTr("播放")
                    backgroundColor: "#307DF0"
                    hoverBackgroundColor: "#4189F8"
                    pressedBackgroundColor: "#2467CC"
                    buttonRadius: 4
                    disabledBackgroundColor: "transparent"
                    enabled: root.playbackShortcutsEnabled()
                    onClicked: root.togglePlayback()

                    property bool isPlaying: root.playbackPreparing ? root.playbackRequested
                                                                    : player.playbackState === MediaPlayer.PlayingState
                    onIsPlayingChanged: {
                        if (isPlaying) root.currentFirstFramePreviewUrl = ""
                        else if (root.library && player.position === 0)
                            root.currentFirstFramePreviewUrl = root.previewUrlByPath[
                                        root.normalizedVideoPath(root.library.currentViewPath)] || ""
                    }

                    contentItem: Item {

                        Canvas {
                            id: playIcon
                            anchors.centerIn: parent
                            width: 16
                            height: 16
                            visible: !playPauseBtn.isPlaying
                            onPaint: {
                                var ctx = getContext("2d")
                                ctx.reset()
                                ctx.fillStyle = playPauseBtn.hovered ? "#FFFFFF" : "#E5E7EB"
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
                            target: playPauseBtn
                            function onHoveredChanged() { playIcon.requestPaint() }
                        }

                        Row {
                            anchors.centerIn: parent
                            spacing: 4
                            visible: playPauseBtn.isPlaying
                            Rectangle {
                                width: 4
                                height: 14
                                color: playPauseBtn.hovered ? "#FFFFFF" : "#E5E7EB"
                                radius: 1
                            }
                            Rectangle {
                                width: 4
                                height: 14
                                color: playPauseBtn.hovered ? "#FFFFFF" : "#E5E7EB"
                                radius: 1
                            }
                        }

                    }
                }
                CustomButton {
                    width: 26; height: 24
                    anchors.left: playPauseBtn.right
                    anchors.leftMargin: 5
                    anchors.verticalCenter: parent.verticalCenter
                    text: "›|"
                    fontSize: 17
                    accessibleName: qsTr("下一帧")
                    backgroundColor: "transparent"
                    hoverBackgroundColor: "#323232"
                    disabledBackgroundColor: "transparent"
                    enabled: root.playbackShortcutsEnabled() && player.seekable && player.duration > 0
                    onClicked: root.stepVideoFrame(1)
                }

                // 右侧视频总时间
                Text {
                    anchors.right: parent.right
                    anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    text: "帧 " + (root.indexedVideoSource === String(player.source) && root.frameTimes.length
                           ? root.frameTimes.length : root.library && root.library.currentFrames.length
                             ? root.library.currentFrames.length : "--") + "   " + root._formatTime(player.duration)
                    font.pixelSize: 14
                    font.family: "Alibaba PuHuiTi 3.0"
                    color: "#E6E6E6"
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

    function editCurrentFrame(kind, anchor) {
        if (root.playbackPreparing) {
            messageBox.info(qsTr("请等待视频准备完成后再修改结果帧。"))
            return
        }
        timelineAnnotations.editCurrentFrame(kind, anchor)
    }

    function playbackShortcutsEnabled() {
        return root.visible && videoFrame.hasVideoSource && root.library && !timelineAnnotations.editing &&
               !root.library.historyLoading &&
               !(root.library.activeHistoryVideoPath.length > 0 &&
                 root.library.historyViewTab === 2)
    }

    function stepVideoFrame(direction) {
        if (!playbackShortcutsEnabled() || !player.seekable || player.duration <= 0)
            return
        playbackRequested = false
        pendingSourceAutoPlay = false
        if (player.playbackState === MediaPlayer.PlayingState)
            player.pause()

        if (indexedVideoSource !== String(player.source)) {
            if (pendingStep === 0)
                messageBox.info(qsTr("正在读取逐帧时间戳…"), 3000)
            pendingStep = direction
            fileHelper.requestFrameTimes(player.source)
            return
        }

        var position = lastStepTarget >= 0 ? lastStepTarget : player.position
        var index = Math.max(0, Math.min(frameTimes.length - 1, frameIndexAt(position) + direction))
        lastStepTarget = frameTimes[index]
        player.seek(lastStepTarget)
    }

    function frameIndexAt(position) {
        var low = 0
        var high = frameTimes.length
        while (low < high) {
            var mid = Math.floor((low + high) / 2)
            if (frameTimes[mid] <= position) low = mid + 1
            else high = mid
        }
        return Math.max(0, low - 1)
    }

    function captureMasterShot() {
        var position = lastStepTarget >= 0 ? lastStepTarget : player.position
        var videoPath = root.library.currentViewPath
        playbackRequested = false
        pendingSourceAutoPlay = false
        player.pause()
        savingMasterShot = true
        if (indexedVideoSource === String(player.source)) {
            fileHelper.saveMasterShot(videoPath, player.source, frameTimes[frameIndexAt(position)])
        } else {
            pendingMasterShot = { videoPath: videoPath, position: position }
            fileHelper.requestFrameTimes(player.source)
        }
    }

    Rectangle {
        height: 1
        width: parent.width
        color: "#1E2939"
    }

    Column {
        id: operateCol
        width: parent.width
        height: implicitHeight
        spacing: 0

        Rectangle {
            width: parent.width
            height: root.annotateMode ? 40 : 0
            visible: root.annotateMode
            color: "#18212D"
            clip: true
            Flickable {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 10
                contentWidth: editControls.width
                contentHeight: height
                flickableDirection: Flickable.HorizontalFlick
                boundsBehavior: Flickable.StopAtBounds
                clip: true
                Row {
                    id: editControls
                    height: parent.height
                    spacing: 8
                    Text { anchors.verticalCenter: parent.verticalCenter; text: "编辑"; color: "#9DB4CF"; font.pixelSize: 14 }
                    CustomButton {
                        buttonWidth: Math.max(50, implicitContentWidth + 16); buttonHeight: 30; buttonRadius: 4; fontSize: 14
                        anchors.verticalCenter: parent.verticalCenter
                        text: "画笔"
                        backgroundColor: !annotationCanvas.eraserMode ? "#307DF0" : "#111923"
                        onClicked: annotationCanvas.eraserMode = false
                    }
                    CustomButton {
                        buttonWidth: Math.max(58, implicitContentWidth + 16); buttonHeight: 30; buttonRadius: 4; fontSize: 14
                        anchors.verticalCenter: parent.verticalCenter
                        text: "橡皮擦"
                        backgroundColor: annotationCanvas.eraserMode ? "#307DF0" : "#111923"
                        onClicked: annotationCanvas.eraserMode = true
                    }
                    CustomButton {
                        buttonWidth: Math.max(95, implicitContentWidth + 16); buttonHeight: 30; buttonRadius: 4; fontSize: 14
                        anchors.verticalCenter: parent.verticalCenter
                        text: annotationCanvas.aiCleared ? "恢复 AI 预测" : "清除 AI 预测"
                        backgroundColor: "#243349"
                        onClicked: annotationCanvas.toggleAiPrediction()
                    }
                    Text { anchors.verticalCenter: parent.verticalCenter; text: "笔触"; color: "#9DB4CF"; font.pixelSize: 14 }
                    Slider {
                        id: sizeSlider
                        anchors.verticalCenter: parent.verticalCenter
                        width: 104; height: 24
                        from: 1; to: 26; stepSize: 1
                        value: root.strokeSize
                        onMoved: root.strokeSize = Math.round(value)
                        background: Rectangle {
                            x: sizeSlider.leftPadding; y: sizeSlider.height / 2 - height / 2
                            width: sizeSlider.availableWidth; height: 3; radius: 2; color: "#3A4A5E"
                        }
                        handle: Rectangle {
                            x: sizeSlider.leftPadding + sizeSlider.visualPosition * (sizeSlider.availableWidth - width)
                            y: sizeSlider.height / 2 - height / 2
                            width: 12; height: 12; radius: 6; color: "#4D94FF"
                        }
                    }
                    Text { anchors.verticalCenter: parent.verticalCenter; text: root.strokeSize + " px"; color: "#CFE0F7"; font.pixelSize: 14 }
                    Item {
                        width: 26; height: parent.height
                        Rectangle {
                            anchors.centerIn: parent
                            width: root.strokeSize; height: width; radius: width / 2
                            color: root.currentBrushColor
                        }
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: annotationCanvas.eraserMode ? "橡皮擦可同时擦除 AI 预测与医生笔触"
                              : "当前颜色：" + root.brushToolNames[root.brushIndex] + " · " + String(root.currentBrushColor).toUpperCase()
                        color: "#8FA6C4"; font.pixelSize: 14
                    }
                }
            }
        }

        Rectangle {
            width: parent.width
            height: 42
            color: "#1A1A1A"
            visible: !(root.library && root.library.activeHistoryVideoPath.length > 0 && root.library.historyViewTab === 2)
            Flickable {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 10
                contentWidth: toolControls.width
                contentHeight: height
                flickableDirection: Flickable.HorizontalFlick
                boundsBehavior: Flickable.StopAtBounds
                clip: true
                Row {
                    id: toolControls
                    height: parent.height
                    spacing: 5
                    CustomButton {
                        buttonWidth: Math.max(65, implicitContentWidth + 16); buttonHeight: 32; buttonRadius: 4; fontSize: 14
                        anchors.verticalCenter: parent.verticalCenter
                        iconSource: "qrc:/images/edit.png"; iconSize: 12; iconSpacing: 4
                        text: "编辑"
                        backgroundColor: root.annotateMode ? "#1D5CBE" : "#307DF0"
                        enabled: root.library && root.library.currentAnalyzed
                        disabledBackgroundColor: "#303030"; disabledTextColor: "#858585"
                        onClicked: {
                            root.annotateMode = !root.annotateMode
                            if (root.annotateMode) {
                                annotationCanvas.eraserMode = false
                                root.showAiLayer = true
                                root.showUserLayer = true
                            }
                        }
                    }
                    DropdownSelect {
                        id: brushToolSelect
                        width: 180; height: 32; fontSize: 14; dropdownRadius: 4
                        anchors.verticalCenter: parent.verticalCenter
                        visible: root.annotateMode
                        alignment: Qt.AlignLeft; selectLocally: false
                        currentIndex: root.brushIndex
                        currentText: "背景和器械工具"
                        model: root.brushToolNames.concat(["＋ 新增工具"])
                        itemColors: root.brushToolColors
                        onSelected: function(index) {
                            if (index === root.allBrushTools.length) {
                                newToolName.text = ""
                                newToolColor.currentIndex = 0
                                newToolPopup.videoPath = root.library.currentViewPath
                                newToolPopup.open()
                                newToolName.forceActiveFocus()
                            } else {
                                root.brushIndex = index
                                annotationCanvas.eraserMode = false
                            }
                        }
                    }
                    Repeater {
                        model: ["action", "phase"]
                        delegate: SegmentMenuRow {
                            id: frameButton
                            readonly property string kind: modelData
                            objectName: "frameTool_" + kind
                            buttonWidth: 200; buttonHeight: 32
                            anchors.verticalCenter: parent.verticalCenter
                            visible: root.annotateMode
                            enabled: root.library && root.library.currentAnalyzed && !root.library.historyLoading
                            text: kind === "action" ? "动作指令" : "手术阶段"
                            value: root.library ? root.library.currentTimelineLabel(kind) : ""
                            backgroundColor: "#242424"
                            onClicked: root.editCurrentFrame(kind, frameButton)
                        }
                    }
                    CustomButton {
                        buttonWidth: Math.max(145, implicitContentWidth + 16); buttonHeight: 32; buttonRadius: 4; fontSize: 14
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.savingMasterShot ? "正在保存…" : "当前帧存为大师镜头"
                        backgroundColor: "#2B2B2B"; disabledBackgroundColor: "#242424"; disabledTextColor: "#777777"
                        enabled: videoFrame.hasVideoSource && player.duration > 0 && !root.playbackPreparing &&
                                 !root.savingMasterShot && root.library && !root.library.historyLoading
                        onClicked: root.captureMasterShot()
                    }
                    CustomButton {
                        buttonWidth: Math.max(110, implicitContentWidth + 16); buttonHeight: 32; buttonRadius: 4; fontSize: 14
                        anchors.verticalCenter: parent.verticalCenter
                        text: "大师镜头文件夹"; backgroundColor: "#2B2B2B"
                        enabled: videoFrame.hasVideoSource
                        onClicked: {
                            var path = fileHelper.masterShotDirectory(root.library.currentViewPath)
                            if (!path || !fileHelper.openDir(path)) messageBox.error(qsTr("无法打开大师镜头文件夹。"))
                        }
                    }
                }
            }
        }

        TimelineAnnotations {
            id: timelineAnnotations
            objectName: "timelineAnnotations"
            width: parent.width
            visible: videoFrame.hasVideoSource && !(root.library && root.library.activeHistoryVideoPath.length > 0 &&
                                                    root.library.historyViewTab === 2)
            library: root.library
            duration: Math.max(0, player.duration)
            position: player.position
            seekable: player.seekable && player.duration > 0 && !root.playbackPreparing &&
                      root.library && !root.library.historyLoading
            videoName: root.library ? root.library.currentName : ""
            thumbnails: root.timelineThumbnails
            savingClip: root.savingClip
            onEditingChanged: {
                if (editing) {
                    root.pendingSourceAutoPlay = false
                    root.playbackRequested = false
                    root.pendingStep = 0
                    player.pause()
                }
            }
            onSeekRequested: function(ms) {
                root.pendingSourceAutoPlay = false
                root.playbackRequested = false
                root.lastStepTarget = -1
                root.pendingStep = 0
                player.pause()
                if (player.seekable) player.seek(Math.round(ms))
            }
            onClipRequested: function(start, end) {
                if (!root.library || root.savingClip) return
                root.savingClip = true
                fileHelper.saveMasterClip(root.library.currentViewPath, player.source, Math.round(start), Math.round(end))
            }
            onNotification: function(text, error) {
                if (error) messageBox.error(text)
                else messageBox.info(text, 3500)
            }
        }
    }

    AnchoredPopup {
        id: newToolPopup
        anchorItem: brushToolSelect
        preferredWidth: 320
        padding: 12
        focus: true
        modal: true
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        property string videoPath: ""
        background: Rectangle { color: "#1F1F1F"; radius: 7; border.color: "#3B3B3B" }
        function save() {
            if (!root.library || videoPath !== root.library.currentViewPath) { close(); return }
            var name = newToolName.text.trim()
            if (!name) { newToolName.forceActiveFocus(); return }
            if (root.brushToolNames.indexOf(name) >= 0) { messageBox.warning("已存在同名工具"); return }
            var updated = Object.assign({}, root.library.timelineEdits)
            updated.customTools = (updated.customTools || []).concat([{ name: name, color: newToolColor.colors[newToolColor.currentIndex] }])
            if (!root.library.saveTimelineData(updated)) { messageBox.error("无法保存工具，请检查标注目录。"); return }
            root.brushIndex = root.allBrushTools.length - 1
            annotationCanvas.eraserMode = false
            close()
        }
        body: Column {
            width: newToolPopup.availableWidth
            spacing: 8
            Text { text: "新增工具"; color: "#EEEEEE"; font.pixelSize: 16 }
            Text { text: "为新的背景或器械定义名称与颜色"; color: "#999999"; font.pixelSize: 14 }
            SegmentMenuInput { id: newToolName; width: parent.width; maximumLength: 24; placeholderText: "输入工具名称"; onAccepted: newToolPopup.save() }
            ColorPickerSelect {
                id: newToolColor
                colors: ["#E8492F", "#F08A3C", "#F5A623", "#EFC93D", "#C3D94E", "#7DDC4A", "#4D94FF", "#F0A0B0"]
            }
            Row {
                spacing: 8
                anchors.right: parent.right
                CustomButton { buttonWidth: 60; buttonHeight: 32; buttonRadius: 4; fontSize: 14; text: "取消"; backgroundColor: "#303030"; onClicked: newToolPopup.close() }
                CustomButton { buttonWidth: 60; buttonHeight: 32; buttonRadius: 4; fontSize: 14; text: "保存"; onClicked: newToolPopup.save() }
            }
        }
    }

    Shortcut {
        sequence: "Space"
        context: Qt.WindowShortcut
        enabled: root.playbackShortcutsEnabled()
        onActivated: root.togglePlayback()
    }

    Shortcut {
        sequence: "Left"
        context: Qt.WindowShortcut
        enabled: root.playbackShortcutsEnabled() && player.seekable && player.duration > 0
        onActivated: root.stepVideoFrame(-1)
    }

    Shortcut {
        sequence: "Right"
        context: Qt.WindowShortcut
        enabled: root.playbackShortcutsEnabled() && player.seekable && player.duration > 0
        onActivated: root.stepVideoFrame(1)
    }

    Shortcut {
        sequence: "Ctrl+Z"
        context: Qt.WindowShortcut
        enabled: root.annotateMode && !timelineAnnotations.editing
        onActivated: annotationCanvas.undoLastOperation()
    }
    Shortcut {
        sequence: "Ctrl+Shift+Z"
        context: Qt.WindowShortcut
        enabled: root.annotateMode && !timelineAnnotations.editing
        onActivated: annotationCanvas.redoLastOperation()
    }
    Shortcut {
        sequence: "Ctrl+Y"
        context: Qt.WindowShortcut
        enabled: root.annotateMode && !timelineAnnotations.editing
        onActivated: annotationCanvas.redoLastOperation()
    }
}
