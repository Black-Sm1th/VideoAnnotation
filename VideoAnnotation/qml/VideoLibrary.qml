import QtQuick 2.15

// 视频素材库的共享数据模型，由 main.qml 实例化一次后通过属性
// 注入给 VideoMaterialList / VideoPlayer 等使用方共享。
QtObject {
    id: root

    // 视频列表数据，每一项字段：
    //   name     - 显示名（不含扩展名等修饰前的文件名）
    //   source   - 供 MediaPlayer.source 使用的 file:// URL
    //   path     - 本地路径（用于展示与去重）
    //   sizeText - 文件大小展示文本，未知时为 "--"
    //   timeText - 时长展示文本，未知时为 "--:--"
    property ListModel videos: ListModel {}

    // 当前选中视频在 videos 中的索引；-1 表示未选中
    property int currentIndex: -1

    // 当前选中视频的派生属性，便于绑定使用
    readonly property string currentSource:
        activeHistoryVideoPath.length > 0
            ? ((typeof fileHelper !== "undefined" && fileHelper)
               ? fileHelper.localFileToUrl(activeHistoryVideoPath).toString() : "")
            : (currentIndex >= 0 && currentIndex < videos.count
               ? videos.get(currentIndex).source : "")
    readonly property string currentName:
        activeHistoryVideoPath.length > 0
            ? _basename(activeHistoryVideoPath)
            : (currentIndex >= 0 && currentIndex < videos.count
               ? videos.get(currentIndex).name : "")
    readonly property string currentPath:
        currentIndex >= 0 && currentIndex < videos.count
            ? videos.get(currentIndex).path : ""
    readonly property string currentViewPath:
        activeHistoryVideoPath.length > 0 ? activeHistoryVideoPath : currentPath

    // 本次（自上次清空起）累计导入的视频条数，用于底部统计文案
    property int importedCount: 0
    property var missingImportedPaths: []

    // ---- 一键分析结果（分割叠加帧） ----
    // 以视频本地路径为键，保存该视频对应的分割图 URL 数组
    property var framesByPath: ({})
    // 版本号：framesByPath 内容变化时自增，用于触发 currentFrames 重新求值
    property int framesRev: 0
    // 推理结果按视频路径隔离，避免不同素材之间串帧或串标签。
    property var analysisByPath: ({})
    property int analysisRev: 0
    // Only a history click (or a just-completed analysis) activates overlays.
    // Selecting a library item always returns the player to the source video.
    property string activeAnalysisPath: ""
    property string pendingHistoryPath: ""
    property string activeHistoryVideoPath: ""
    property string activeHistoryResultDirectory: ""
    // History viewer tabs: 0 = source video, 1 = analysis result, 2 = master shot.
    property int historyViewTab: 1
    property bool historyLoading: false
    property bool playbackOnSelection: false
    property int activeFrameIndex: 0
    property int activePositionMs: 0
    // 是否正在分析
    property bool analyzing: false
    property bool selectionMode: false
    property var selectedVideoPaths: []
    property var analysisStatusByPath: ({})

    signal analysisStatusChanged(string path, string status)

    Component.onCompleted: restoreImportedVideos()
    onVideosChanged: persistImportedVideos()

    // 当前视频对应的分割帧（URL 数组），未分析则为空数组
    readonly property var currentFrames: {
        framesRev // 依赖：内容变化时重算
        var activePath = activeAnalysisPath
        var p = currentViewPath
        return (p && activePath === p && framesByPath[p]) ? framesByPath[p] : []
    }
    readonly property var currentAnalysis: {
        analysisRev // dependency for mutations to analysisByPath
        var activePath = activeAnalysisPath
        var p = currentViewPath
        return (p && activePath === p && analysisByPath[p]) ? analysisByPath[p] : null
    }
    // 当前视频是否已完成分析
    readonly property bool currentAnalyzed: currentFrames.length > 0

    // 保存某个视频的分割帧
    function setFrames(path, frames) {
        if (!path) return
        var m = framesByPath
        m[path] = frames || []
        framesByPath = m
        framesRev += 1
    }

    function setAnalysis(path, frames, timestampsMs, segmentationRows, actionRows, phaseRows, resultDirectory, showResults, markImportedVideoAnalyzed) {
        if (!path) return
        if (showResults === undefined) showResults = true
        if (markImportedVideoAnalyzed === undefined) markImportedVideoAnalyzed = true
        var data = {
            frames: frames || [],
            timestampsMs: timestampsMs || [],
            segmentationRows: segmentationRows || [],
            actionRows: actionRows || [],
            phaseRows: phaseRows || [],
            resultDirectory: resultDirectory || ""
        }
        var all = analysisByPath
        all[path] = data
        analysisByPath = all
        analysisRev += 1
        if (showResults) {
            activeAnalysisPath = path
            activeHistoryVideoPath = path
            activeHistoryResultDirectory = resultDirectory || ""
        }
        setFrames(path, data.frames)
        if (markImportedVideoAnalyzed)
            setVideoAnalysisState(path, false, true)
    }

    function setVideoAnalysisState(path, isAnalyzing, hasAnalysis) {
        if (!path) return
        var statuses = analysisStatusByPath
        if (isAnalyzing) statuses[path] = qsTr("正在准备分析…")
        else delete statuses[path]
        analysisStatusByPath = statuses
        analysisStatusChanged(path, isAnalyzing ? statuses[path] : "")
        for (var i = 0; i < videos.count; ++i) {
            if (videos.get(i).path === path) {
                videos.setProperty(i, "analyzing", !!isAnalyzing)
                if (hasAnalysis !== undefined && hasAnalysis !== null)
                    videos.setProperty(i, "analyzed", !!hasAnalysis)
                return
            }
        }
    }

    function setAnalysisStatus(path, status) {
        if (!path) return
        var wasAnalyzing = isVideoAnalyzing(path)
        var statuses = analysisStatusByPath
        statuses[path] = status || qsTr("正在分析…")
        analysisStatusByPath = statuses
        analysisStatusChanged(path, statuses[path])
        if (!wasAnalyzing) {
            for (var i = 0; i < videos.count; ++i) {
                if (videos.get(i).path === path) {
                    videos.setProperty(i, "analyzing", true)
                    break
                }
            }
        }
    }

    function isVideoAnalyzing(path) {
        if (!path) return false
        for (var i = 0; i < videos.count; ++i) {
            if (videos.get(i).path === path) return !!videos.get(i).analyzing
        }
        return false
    }

    function videoAnalysisStatus(path) {
        return path && analysisStatusByPath[path] ? analysisStatusByPath[path] : qsTr("正在分析…")
    }

    function clearLoadedAnalysis(path) {
        if (!path) return
        var frames = framesByPath
        var analyses = analysisByPath
        delete frames[path]
        delete analyses[path]
        framesByPath = frames
        analysisByPath = analyses
        framesRev += 1
        analysisRev += 1
        setVideoAnalysisState(path, false, false)
        if (activeAnalysisPath === path) activeAnalysisPath = ""
        if (activeHistoryVideoPath === path) {
            activeHistoryVideoPath = ""
            activeHistoryResultDirectory = ""
        }
        if (path === currentViewPath) {
            activeFrameIndex = 0
            activePositionMs = 0
        }
    }

    function removeVideoPaths(paths) {
        if (!paths || paths.length === 0) return
        var removeMap = ({})
        for (var p = 0; p < paths.length; ++p) removeMap[paths[p]] = true
        var previousIndex = currentIndex
        var previousPath = currentPath
        var frames = framesByPath
        var analyses = analysisByPath
        for (var i = videos.count - 1; i >= 0; --i) {
            var videoPath = videos.get(i).path
            if (!removeMap[videoPath]) continue
            videos.remove(i)
            delete frames[videoPath]
            delete analyses[videoPath]
        }
        framesByPath = frames
        analysisByPath = analyses
        if (removeMap[activeAnalysisPath]) activeAnalysisPath = ""
        framesRev += 1
        analysisRev += 1
        importedCount = videos.count
        var nextIndex = -1
        if (previousPath) {
            for (var j = 0; j < videos.count; ++j) {
                if (videos.get(j).path === previousPath) { nextIndex = j; break }
            }
        }
        if (nextIndex < 0 && videos.count > 0)
            nextIndex = Math.min(Math.max(previousIndex, 0), videos.count - 1)
        if (nextIndex >= 0) selectIndex(nextIndex)
        else {
            currentIndex = -1
            activeFrameIndex = 0
            activePositionMs = 0
        }
        persistImportedVideos()
    }

    function _basename(path) {
        if (!path) return ""
        var s = String(path).replace(/\\/g, "/")
        var i = s.lastIndexOf("/")
        return i >= 0 ? s.substring(i + 1) : s
    }

    function _hasPath(path) {
        for (var i = 0; i < videos.count; ++i) {
            if (videos.get(i).path === path) return true
        }
        return false
    }

    function persistImportedVideos() {
        if (typeof fileHelper === "undefined" || !fileHelper) return
        var paths = []
        for (var i = 0; i < videos.count; ++i)
            paths.push(videos.get(i).path)
        fileHelper.setImportedVideoPaths(paths)
        importedCount = videos.count
    }

    function restoreImportedVideos() {
        if (typeof fileHelper === "undefined" || !fileHelper) return
        var savedPaths = fileHelper.importedVideoPaths()
        var missing = []
        for (var i = 0; i < savedPaths.length; ++i) {
            var path = String(savedPaths[i]).replace(/\\/g, "/")
            if (_hasPath(path)) continue
            var exists = fileHelper.fileExists(path)
            var url = fileHelper.localFileToUrl(path).toString()
            videos.append({
                name: _basename(path),
                source: url,
                path: path,
                analyzed: false,
                analyzing: false,
                sizeText: exists ? fileHelper.fileSizeText(path) : qsTr("文件不存在"),
                timeText: "--:--"
            })
            if (!exists) missing.push(path)
            else fileHelper.probeVideoDuration(path)
        }
        importedCount = videos.count
        missingImportedPaths = missing
        if (videos.count > 0)
            currentIndex = 0
        persistImportedVideos()
    }

    function removeMissingImportedVideos() {
        var missing = missingImportedPaths.slice(0)
        removeVideoPaths(missing)
        missingImportedPaths = []
    }

    // 添加单个视频（来自 FileDialog 的 url）
    // 返回 true 表示新增成功，false 表示重复
    function addVideoUrl(url) {
        if (!url) return false
        var path = ""
        if (typeof fileHelper !== "undefined" && fileHelper) {
            path = fileHelper.urlToLocalFile(url)
        } else {
            path = String(url).replace(/^file:\/+/, "")
        }
        path = String(path).replace(/\\/g, "/")
        if (!path) return false
        var importedPath = path

        for (var i = 0; i < videos.count; ++i) {
            if (videos.get(i).path === importedPath) {
                if (fileHelper.fileExists(importedPath)) {
                    videos.setProperty(i, "sizeText", fileHelper.fileSizeText(importedPath))
                    fileHelper.probeVideoDuration(importedPath)
                    var missing = missingImportedPaths.slice(0)
                    var missingIndex = missing.indexOf(importedPath)
                    if (missingIndex >= 0) {
                        missing.splice(missingIndex, 1)
                        missingImportedPaths = missing
                    }
                }
                selectIndex(i)
                return false
            }
        }

        videos.append({
            name: _basename(importedPath),
            source: String(url),
            path: importedPath,
            analyzed: false,
            analyzing: false,
            sizeText: (typeof fileHelper !== "undefined" && fileHelper)
                      ? fileHelper.fileSizeText(importedPath) : "--",
            timeText: "--:--"
        })
        if (typeof fileHelper !== "undefined" && fileHelper)
            fileHelper.probeVideoDuration(importedPath)
        selectIndex(videos.count - 1)
        importedCount += 1
        persistImportedVideos()
        return true
    }

    function openHistoryItem(videoPath, resultDirectory) {
        if (!videoPath) return false
        var normalizedPath = String(videoPath).replace(/\\/g, "/")
        if (typeof fileHelper === "undefined" || !fileHelper.fileExists(videoPath))
            return false
        if (typeof inferenceController === "undefined" || !inferenceController)
            return false

        // History entries are analysis runs, not imported-video entries.
        // Open the source directly without adding it to the material library.
        pendingHistoryPath = normalizedPath
        historyLoading = true
        playbackOnSelection = false
        activeHistoryVideoPath = normalizedPath
        activeHistoryResultDirectory = resultDirectory
        historyViewTab = 1
        activeAnalysisPath = ""
        currentIndex = -1
        activeFrameIndex = 0
        activePositionMs = 0
        var started = inferenceController.loadAnalysisResult(normalizedPath, resultDirectory)
        if (!started) {
            pendingHistoryPath = ""
            historyLoading = false
            activeHistoryVideoPath = ""
            activeHistoryResultDirectory = ""
            historyViewTab = 1
        }
        return started
    }

    // 批量添加（FileDialog.fileUrls 为数组）
    function addVideoUrls(urls) {
        if (!urls) return 0
        var added = 0
        for (var i = 0; i < urls.length; ++i) {
            if (addVideoUrl(urls[i])) added += 1
        }
        return added
    }

    function selectIndex(idx) {
        if (idx < 0 || idx >= videos.count) return
        pendingHistoryPath = ""
        historyLoading = false
        playbackOnSelection = true
        activeAnalysisPath = ""
        activeHistoryVideoPath = ""
        activeHistoryResultDirectory = ""
        historyViewTab = 1
        currentIndex = idx
        activeFrameIndex = 0
        activePositionMs = 0
    }

    function removeAll() {
        if (typeof fileHelper !== "undefined" && fileHelper)
            fileHelper.setImportedVideoPaths([])
        videos.clear()
        currentIndex = -1
        importedCount = 0
        framesByPath = ({})
        analysisByPath = ({})
        activeAnalysisPath = ""
        pendingHistoryPath = ""
        activeHistoryVideoPath = ""
        activeHistoryResultDirectory = ""
        framesRev += 1
        analysisRev += 1
        selectionMode = false
        selectedVideoPaths = []
        persistImportedVideos()
    }

    function toggleVideoSelection(path) {
        for (var i = 0; i < videos.count; ++i) {
            if (videos.get(i).path === path && videos.get(i).analyzing)
                return
        }
        var selected = selectedVideoPaths.slice(0)
        var index = selected.indexOf(path)
        if (index >= 0) selected.splice(index, 1)
        else selected.push(path)
        selectedVideoPaths = selected
    }

    function deleteSelectedVideos() {
        removeVideoPaths(selectedVideoPaths)
        selectedVideoPaths = []
        selectionMode = false
        persistImportedVideos()
    }

    function updateDuration(idx, ms) {
        if (idx < 0 || idx >= videos.count) return
        videos.setProperty(idx, "timeText", _formatDuration(ms))
    }

    function updateDurationByPath(path, ms) {
        for (var i = 0; i < videos.count; ++i) {
            if (videos.get(i).path === path) {
                updateDuration(i, ms)
                return
            }
        }
    }

    function _formatDuration(ms) {
        if (!ms || ms < 0) ms = 0
        var totalSec = Math.floor(ms / 1000)
        var h = Math.floor(totalSec / 3600)
        var m = Math.floor((totalSec % 3600) / 60)
        var s = totalSec % 60
        function pad(n) { return n < 10 ? "0" + n : "" + n }
        return (h > 0 ? pad(h) + ":" : "") + pad(m) + ":" + pad(s)
    }
}
