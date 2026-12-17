import QtQuick 2.15
import QtQuick.Window 2.15
import QtQuick.Controls 2.15
import QtQuick.Controls 2.15 as QQC2
import QtQml 2.15
import QtQuick.Dialogs 1.3
import "./"
import "./components"

ApplicationWindow {
    id: appWindow
    visible: true
    width: 1920
    height: 1080
    font.family: appFontFamily
    font.pixelSize: 16
    title: qsTr("内镜手术智能感知系统")
    property string activeAnalysisPath: ""
    property string pendingAnalysisPath: ""
    property bool masterViewVisible: false
    property var masterFolders: []
    property var selectedMasterFolder: null

    // 全局共享的视频素材库模型，被左侧列表与中间播放器共用
    VideoLibrary { id: videoLibrary; objectName: "videoLibrary" }

    function refreshMasterFolders() {
        var paths = []
        for (var i = 0; i < videoLibrary.videos.count; ++i)
            paths.push(videoLibrary.videos.get(i).path)
        var history = inferenceController.analysisHistory || []
        for (var j = 0; j < history.length; ++j)
            paths.push(history[j].videoPath)
        masterFolders = fileHelper.masterShotFolders(paths)
        if (selectedMasterFolder) {
            var selectedDirectory = String(selectedMasterFolder.directory).replace(/\\/g, "/").toLowerCase()
            for (var k = 0; k < masterFolders.length; ++k) {
                if (String(masterFolders[k].directory).replace(/\\/g, "/").toLowerCase() === selectedDirectory) {
                    selectedMasterFolder = masterFolders[k]
                    return
                }
            }
            selectedMasterFolder = null
            masterViewVisible = false
        }
    }

    function openMasterFolder(folder) {
        if (folder.videoPath && videoLibrary.isVideoAnalyzing(folder.videoPath)) {
            messageBox.warning(qsTr("该视频正在分析，请完成后查看大师镜头。"))
            return
        }
        // 浏览和播放已保存的片段时，保留主播放器原有的选择和位置。
        videoPlayer.pauseForMasterView()
        selectedMasterFolder = folder
        masterViewVisible = true
    }

    Component.onCompleted: Qt.callLater(refreshMasterFolders)

    Connections {
        target: videoLibrary.videos
        function onCountChanged() { Qt.callLater(appWindow.refreshMasterFolders) }
    }
    Connections {
        target: inferenceController
        function onAnalysisHistoryChanged() { Qt.callLater(appWindow.refreshMasterFolders) }
    }

    Connections {
        target: fileHelper
        function onVideoDurationReady(path, durationMs) {
            videoLibrary.updateDurationByPath(path.replace(/\\/g, "/"), durationMs)
        }
        function onMasterShotSaved(path) { appWindow.refreshMasterFolders() }
        function onMasterClipSaved(path) { appWindow.refreshMasterFolders() }
    }

    Timer {
        interval: 350
        running: true
        repeat: false
        onTriggered: {
            if (videoLibrary.missingImportedPaths.length > 0)
                missingImportedVideosDialog.open()
        }
    }

    QQC2.Dialog {
        id: missingImportedVideosDialog
        title: qsTr("找不到已导入的视频")
        modal: true
        x: Math.round((appWindow.width - width) / 2)
        y: Math.round((appWindow.height - height) / 2)
        width: 560
        header: DialogHeader { titleText: missingImportedVideosDialog.title }
        footer: DialogFooter {
            acceptText: qsTr("删除记录")
            rejectText: qsTr("保留")
            onAccepted: {
                videoLibrary.removeMissingImportedVideos()
                missingImportedVideosDialog.accept()
            }
            onRejected: missingImportedVideosDialog.reject()
        }
        background: Rectangle { color: "#2A2A2B"; radius: 6; border.color: "#414143" }
        contentItem: Column {
            spacing: 10
            Label {
                width: parent.width
                wrapMode: Text.WordWrap
                color: "#E6E6E6"
                text: qsTr("有 %1 个已导入视频当前无法找到。保留记录后，可在文件恢复或移动回原位置后继续使用；删除只会移除素材库记录，不会删除磁盘上的文件。")
                          .arg(videoLibrary.missingImportedPaths.length)
            }
            Label {
                width: parent.width
                height: 100
                text: videoLibrary.missingImportedPaths.map(function(path) {
                    return String(path).split(/[\\/]/).pop()
                }).join("\n")
                wrapMode: Text.WrapAnywhere
                elide: Text.ElideRight
                maximumLineCount: 5
                color: "#9A9A9A"
            }
        }
    }

    // 由 Qt 后端异步抽帧、运行模型并加载结果。
    function analyzeCurrentVideo() {
        if (!videoLibrary || videoLibrary.currentIndex < 0) {
            messageBox.warning(qsTr("请先选择要分析的视频"))
            return
        }
        pendingAnalysisPath = videoLibrary.currentPath
        if (videoLibrary.isVideoAnalyzing(pendingAnalysisPath)) {
            messageBox.warning(qsTr("该视频已经在分析中"))
            return
        }
        frameRateField.text = Number(inferenceController.frameRate).toString()
        frameRateDialog.open()
    }

    function startAnalysisWithFrameRate() {
        var frameRate = Number(frameRateField.text)
        if (!isFinite(frameRate) || frameRate < 0.001 || frameRate > 60) {
            messageBox.warning(qsTr("抽帧率请输入 0.001 到 60 之间的数字（帧/秒）"))
            return
        }
        inferenceController.frameRate = frameRate
        frameRateDialog.close()
        var videoPath = pendingAnalysisPath
        if (!videoPath || !fileHelper.fileExists(videoPath)) {
            messageBox.warning(qsTr("所选视频不存在，请重新选择视频"))
            return
        }
        videoLibrary.setVideoAnalysisState(videoPath, true, null)
        if (inferenceController.start(videoPath)) {
            updateAnalysisOverlay()
        } else {
            videoLibrary.setVideoAnalysisState(videoPath, false, null)
            updateAnalysisOverlay()
        }
    }

    function updateAnalysisOverlay() {
        var path = videoLibrary.currentViewPath
        if (path && videoLibrary.isVideoAnalyzing(path)) {
            var status = videoLibrary.videoAnalysisStatus(path)
            if (loadingDialog.visible)
                loadingDialog.updateMessage(status)
            else
                loadingDialog.show(status)
        } else if (loadingDialog.visible) {
            loadingDialog.hide()
        }
    }

    Connections {
        target: inferenceController
        function onHistoryCleanupFailed(directory) {
            messageBox.warning(qsTr("历史记录已移除，但部分分析文件未能清理：%1").arg(directory), 15000)
        }
        function onTaskStatusChanged(videoPath, status) {
            videoLibrary.setAnalysisStatus(videoPath, status)
            if (videoPath === videoLibrary.currentViewPath)
                appWindow.updateAnalysisOverlay()
        }
        function onInferenceSucceeded(videoPath, frameUrls, timestampsMs, segmentationRows, actionRows, phaseRows, resultDirectory, actionNames) {
            if (actionRows && actionRows.length > 0 && phaseRows && phaseRows.length > 0) {
                videoLibrary.setAnalysis(videoPath, frameUrls, timestampsMs, segmentationRows,
                                         actionRows, phaseRows, resultDirectory, actionNames,
                                         videoLibrary.currentViewPath === videoPath)
                messageBox.success(qsTr("%1 分析完成，共生成 %2 帧结果")
                                   .arg(videoPath.split(/[\\/]/).pop()).arg(frameUrls.length))
            } else {
                videoLibrary.setVideoAnalysisState(videoPath, false, null)
                messageBox.warning(qsTr("视频帧已抽取，但模型未运行；请检查交付包缺失文件后重新分析。"), 10000)
            }
            if (appWindow.activeAnalysisPath === videoPath)
                appWindow.activeAnalysisPath = ""
            appWindow.updateAnalysisOverlay()
        }
        function onExistingAnalysisLoaded(videoPath, frameUrls, timestampsMs, segmentationRows, actionRows, phaseRows, resultDirectory, actionNames) {
            var loadedPath = videoPath.replace(/\\/g, "/").toLowerCase()
            if (!videoLibrary.pendingHistoryPath ||
                    videoLibrary.pendingHistoryPath.toLowerCase() !== loadedPath ||
                    videoLibrary.activeHistoryVideoPath.toLowerCase() !== loadedPath)
                return
            videoLibrary.pendingHistoryPath = ""
            videoLibrary.setAnalysis(videoPath, frameUrls, timestampsMs, segmentationRows,
                                     actionRows, phaseRows, resultDirectory, actionNames, true, false)
            videoLibrary.historyLoading = false
        }
        function onAnalysisLoadFailed(errorMessage) {
            if (!videoLibrary.pendingHistoryPath) return
            videoLibrary.pendingHistoryPath = ""
            videoLibrary.historyLoading = false
            videoLibrary.activeHistoryVideoPath = ""
            videoLibrary.activeHistoryResultDirectory = ""
            messageBox.warning(errorMessage, 8000)
        }
        function onInferenceFailed(errorMessage) {
            appWindow.updateAnalysisOverlay()
            messageBox.error(errorMessage, 15000)
        }
        function onInferenceTaskFailed(videoPath, errorMessage) {
            videoLibrary.setVideoAnalysisState(videoPath, false, null)
            appWindow.updateAnalysisOverlay()
            messageBox.error(videoPath ? videoPath.split(/[\\/]/).pop() + ":\n" + errorMessage
                                       : errorMessage, 15000)
        }
        function onInferenceTaskPreviewReady(videoPath, resultDirectory, previewUrl, frameCount, summary) {
            videoLibrary.setVideoAnalysisState(videoPath, false, null)
            appWindow.updateAnalysisOverlay()
            messageBox.warning(videoPath.split(/[\\/]/).pop() + ": " + summary +
                               qsTr("（共 %1 帧）").arg(frameCount), 10000)
        }
        function onResultFolderReady(resultDirectory, previewUrl, frameCount, summary) {
            loadingDialog.hide()
            resultPreviewDialog.resultDirectory = resultDirectory
            resultPreviewDialog.previewUrl = previewUrl
            resultPreviewDialog.frameCount = frameCount
            resultPreviewDialog.summary = summary
            resultPreviewDialog.open()
            fileHelper.openDir(resultDirectory)
        }
        function onDiagnosticPathChanged() {
            if (inferenceController.diagnosticPath)
                fileHelper.openDir(inferenceController.diagnosticPath)
        }
    }

    AnchoredPopup {
        id: frameRateDialog
        objectName: "frameRateDialog"
        centered: true
        title: qsTr("设置视频分割帧率")
        modal: true
        preferredWidth: 430
        header: DialogHeader { titleText: frameRateDialog.title }
        footer: DialogFooter {
            onAccepted: frameRateDialog.accept()
            onRejected: frameRateDialog.reject()
        }
        background: Rectangle {
            color: "#2A2A2B"
            radius: 6
            border.color: "#414143"
            border.width: 1
        }
        onAccepted: appWindow.startAnalysisWithFrameRate()
        body: Column {
            width: frameRateDialog.availableWidth
            spacing: 12
            Label {
                width: parent.width
                wrapMode: Text.WordWrap
                color: "#E6E6E6"
                text: qsTr("设置每秒从视频抽取多少帧。1 表示每秒 1 帧，0.2 表示每 5 秒 1 帧。最高 60 帧/秒，实际抽帧不会超过源视频帧率。帧率越高，模型处理时间和磁盘占用越大。")
            }
            Row {
                width: parent.width
                spacing: 10
                Label {
                    text: qsTr("抽帧率（帧/秒）")
                    color: "#E6E6E6"
                    anchors.verticalCenter: parent.verticalCenter
                }
                QQC2.TextField {
                    id: frameRateField
                    width: 120
                    selectByMouse: true
                    horizontalAlignment: TextInput.AlignHCenter
                    color: "#E6E6E6"
                    placeholderTextColor: "#888888"
                    background: Rectangle { color: "#202021"; radius: 6; border.color: "#4A4A4C" }
                    validator: DoubleValidator {
                        bottom: 0.001
                        top: 60.0
                        decimals: 3
                        notation: DoubleValidator.StandardNotation
                    }
                    onAccepted: appWindow.startAnalysisWithFrameRate()
                }
            }
        }
    }
    FileDialog {
        id: pythonDialog
        title: qsTr("选择 Python 环境的 python.exe")
        selectExisting: true
        nameFilters: [qsTr("Python executable (python.exe)")]
        onAccepted: inferenceController.pythonExecutable = fileHelper.urlToLocalFile(fileUrl)
    }
    FileDialog {
        id: ffmpegDialog
        title: qsTr("选择 ffmpeg.exe 或 ffprobe.exe")
        selectExisting: true
        nameFilters: [qsTr("FFmpeg executables (ffmpeg.exe ffprobe.exe)")]
        property string targetExecutable: "ffmpeg"
        onAccepted: {
            if (targetExecutable === "ffprobe")
                inferenceController.ffprobeExecutable = fileHelper.urlToLocalFile(fileUrl)
            else
                inferenceController.ffmpegExecutable = fileHelper.urlToLocalFile(fileUrl)
        }
    }

    AnchoredPopup {
        id: modelSettingsDialog
        title: qsTr("推理环境设置")
        modal: true
        anchorItem: settingsButton
        preferredWidth: 640
        horizontalAlignment: Qt.AlignRight
        header: DialogHeader { titleText: modelSettingsDialog.title }
        footer: DialogFooter {
            onAccepted: modelSettingsDialog.accept()
            onRejected: modelSettingsDialog.reject()
        }
        background: Rectangle { color: "#2A2A2B"; radius: 6; border.color: "#414143" }
        body: Item {
            width: modelSettingsDialog.availableWidth
            implicitHeight: Math.max(230, settingsColumn.implicitHeight + 36)
            Column {
                id: settingsColumn
                anchors.fill: parent
                anchors.margins: 18
                spacing: 12
                Label {
                    width: parent.width
                    wrapMode: Text.WordWrap
                    color: "#C8C8C8"
                    text: qsTr("模型随程序一同分发并自动加载。Python 推理环境与 FFmpeg 可在这里配置。")
                }
                Row {
                    width: parent.width
                    spacing: 8
                    TextField {
                        id: pythonField
                        width: parent.width - browsePythonButton.width - 8
                        text: inferenceController.pythonExecutable
                        placeholderText: qsTr("python 或 python.exe 的完整路径")
                        color: "#E6E6E6"
                        placeholderTextColor: "#888888"
                        background: Rectangle { color: "#202021"; radius: 6; border.color: "#4A4A4C" }
                        onTextEdited: inferenceController.pythonExecutable = text
                    }
                    CustomButton {
                        id: browsePythonButton
                        buttonHeight: pythonField.height
                        fontSize: 15
                        text: qsTr("浏览…")
                        onClicked: pythonDialog.open()
                    }
                }
                Row {
                    width: parent.width
                    spacing: 8
                    TextField {
                        id: ffmpegField
                        width: parent.width - browseFfmpegButton.width - 8
                        text: inferenceController.ffmpegExecutable
                        placeholderText: qsTr("ffmpeg 或 ffmpeg.exe 的完整路径")
                        color: "#E6E6E6"
                        placeholderTextColor: "#888888"
                        background: Rectangle { color: "#202021"; radius: 6; border.color: "#4A4A4C" }
                        onTextEdited: inferenceController.ffmpegExecutable = text
                    }
                    CustomButton {
                        id: browseFfmpegButton
                        buttonHeight: ffmpegField.height
                        fontSize: 15
                        text: qsTr("浏览…")
                        onClicked: {
                            ffmpegDialog.targetExecutable = "ffmpeg"
                            ffmpegDialog.open()
                        }
                    }
                }
                Row {
                    width: parent.width
                    spacing: 8
                    TextField {
                        id: ffprobeField
                        width: parent.width - browseFfprobeButton.width - 8
                        text: inferenceController.ffprobeExecutable
                        placeholderText: qsTr("ffprobe 或 ffprobe.exe 的完整路径")
                        color: "#E6E6E6"
                        placeholderTextColor: "#888888"
                        background: Rectangle { color: "#202021"; radius: 6; border.color: "#4A4A4C" }
                        onTextEdited: inferenceController.ffprobeExecutable = text
                    }
                    CustomButton {
                        id: browseFfprobeButton
                        buttonHeight: ffprobeField.height
                        fontSize: 15
                        text: qsTr("浏览…")
                        onClicked: {
                            ffmpegDialog.targetExecutable = "ffprobe"
                            ffmpegDialog.open()
                        }
                    }
                }
            }
        }
    }

    QQC2.Dialog {
        id: resultPreviewDialog
        title: qsTr("视频帧处理结果")
        modal: true
        x: Math.round((appWindow.width - width) / 2)
        y: Math.round((appWindow.height - height) / 2)
        width: 720
        header: DialogHeader { titleText: resultPreviewDialog.title }
        footer: DialogFooter {
            showReject: false
            onAccepted: resultPreviewDialog.accept()
        }
        background: Rectangle { color: "#2A2A2B"; radius: 6; border.color: "#414143" }
        property string resultDirectory: ""
        property string previewUrl: ""
        property int frameCount: 0
        property string summary: ""
        contentItem: Item {
            implicitWidth: 680
            implicitHeight: 560
            Column {
                anchors.fill: parent
                anchors.margins: 18
                spacing: 12
                Label {
                    id: resultSummaryLabel
                    width: parent.width
                    wrapMode: Text.WrapAnywhere
                    color: "#E6E6E6"
                    text: resultPreviewDialog.summary + qsTr("。共 %1 帧。输出目录：%2")
                              .arg(resultPreviewDialog.frameCount)
                              .arg(resultPreviewDialog.resultDirectory)
                }
                Rectangle {
                    width: parent.width
                    height: Math.max(260, parent.height - resultSummaryLabel.implicitHeight - 68)
                    color: "#202021"
                    Image {
                        anchors.fill: parent
                        anchors.margins: 8
                        source: resultPreviewDialog.previewUrl
                        fillMode: Image.PreserveAspectFit
                        asynchronous: true
                    }
                }
                CustomButton {
                    buttonHeight: 32
                    fontSize: 15
                    text: qsTr("打开输出文件夹")
                    onClicked: fileHelper.openDir(resultPreviewDialog.resultDirectory)
                }
            }
        }
    }

    Connections {
        target: inferenceController
        function onPythonExecutableChanged() { pythonField.text = inferenceController.pythonExecutable }
        function onFfmpegExecutableChanged() { ffmpegField.text = inferenceController.ffmpegExecutable }
        function onFfprobeExecutableChanged() { ffprobeField.text = inferenceController.ffprobeExecutable }
    }

    Rectangle{
        id: topBar
        height: 64
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        color: "#111111"
        Row{
            width: parent.width
            height: parent.height
            leftPadding: 16
            rightPadding: 16
            spacing: 10
            Image{
                source: "qrc:/images/titileIcon.png"
                anchors.verticalCenter: parent.verticalCenter
            }
            Label {
                id: titleLabel
                text: qsTr("内镜手术智能感知系统")
                font.pixelSize: 22
                font.weight: Font.Bold
                color: "#FFFFFF"
                anchors.verticalCenter: parent.verticalCenter
            }
        }
        CustomButton {
            id: settingsButton
            anchors.right: parent.right
            anchors.rightMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            width: 112
            height: 34
            text: qsTr("运行设置")
            fontSize: 15
            backgroundColor: "#252525"
            borderColor: "#666666"
            borderWidth: 1
            onClicked: modelSettingsDialog.open()
        }
    }
    Rectangle{
        id: leftPanel
        color: "#232323"
        anchors.left: parent.left
        anchors.top: topBar.bottom
        anchors.bottom: parent.bottom
        width: 320
        Column{
            width: parent.width
            height: parent.height
            VideoMaterialList {
                width: parent.width
                height: parent.height * 2 / 3
                library: videoLibrary
                onAnalyzeRequested: appWindow.analyzeCurrentVideo()
                onVideoOpened: appWindow.masterViewVisible = false
            }
            Rectangle{
                width: parent.width
                height: 1
                color: "#0A0A0A"
            }
            Item {
                height: parent.height * 1 / 3 - 1
                width: parent.width
                property int activeTab: 0
                Row {
                    id: libraryTabs
                    width: parent.width
                    height: 50
                    Repeater {
                        objectName: "libraryTabsRepeater"
                        model: [qsTr("历史记录"), qsTr("大师镜头")]
                        delegate: Item {
                            objectName: index === 0 ? "historyTab" : "masterTab"
                            width: libraryTabs.width / 2
                            height: libraryTabs.height
                            Text {
                                anchors.centerIn: parent
                                text: modelData
                                color: index === libraryTabs.parent.activeTab ? "#5792FF" : "#AAAAAA"
                                font.pixelSize: 17
                                font.bold: index === libraryTabs.parent.activeTab
                            }
                            Rectangle {
                                anchors.bottom: parent.bottom
                                anchors.horizontalCenter: parent.horizontalCenter
                                width: 76; height: 2; color: "#3C7EFF"
                                visible: index === libraryTabs.parent.activeTab
                            }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    libraryTabs.parent.activeTab = index
                                    if (index === 1) appWindow.refreshMasterFolders()
                                }
                            }
                        }
                    }
                }
                HistoryList {
                    anchors.top: libraryTabs.bottom
                    height: parent.height - libraryTabs.height
                    width: parent.width
                    visible: parent.activeTab === 0
                    showTitle: false
                    library: videoLibrary
                    onDeletionFailed: messageBox.error(message, 15000)
                    onHistoryOpened: appWindow.masterViewVisible = false
                }
                ScrollView {
                    id: masterFolderScroll
                    anchors.top: libraryTabs.bottom
                    anchors.bottom: parent.bottom
                    width: parent.width
                    visible: parent.activeTab === 1
                    clip: true
                    leftPadding: 16; rightPadding: 16; bottomPadding: 12
                    ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                    ScrollBar.vertical.policy: ScrollBar.AsNeeded
                    Column {
                        width: masterFolderScroll.availableWidth
                        spacing: 7
                        Repeater {
                            objectName: "masterFoldersRepeater"
                            model: appWindow.masterFolders
                            delegate: Rectangle {
                                id: masterFolderItem
                                objectName: "masterFolderItem"
                                property var entry: modelData
                                width: parent.width; height: 68; radius: 7
                                color: folderMouse.containsMouse ? "#303030" : "#1A1A1A"
                                border.width: appWindow.selectedMasterFolder && appWindow.masterViewVisible &&
                                              appWindow.selectedMasterFolder.directory === entry.directory ? 1 : 0
                                border.color: "#3C7EFF"
                                Column {
                                    anchors.left: parent.left; anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.leftMargin: 12; anchors.rightMargin: 25
                                    spacing: 5
                                    Text {
                                        width: parent.width; text: masterFolderItem.entry.name
                                        color: "#FFFFFF"; font.pixelSize: 15; font.bold: true
                                        elide: Text.ElideMiddle
                                    }
                                    Text {
                                        text: qsTr("医生保存 %1").arg(masterFolderItem.entry.count)
                                        color: "#999999"; font.pixelSize: 13
                                    }
                                }
                                Text {
                                    anchors.right: parent.right; anchors.rightMargin: 10
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "›"; color: "#888888"; font.pixelSize: 22
                                }
                                MouseArea {
                                    id: folderMouse; anchors.fill: parent; hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: appWindow.openMasterFolder(masterFolderItem.entry)
                                }
                            }
                        }
                        Label {
                            width: parent.width
                            visible: appWindow.masterFolders.length === 0
                            text: qsTr("暂无大师镜头")
                            horizontalAlignment: Text.AlignHCenter
                            topPadding: 14; color: "#80FFFFFF"; font.pixelSize: 16
                        }
                    }
                }
            }
        }
    }
    Rectangle{
        id: rightPanel
        color: "#232323"
        anchors.right: parent.right
        anchors.top: topBar.bottom
        anchors.bottom: parent.bottom
        width: 320
        OperationInfo {
            anchors.fill: parent
            library: appWindow.masterViewVisible ? null : videoLibrary
            onEditFrameRequested: function(kind, anchor) { videoPlayer.editCurrentFrame(kind, anchor) }
        }
    }
    Rectangle{
        id: midPanel
        color: "#0A0A0A"
        anchors.left: leftPanel.right
        anchors.right: rightPanel.left
        anchors.top: topBar.bottom
        anchors.bottom: parent.bottom
        VideoPlayer {
            id: videoPlayer
            anchors.fill: parent
            visible: !appWindow.masterViewVisible
            library: videoLibrary
        }
        MasterShotView {
            objectName: "masterShotView"
            anchors.fill: parent
            visible: appWindow.masterViewVisible
            folder: appWindow.selectedMasterFolder
            onBackRequested: appWindow.masterViewVisible = false
            onItemsChangedOnDisk: appWindow.refreshMasterFolders()
            onOperationFailed: messageBox.error(message, 8000)
            onLocateRequested: function(item) {
                if (!appWindow.selectedMasterFolder || !appWindow.selectedMasterFolder.videoPath ||
                        !fileHelper.fileExists(appWindow.selectedMasterFolder.videoPath)) {
                    messageBox.warning(qsTr("找不到原视频，无法定位。仍可在大师镜头中查看已保存的文件。"))
                    return
                }
                if (item.startMs < 0) {
                    messageBox.warning(qsTr("该文件没有可用的原视频时间信息。"))
                    return
                }
                videoLibrary.openMasterSource(appWindow.selectedMasterFolder.videoPath)
                appWindow.masterViewVisible = false
                videoPlayer.seekToMasterShot(item.startMs)
            }
        }
        LoadingDialog { id: loadingDialog }
        Connections {
            target: videoLibrary
            function onCurrentViewPathChanged() { appWindow.updateAnalysisOverlay() }
            function onAnalysisStatusChanged(path, status) {
                if (path === videoLibrary.currentViewPath)
                    appWindow.updateAnalysisOverlay()
            }
        }
    }
    // VideoPlayerPage {
    //     anchors.fill: parent
    // }

    // 全局提示
    MessageBox { id: messageBox }
}
