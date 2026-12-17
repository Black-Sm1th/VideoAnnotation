import QtQuick 2.15
import QtTest 1.2
import "../VideoAnnotation/qml"

Item {
    QtObject {
        id: fileHelper
        property var savedByPath: ({})
        property var savedByResult: ({})
        function importedVideoPaths() { return ["first.mp4", "missing.mp4", "last.mp4"] }
        function setImportedVideoPaths(paths) {}
        function fileExists(path) { return path !== "missing.mp4" }
        function localFileToUrl(path) { return "file:///" + path }
        function fileSizeText(path) { return "1 KB" }
        function probeVideoDuration(path) {}
        function loadTimelineEdits(path) { return savedByPath[path] || "{}" }
        function saveTimelineEdits(path, json) {
            var updated = Object.assign({}, savedByPath)
            updated[path] = json
            savedByPath = updated
            return true
        }
        function resultKey(path, resultDirectory) { return path + "|" + resultDirectory }
        function loadTimelineEditsForResult(path, resultDirectory) {
            var key = resultKey(path, resultDirectory)
            return savedByResult[key] || loadTimelineEdits(path)
        }
        function saveTimelineEditsForResult(path, resultDirectory, json) {
            var updated = Object.assign({}, savedByResult)
            updated[resultKey(path, resultDirectory)] = json
            savedByResult = updated
            return true
        }
    }
    VideoLibrary { id: library }

    TestCase {
        name: "VideoLibrary"
        when: windowShown

        function test_restoreWithoutSelection() {
            compare(library.videos.count, 3)
            compare(library.currentIndex, -1)
            compare(library.currentSource, "")

            library.removeMissingImportedVideos()
            compare(library.videos.count, 2)
            compare(library.currentIndex, -1)
            compare(library.currentSource, "")
            verify(!library.playbackOnSelection)

            library.selectIndex(0)
            compare(library.currentIndex, 0)
            compare(library.currentSource, "file:///first.mp4")
            verify(library.playbackOnSelection)
        }

        function test_historyEditsStayWithTheirAnalysisResult() {
            fileHelper.savedByPath = {}
            fileHelper.savedByResult = {}
            var sourceEdits = { phase: [{ start: 0, end: 1000, value: "2" }] }
            verify(fileHelper.saveTimelineEdits("first.mp4", JSON.stringify(sourceEdits)))
            library.selectIndex(0, false)
            library.activeHistoryVideoPath = "first.mp4"
            library.activeHistoryResultDirectory = "run-one"

            compare(library.timelineEdits.phase[0].value, "2")
            verify(library.saveTimelineData({ phase: [{ start: 0, end: 1000, value: "4" }] }))
            compare(JSON.parse(fileHelper.loadTimelineEdits("first.mp4")).phase[0].value, "2")
            compare(JSON.parse(fileHelper.loadTimelineEditsForResult("first.mp4", "run-one")).phase[0].value, "4")

            library.activeHistoryVideoPath = ""
            library.activeHistoryResultDirectory = ""
            library.selectIndex(0, false)
            compare(library.timelineEdits.phase[0].value, "2")

            library.activeHistoryVideoPath = "first.mp4"
            library.activeHistoryResultDirectory = "run-two"
            compare(library.timelineEdits.phase[0].value, "2")
            library.activeHistoryVideoPath = ""
            library.activeHistoryResultDirectory = ""
            library.currentIndex = -1
            library.playbackOnSelection = false
            library.timelineEdits = {}
        }
    }
}
