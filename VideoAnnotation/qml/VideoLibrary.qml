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
    property bool removingVideos: false
    property string heldCurrentSource: ""
    property string heldCurrentName: ""
    property string heldCurrentPath: ""

    // 当前选中视频的派生属性，便于绑定使用
    readonly property string currentSource:
        removingVideos ? heldCurrentSource : activeHistoryVideoPath.length > 0
            ? ((typeof fileHelper !== "undefined" && fileHelper)
               ? fileHelper.localFileToUrl(activeHistoryVideoPath).toString() : "")
            : (currentIndex >= 0 && currentIndex < videos.count
               ? videos.get(currentIndex).source : "")
    readonly property string currentName:
        removingVideos ? heldCurrentName : activeHistoryVideoPath.length > 0
            ? _basename(activeHistoryVideoPath)
            : (currentIndex >= 0 && currentIndex < videos.count
               ? videos.get(currentIndex).name : "")
    readonly property string currentPath:
        removingVideos ? heldCurrentPath : currentIndex >= 0 && currentIndex < videos.count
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

    readonly property var actionTranslations: ({
        grasp: "抓取", retract: "回缩", dissect: "解剖", coagulate: "凝血",
        clip: "夹闭", cut: "切断", aspirate: "吸引", irrigate: "冲洗", pack: "装袋"
    })
    readonly property var actionChoices: {
        var names = currentAnalysis ? currentAnalysis.actionNames : []
        if (!names || !names.length)
            return ["抓取", "回缩", "凝血", "解剖", "切断", "夹闭", "冲洗", "填塞", "Idle"]
        return names.map(function(name) { return actionTranslations[name] || name })
    }

    readonly property var savedTimelineEdits: {
        if (!currentViewPath) return ({ phase: [], action: [] })
        try {
            var savedJson = activeHistoryVideoPath.length > 0 && activeHistoryResultDirectory.length > 0 &&
                    typeof fileHelper.loadTimelineEditsForResult === "function"
                    ? fileHelper.loadTimelineEditsForResult(currentViewPath, activeHistoryResultDirectory)
                    : fileHelper.loadTimelineEdits(currentViewPath)
            return JSON.parse(savedJson || "{}")
        } catch (error) {
            console.warn("无法读取时间轴标注：", error)
            return ({})
        }
    }
    property var timelineEdits: savedTimelineEdits
    onSavedTimelineEditsChanged: timelineEdits = savedTimelineEdits

    readonly property string customTimelineLabelPrefix: "custom:"
    function timelineChoices(kind) {
        var stored = (timelineEdits.customLabels || {})[kind] || []
        var choices = []
        if (Array.isArray(stored)) {
            stored.forEach(function(label) {
                if (typeof label === "string" && label && choices.indexOf(label) < 0)
                    choices.push(label)
            })
        }
        // Include labels from older annotations that predate the saved label list.
        var edits = timelineEdits[kind] || []
        for (var i = 0; i < edits.length; ++i) {
            var value = String(edits[i].value || "")
            if (value.indexOf(customTimelineLabelPrefix) === 0) {
                var label = value.slice(customTimelineLabelPrefix.length)
                if (label && choices.indexOf(label) < 0) choices.push(label)
            }
        }
        return choices
    }

    function saveTimelineData(updated) {
        if (!currentViewPath) return false
        var json = JSON.stringify(updated)
        var saved = activeHistoryVideoPath.length > 0 && activeHistoryResultDirectory.length > 0 &&
                typeof fileHelper.saveTimelineEditsForResult === "function"
                ? fileHelper.saveTimelineEditsForResult(currentViewPath, activeHistoryResultDirectory, json)
                : fileHelper.saveTimelineEdits(currentViewPath, json)
        if (!saved)
            return false
        timelineEdits = updated
        return true
    }

    function timelineLabel(kind, value) {
        if (!value) return "无标注"
        if (value.indexOf(customTimelineLabelPrefix) === 0)
            return value.slice(customTimelineLabelPrefix.length)
        if (kind === "phase") return "P" + value
        if (kind === "anatomy") return value
        var bits = String(value).split(/\s+/)
        return actionChoices.filter(function(name, i) { return bits[i] === "1" }).join(" / ") || "无动作"
    }

    function currentTimelineLabel(kind) {
        if (!currentAnalysis) return "等待分析"
        return timelineLabel(kind, timelineValue(kind, activeFrameIndex, activePositionMs))
    }

    // 结果帧和时间轴共用边界。相邻帧即使合并为同一片段，单帧编辑仍按原始时间戳定位。
    function frameBoundary(index, count, times, duration) {
        if (index === 0) return 0
        if (index === count) return duration
        return times.length === count ? Math.min(Number(times[index]), duration) : index * duration / count
    }

    function currentFrameRange(duration) {
        if (!currentAnalysis || historyLoading || !(duration > 0)) return null
        var count = currentAnalysis.frames.length
        var index = activeFrameIndex
        if (index < 0 || index >= count) return null
        var times = currentAnalysis.timestampsMs
        var start = frameBoundary(index, count, times, duration)
        var end = frameBoundary(index + 1, count, times, duration)
        if (!(start >= 0 && start < end && end <= duration)) return null
        return { index: index, start: start, end: end }
    }

    function timelineSegments(kind, duration) {
        var data = currentAnalysis
        if (duration <= 0) return []
        var rows = data ? (kind === "phase" ? data.phaseRows : kind === "action" ? data.actionRows : []) : []
        rows = rows || []
        var times = data ? (data.timestampsMs || []) : []
        var segments = []
        var start = 0
        for (var i = 0; i < rows.length; ++i) {
            var end = frameBoundary(i + 1, rows.length, times, duration)
            appendTimelineSegment(segments, start, end, String(rows[i] || ""), false)
            start = end
        }
        segments = overlayTimelineSegments(segments, timelineEdits[kind] || [])
        var cuts = (timelineEdits.splits || []).map(Number).filter(function(cut) {
            return isFinite(cut)
        }).sort(function(a, b) { return a - b })
        var result = []
        var cutIndex = 0
        for (var j = 0; j < segments.length; ++j) {
            var segment = segments[j]
            var from = segment.start
            var splitAtStart = false
            while (cutIndex < cuts.length && cuts[cutIndex] <= from) {
                if (cuts[cutIndex] === from) splitAtStart = true
                ++cutIndex
            }
            while (cutIndex < cuts.length && cuts[cutIndex] < segment.end) {
                var cut = cuts[cutIndex]
                appendDisplayedTimelineSegment(result, from, cut, segment.value, splitAtStart)
                from = cut
                splitAtStart = true
                while (cutIndex < cuts.length && cuts[cutIndex] === cut) ++cutIndex
            }
            appendDisplayedTimelineSegment(result, from, segment.end, segment.value, splitAtStart)
        }
        return result
    }

    // 显示时只按标签和视频分割点划分片段，手动修改的范围单独保存在 timelineEdits 中。
    function appendDisplayedTimelineSegment(list, start, end, value, splitAtStart) {
        if (end <= start) return
        var last = list[list.length - 1]
        if (!splitAtStart && last && last.end === start && last.value === value)
            last.end = end
        else
            list.push({ start: start, end: end, value: value })
    }

    function appendTimelineSegment(list, start, end, value, manual) {
        if (end <= start) return
        var last = list[list.length - 1]
        if (last && last.end === start && last.value === value && last.manual === manual)
            last.end = end
        else
            list.push({ start: start, end: end, value: value, manual: manual })
    }

    // Both inputs are sorted and disjoint. Manual intervals replace the overlapping source.
    function overlayTimelineSegments(base, replacements) {
        var merged = []
        var index = 0
        for (var i = 0; i < replacements.length; ++i) {
            var next = replacements[i]
            while (index < base.length && base[index].end <= next.start) {
                var before = base[index++]
                appendTimelineSegment(merged, before.start, before.end, before.value, before.manual)
            }
            if (index < base.length && base[index].start < next.start) {
                var left = base[index]
                appendTimelineSegment(merged, left.start, next.start, left.value, left.manual)
            }
            appendTimelineSegment(merged, next.start, next.end, next.value, true)
            while (index < base.length && base[index].end <= next.end) ++index
            if (index < base.length && base[index].start < next.end) {
                var right = base[index]
                base[index] = { start: next.end, end: right.end, value: right.value, manual: right.manual }
            }
        }
        while (index < base.length) {
            var tail = base[index++]
            appendTimelineSegment(merged, tail.start, tail.end, tail.value, tail.manual)
        }
        return merged
    }

    function timelineValue(kind, frameIndex, position) {
        var edits = timelineEdits[kind] || []
        var low = 0
        var high = edits.length
        while (low < high) {
            var mid = Math.floor((low + high) / 2)
            if (edits[mid].end <= position) low = mid + 1
            else high = mid
        }
        if (low < edits.length && edits[low].start <= position)
            return edits[low].value
        if (!currentAnalysis) return ""
        var rows = kind === "phase" ? currentAnalysis.phaseRows : kind === "action" ? currentAnalysis.actionRows : []
        return String(rows[frameIndex] || "")
    }

    function saveTimelineRange(kind, start, end, value, copyTo, duration) {
        var updated = Object.assign({}, timelineEdits)
        var kinds = kind === "both" ? ["phase", "action"] : [kind]
        for (var k = 0; k < kinds.length; ++k) {
            var name = kinds[k]
            if (name === "phase" || name === "action") {
                var choices = timelineChoices(name)
                var label = copyTo < 0 ? String(value[name] || "") : ""
                if (label.indexOf(customTimelineLabelPrefix) === 0) {
                    label = label.slice(customTimelineLabelPrefix.length)
                    if (label && choices.indexOf(label) < 0) choices.push(label)
                }
                if (choices.length) {
                    updated.customLabels = Object.assign({}, updated.customLabels || {})
                    updated.customLabels[name] = choices
                }
            }
            var changes = []
            if (copyTo >= 0) {
                var source = timelineSegments(name, duration)
                for (var i = 0; i < source.length; ++i) {
                    var from = Math.max(start, source[i].start)
                    var to = Math.min(end, source[i].end)
                    appendTimelineSegment(changes, copyTo + from - start, copyTo + to - start, source[i].value, true)
                }
            } else {
                appendTimelineSegment(changes, start, end, value[name], true)
            }
            updated[name] = overlayTimelineSegments((updated[name] || []).slice(), changes)
        }
        return saveTimelineData(updated)
    }

    // 保存某个视频的分割帧
    function setFrames(path, frames) {
        if (!path) return
        var m = framesByPath
        m[path] = frames || []
        framesByPath = m
        framesRev += 1
    }

    function setAnalysis(path, frames, timestampsMs, segmentationRows, actionRows, phaseRows, resultDirectory, actionNames, showResults, markImportedVideoAnalyzed) {
        if (!path) return
        if (showResults === undefined) showResults = true
        if (markImportedVideoAnalyzed === undefined) markImportedVideoAnalyzed = true
        var data = {
            frames: frames || [],
            timestampsMs: timestampsMs || [],
            segmentationRows: segmentationRows || [],
            actionRows: actionRows || [],
            phaseRows: phaseRows || [],
            actionNames: actionNames || [],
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
        if (isAnalyzing) removeVideoSelection(path)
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
        removeVideoSelection(path)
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
        var viewingHistory = activeHistoryVideoPath.length > 0
        heldCurrentSource = currentSource
        heldCurrentName = currentName
        heldCurrentPath = currentPath
        removingVideos = true
        var frames = framesByPath
        var analyses = analysisByPath
        for (var i = videos.count - 1; i >= 0; --i) {
            var videoPath = videos.get(i).path
            if (!removeMap[videoPath]) continue
            videos.remove(i)
            if (videoPath !== activeHistoryVideoPath) {
                delete frames[videoPath]
                delete analyses[videoPath]
            }
        }
        framesByPath = frames
        analysisByPath = analyses
        if (removeMap[activeAnalysisPath] && activeAnalysisPath !== activeHistoryVideoPath)
            activeAnalysisPath = ""
        framesRev += 1
        analysisRev += 1
        importedCount = videos.count
        var nextIndex = -1
        if (previousPath) {
            for (var j = 0; j < videos.count; ++j) {
                if (videos.get(j).path === previousPath) { nextIndex = j; break }
            }
        }
        if (!viewingHistory && previousIndex >= 0 && nextIndex < 0 && videos.count > 0)
            nextIndex = Math.min(previousIndex, videos.count - 1)
        if (viewingHistory || (previousPath && !removeMap[previousPath]))
            currentIndex = nextIndex
        else if (nextIndex >= 0) selectIndex(nextIndex)
        else {
            currentIndex = -1
            activeFrameIndex = 0
            activePositionMs = 0
        }
        removingVideos = false
        missingImportedPaths = missingImportedPaths.filter(function(path) { return !removeMap[path] })
        persistImportedVideos()
    }

    function forgetHistoryResult(videoPath, resultDirectory) {
        var path = String(videoPath).replace(/\\/g, "/")
        var cached = analysisByPath[path]
        if (cached && cached.resultDirectory === resultDirectory) {
            var frames = framesByPath
            var analyses = analysisByPath
            delete frames[path]
            delete analyses[path]
            framesByPath = frames
            analysisByPath = analyses
            framesRev += 1
            analysisRev += 1
            if (!isVideoAnalyzing(path)) setVideoAnalysisState(path, false, false)
            if (activeAnalysisPath === path) activeAnalysisPath = ""
        }
        if (activeHistoryResultDirectory === resultDirectory) {
            pendingHistoryPath = ""
            historyLoading = false
            activeHistoryVideoPath = ""
            activeHistoryResultDirectory = ""
            historyViewTab = 1
            activeFrameIndex = 0
            activePositionMs = 0
        }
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

    function selectIndex(idx, shouldPlay) {
        if (idx < 0 || idx >= videos.count) return
        pendingHistoryPath = ""
        historyLoading = false
        playbackOnSelection = shouldPlay === undefined ? true : !!shouldPlay
        activeAnalysisPath = ""
        activeHistoryVideoPath = ""
        activeHistoryResultDirectory = ""
        historyViewTab = 1
        currentIndex = idx
        activeFrameIndex = 0
        activePositionMs = 0
    }

    function openMasterSource(videoPath) {
        if (!videoPath || !fileHelper.fileExists(videoPath)) return false
        var path = String(videoPath).replace(/\\/g, "/")
        for (var i = 0; i < videos.count; ++i) {
            if (String(videos.get(i).path).toLowerCase() === path.toLowerCase()) {
                selectIndex(i, false)
                return true
            }
        }
        pendingHistoryPath = ""
        historyLoading = false
        playbackOnSelection = false
        activeAnalysisPath = ""
        activeHistoryResultDirectory = ""
        historyViewTab = 0
        activeHistoryVideoPath = path
        currentIndex = -1
        activeFrameIndex = 0
        activePositionMs = 0
        return true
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

    function removeVideoSelection(path) {
        var selected = selectedVideoPaths.slice(0)
        var index = selected.indexOf(path)
        if (index >= 0) {
            selected.splice(index, 1)
            selectedVideoPaths = selected
        }
    }

    function selectAllAvailableVideos() {
        var selected = []
        for (var i = 0; i < videos.count; ++i) {
            var video = videos.get(i)
            if (!video.analyzing) selected.push(video.path)
        }
        selectedVideoPaths = selected
    }

    function deleteSelectedVideos() {
        var removable = selectedVideoPaths.filter(function(path) { return !isVideoAnalyzing(path) })
        removeVideoPaths(removable)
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
