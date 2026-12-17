import QtQuick 2.15
import QtTest 1.2
import "../VideoAnnotation/qml"

Item {
    width: 800
    height: 400

    QtObject {
        id: library
        property string currentViewPath: "sample.mp4"
        property var currentAnalysis: null
        property var timelineEdits: ({})
        property string customTimelineLabelPrefix: "custom:"
        property var actionChoices: []
        function timelineSegments(kind, duration) {
            return currentAnalysis ? [{ start: 0, end: duration, value: "phase" }] : []
        }
        function timelineChoices(kind) { return [] }
        function timelineLabel(kind, value) { return value }
    }

    TimelineAnnotations {
        id: timeline
        width: parent.width
        library: library
        duration: 4000
        seekable: true
    }

    SignalSpy { id: seeks; target: timeline; signalName: "seekRequested" }

    TestCase {
        name: "TimelinePan"
        when: windowShown
        property var viewport
        property var thumbnails
        property var ruler

        function init() {
            viewport = findChild(timeline, "timelineViewport")
            thumbnails = findChild(timeline, "timelineThumbnailInteraction")
            ruler = findChild(timeline, "timelineRuler")
            library.currentViewPath = "sample.mp4"
            library.currentAnalysis = null
            timeline.seekable = true
            viewport.zoom = 1
            viewport.contentX = 0
            seeks.clear()
        }

        function thumbnailY() {
            return thumbnails.mapToItem(viewport, 0, 0).y + thumbnails.height / 2
        }

        function test_thumbnailPanAndClick() {
            viewport.zoom = 2
            var y = thumbnailY()
            mouseDrag(viewport, 500, y, -120, 0, Qt.LeftButton)
            compare(Math.round(viewport.contentX), 120)
            compare(seeks.count, 0)

            mouseClick(viewport, 400, y, Qt.LeftButton)
            compare(seeks.count, 1)
            fuzzyCompare(seeks.signalArguments[0][0], (120 + 400) / viewport.contentWidth * timeline.duration, 1)
        }

        function test_panBoundsAndOtherButtons() {
            viewport.zoom = 2
            var y = ruler.mapToItem(viewport, 0, 0).y + ruler.height / 2
            mouseDrag(viewport, 500, y, -300, 0, Qt.RightButton)
            compare(Math.round(viewport.contentX), 300)
            mouseDrag(viewport, 200, y, 400, 0, Qt.MiddleButton)
            compare(viewport.contentX, 0)
            viewport.contentX = viewport.contentWidth - viewport.width - 20
            mouseDrag(viewport, 500, y, -100, 0, Qt.RightButton)
            compare(viewport.contentX, viewport.contentWidth - viewport.width)
            compare(seeks.count, 0)
        }

        function test_rulerStillSeeks() {
            viewport.zoom = 2
            var y = ruler.mapToItem(viewport, 0, 0).y + ruler.height / 2
            mouseDrag(viewport, 200, y, 100, 0, Qt.LeftButton)
            verify(seeks.count >= 2)
            compare(viewport.contentX, 0)
        }

        function test_segmentSelectionStillWorks() {
            library.currentAnalysis = ({})
            viewport.zoom = 2
            var y = ruler.mapToItem(viewport, 0, 0).y + ruler.height + 3 + 13
            mouseDrag(viewport, 200, y, 100, 0, Qt.LeftButton)
            var popup = findChild(timeline, "timelineSegmentPopup")
            tryCompare(popup, "visible", true)
            fuzzyCompare(popup.start, 200 / viewport.contentWidth * timeline.duration, 1)
            fuzzyCompare(popup.end, 300 / viewport.contentWidth * timeline.duration, 1)
            popup.close()
        }

        function test_wheelStillZooms() {
            var y = thumbnailY()
            mouseWheel(viewport, 400, y, 0, 120)
            verify(viewport.zoom > 1)
            var firstZoom = viewport.zoom
            mouseWheel(viewport, 400, y, 0, 120)
            verify(viewport.zoom > firstZoom)
        }

        function test_scrollBarStillWorks() {
            viewport.zoom = 2
            var bar = findChild(viewport, "timelineScrollBar")
            var y = bar.mapToItem(viewport, 0, bar.height / 2).y
            mouseDrag(viewport, 150, y, 100, 0, Qt.LeftButton)
            verify(viewport.contentX > 0)
            compare(seeks.count, 0)
        }

        function test_unzoomedThumbnailStillSeeks() {
            mouseDrag(viewport, 200, thumbnailY(), 100, 0, Qt.LeftButton)
            verify(seeks.count >= 2)
            compare(viewport.contentX, 0)
        }

        function test_panWhenSeekingUnavailable() {
            timeline.seekable = false
            viewport.zoom = 2
            mouseDrag(viewport, 500, thumbnailY(), -100, 0, Qt.LeftButton)
            compare(Math.round(viewport.contentX), 100)
            compare(seeks.count, 0)
        }
    }
}
