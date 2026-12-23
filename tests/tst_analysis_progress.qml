import QtQuick 2.15
import QtTest 1.2
import "../VideoAnnotation/qml"
import "../VideoAnnotation/qml/components"

Item {
    width: 640
    height: 420

    QtObject {
        id: fileHelper
        function importedVideoPaths() { return ["a.mp4", "b.mp4", "c.mp4"] }
        function setImportedVideoPaths(paths) {}
        function fileExists(path) { return true }
        function fileSizeText(path) { return "1 MB" }
        function localFileToUrl(path) { return "file:///" + path }
        function probeVideoDuration(path) {}
        function loadTimelineEdits(path) { return "{}" }
    }

    VideoLibrary { id: library }
    LoadingDialog { id: overlay; progress: library.currentProgress }

    TestCase {
        name: "AnalysisProgress"
        when: windowShown

        function init() {
            library.selectIndex(0, false)
            library.setVideoAnalysisState("a.mp4", true, null)
            tryCompare(overlay, "visible", true)
        }

        function cleanup() {
            library.setVideoAnalysisState("a.mp4", false, null)
            library.setVideoAnalysisState("b.mp4", false, null)
            tryCompare(overlay, "visible", false)
        }

        function test_switchBetweenJobs() {
            var bar = findChild(overlay, "analysisProgressBar")
            verify(bar.indeterminate)
            library.setAnalysisProgress("a.mp4", "正在分析视频画面", 52, "已分析 525 / 1000 帧")
            verify(!bar.indeterminate)
            compare(bar.value, 52)
            compare(findChild(overlay, "analysisPercent").text, "52%")
            compare(findChild(overlay, "analysisProgressDetail").text, "已分析 525 / 1000 帧")
            library.setVideoAnalysisState("b.mp4", true, null)
            library.setAnalysisProgress("b.mp4", "正在保存分析结果", 98, "已保存 60 / 100 帧")
            compare(bar.value, 52)
            library.selectIndex(1, false)
            compare(bar.value, 98)
            compare(findChild(overlay, "analysisStage").text, "正在保存分析结果")
            library.selectIndex(2, false)
            tryCompare(overlay, "visible", false)
            library.selectIndex(0, false)
            tryCompare(overlay, "visible", true)
            compare(bar.value, 52)
        }

        function test_endAndRetry() {
            library.setAnalysisProgress("a.mp4", "分析完成", 100, "已保存全部 100 帧")
            compare(findChild(overlay, "analysisProgressBar").value, 100)
            library.setVideoAnalysisState("a.mp4", false, true)
            compare(library.currentProgress, null)
            library.setVideoAnalysisState("a.mp4", true, null)
            verify(findChild(overlay, "analysisProgressBar").indeterminate)
            compare(findChild(overlay, "analysisProgressDetail").text, "")
        }
    }
}
