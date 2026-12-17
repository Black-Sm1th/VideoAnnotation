import QtQuick 2.15
import QtTest 1.2
import "../VideoAnnotation/qml"

Item {
    width: 800
    height: 600
    QtObject {
        id: fileHelper
        property bool writable: true
        property var savedByPath: ({})
        function importedVideoPaths() { return [] }
        function setImportedVideoPaths(paths) {}
        function localFileToUrl(path) { return "file:///" + path }
        function loadTimelineEdits(path) { return savedByPath[path] || "{}" }
        function saveTimelineEdits(path, json) {
            if (!writable) return false
            var updated = Object.assign({}, savedByPath)
            updated[path] = json
            savedByPath = updated
            return true
        }
    }
    VideoLibrary { id: library }
    TimelineAnnotations { id: tracks; library: library; width: 800; duration: 4000 }
    Item { id: frameButton; x: 670; y: 320; width: 110; height: 32 }

    TestCase {
        name: "FrameAnnotations"
        when: windowShown
        property var popup

        function init() {
            popup = findChild(tracks, "timelineSegmentPopup")
            tracks.y = 0
            frameButton.y = 320
            fileHelper.writable = true
            fileHelper.savedByPath = {}
            library.setAnalysis("sample.mp4", ["a", "b", "c"], ["0", "700", "2300"], [],
                                ["1 0", "1 0", "1 0"], ["2", "2", "2"], "", ["grasp", "retract"])
            library.timelineEdits = {}
            library.activeFrameIndex = 1
            library.activePositionMs = 1100
        }

        function cleanup() {
            popup.close()
            tryCompare(tracks, "editing", false)
        }

        function test_longEditorStaysOutsideButton() {
            library.timelineEdits = { customLabels: { action: ["标签一", "标签二", "标签三", "标签四", "标签五", "标签六", "标签七", "标签八", "标签九", "标签十"] } }
            tracks.editCurrentFrame("action", frameButton)
            tryVerify(function() { return popup.contentItem.contentHeight > popup.availableHeight })
            verify(popup.y >= 0 && popup.y + popup.height <= frameButton.y - 8)
            verify(popup.x + popup.width <= popup.parent.width)
            popup.customOpen = true
            tryVerify(function() { return popup.contentItem.contentY > 0 })
            verify(popup.y + popup.height <= frameButton.y - 8)
            frameButton.y = 240
            verify(popup.y >= frameButton.y + frameButton.height + 8)
            verify(popup.y + popup.height <= popup.parent.height)
        }

        function test_addNoteFollowsButton() {
            var button = findChild(tracks, "addNoteButton")
            popup = findChild(tracks, "timelineNotePopup")
            mouseClick(button)
            tryCompare(popup, "opened", true)
            compare(popup.anchorItem, button)
            verify(popup.y >= button.mapToItem(popup.parent, 0, button.height).y + popup.gap)
            tracks.y = 500
            tryVerify(function() { return popup.y + popup.height <= button.mapToItem(popup.parent, 0, 0).y - popup.gap })
        }

        function test_boundaries() {
            library.activeFrameIndex = 0
            compare(library.currentFrameRange(4000), { index: 0, start: 0, end: 700 })
            library.activeFrameIndex = 2
            compare(library.currentFrameRange(4000), { index: 2, start: 2300, end: 4000 })
            compare(library.currentFrameRange(2300), null)
            compare(library.currentFrameRange(0), null)
            library.activeFrameIndex = 3
            compare(library.currentFrameRange(4000), null)
            library.setAnalysis("sample.mp4", ["a", "b", "c"], [], [], [], ["0", "1", "2"])
            library.activeFrameIndex = 1
            compare(library.currentFrameRange(3000), { index: 1, start: 1000, end: 2000 })
            library.setAnalysis("sample.mp4", ["a"], ["0"], [], [], ["0"])
            library.activeFrameIndex = 0
            compare(library.currentFrameRange(4000), { index: 0, start: 0, end: 4000 })
        }

        function test_replaceOnlyThisFrame() {
            library.timelineEdits = { phase: [{ start: 200, end: 3000, value: "3" }],
                                      action: [{ start: 1000, end: 1200, value: "0 1" }],
                                      notes: [{ time: 1100, text: "标记" }], splits: [900] }
            tracks.editCurrentFrame("phase", tracks)
            compare(popup.phase, "3")
            popup.applyLabel("phase", "custom:核对阶段")
            tryCompare(tracks, "editing", false)
            compare(library.timelineValue("phase", 0, 699), "3")
            compare(library.timelineValue("phase", 1, 700), "custom:核对阶段")
            compare(library.timelineValue("phase", 1, 2299), "custom:核对阶段")
            compare(library.timelineValue("phase", 2, 2300), "3")
            compare(library.timelineValue("phase", 2, 3000), "2")
            tracks.editCurrentFrame("action", tracks)
            compare(popup.actionBits, [false, true])
            // A late playback notification must not change the target while editing.
            library.activeFrameIndex = 2
            library.activePositionMs = 2500
            popup.applyLabel("action", "custom:核对动作")
            tryCompare(tracks, "editing", false)
            compare(library.timelineValue("action", 0, 699), "1 0")
            compare(library.timelineValue("action", 1, 700), "custom:核对动作")
            compare(library.timelineValue("action", 1, 2299), "custom:核对动作")
            compare(library.timelineValue("action", 2, 2300), "1 0")
            compare(library.timelineEdits.notes, [{ time: 1100, text: "标记" }])
            compare(library.timelineEdits.splits, [900])
            compare(library.timelineValue("phase", 1, 1100), "custom:核对阶段")
            tracks.editRange("phase", 0, 3000)
            compare(popup.singleFrame, false)
            compare(popup.section, "")
        }

        function test_matchingLabelsMergeAcrossManualAndPredictedRanges() {
            library.setAnalysis("sample.mp4", ["a", "b", "c"], ["0", "700", "2300"], [],
                                ["1 0", "0 1", "1 0"], ["3", "2", "3"], "", ["grasp", "retract"])
            tracks.editCurrentFrame("phase", tracks)
            popup.applyLabel("phase", "3")
            tryCompare(tracks, "editing", false)

            compare(tracks.phaseSegments.length, 1)
            compare(tracks.phaseSegments[0].start, 0)
            compare(tracks.phaseSegments[0].end, 4000)
            compare(tracks.phaseSegments[0].value, "3")
            compare(library.timelineEdits.phase, [{ start: 700, end: 2300, value: "3", manual: true }])

            // Clicking anywhere in the visible segment edits its full range.
            var phaseTrack = findChild(tracks, "timelineTrackInteraction_phase")
            verify(phaseTrack)
            mouseClick(phaseTrack, phaseTrack.width / 2, phaseTrack.height / 2)
            tryCompare(popup, "opened", true)
            compare(popup.start, 0)
            compare(popup.end, 4000)
            popup.applyLabel("phase", "4")
            compare(library.timelineValue("phase", 0, 0), "4")
            compare(library.timelineValue("phase", 2, 3999), "4")
        }

        function test_matchingActionLabelsAndExplicitSplits() {
            library.setAnalysis("sample.mp4", ["a", "b", "c"], ["0", "700", "2300"], [],
                                ["1 0", "0 1", "1 0"], ["3", "2", "3"], "", ["grasp", "retract"])
            verify(library.saveTimelineRange("both", 700, 2300,
                                             { phase: "3", action: "1 0" }, -1, 4000))
            compare(tracks.actionSegments.length, 1)
            compare(library.timelineEdits.action, [{ start: 700, end: 2300, value: "1 0", manual: true }])

            verify(tracks.saveTimelineField("splits", [700, 1100]))
            for (var i = 0; i < 2; ++i) {
                var segments = i ? tracks.actionSegments : tracks.phaseSegments
                compare(segments.length, 3)
                compare(segments.map(function(segment) { return [segment.start, segment.end] }),
                        [[0, 700], [700, 1100], [1100, 4000]])
                for (var j = 0; j < segments.length; ++j)
                    compare(segments[j].value, i ? "1 0" : "3")
            }
            // The same result must be reconstructed from persisted edits.
            library.activeHistoryVideoPath = "other.mp4"
            library.activeHistoryVideoPath = "sample.mp4"
            compare(tracks.phaseSegments.length, 3)
            compare(tracks.actionSegments[2].end, 4000)
            compare(library.timelineValue("phase", 1, 1100), "3")
        }

        function test_copyAndClearAfterMerging() {
            library.setAnalysis("sample.mp4", ["a", "b", "c"], ["0", "700", "2300"], [],
                                ["1 0", "0 1", "1 0"], ["3", "2", "3"], "", ["grasp", "retract"])
            verify(library.saveTimelineRange("phase", 700, 2300, { phase: "3" }, -1, 4000))
            verify(library.saveTimelineRange("phase", 1000, 1500, { phase: "custom:核对" }, -1, 4000))
            verify(library.saveTimelineRange("phase", 500, 2000, {}, 2500, 4000))
            compare(tracks.phaseSegments.map(function(segment) {
                return [segment.start, segment.end, segment.value]
            }), [[0, 1000, "3"], [1000, 1500, "custom:核对"], [1500, 3000, "3"],
                 [3000, 3500, "custom:核对"], [3500, 4000, "3"]])
            verify(library.saveTimelineRange("phase", 1000, 1500, { phase: "" }, -1, 4000))
            compare(tracks.phaseSegments[1].value, "")
            compare(library.timelineValue("phase", 2, 3200), "custom:核对")
            compare(library.timelineChoices("phase"), ["核对"])
        }

        function test_uniformTrackColor_data() {
            return [
                { tag: "phase", kind: "phase", color: [0x94, 0x46, 0x30, 255] },
                { tag: "action", kind: "action", color: [0x35, 0x46, 0x58, 255] }
            ]
        }

        function test_uniformTrackColor(data) {
            library.setAnalysis("sample.mp4", ["a", "b", "c"], ["0", "700", "2300"], [],
                                ["1 0", "0 1", "1 0"], ["3", "2", "3"], "", ["grasp", "retract"])
            verify(library.saveTimelineRange(data.kind, 700, 2300, { phase: "3", action: "1 0" }, -1, 4000))
            var canvas = findChild(tracks, "timelineTrackCanvas_" + data.kind)
            verify(canvas)
            canvas.requestPaint()
            waitForRendering(canvas)
            // Check the corrected frame, both original frames and both former edges.
            var ctx = canvas.getContext("2d")
            var times = [350, 700, 1500, 2300, 3200]
            for (var i = 0; i < times.length; ++i) {
                var x = Math.floor(canvas.width * times[i] / tracks.duration)
                var pixel = ctx.getImageData(x, 4, 1, 1).data
                compare([pixel[0], pixel[1], pixel[2], pixel[3]], data.color, times[i] + " ms")
            }
        }

        function test_saveFailureAndRetry() {
            fileHelper.writable = false
            tracks.editCurrentFrame("phase", tracks)
            popup.applyLabel("phase", "4")
            verify(tracks.editing && popup.error.length > 0)
            compare(library.currentTimelineLabel("phase"), "P2")
            fileHelper.writable = true
            popup.applyLabel("phase", "4")
            tryCompare(tracks, "editing", false)
            compare(library.currentTimelineLabel("phase"), "P4")
        }

        function test_customLabelsCanBeCreatedReusedAndReloaded() {
            compare(library.timelineChoices("phase"), [])
            compare(library.timelineChoices("action"), [])
            verify(!findChild(popup.contentItem, "timelineField_anatomy"))

            var phaseName = "自定义的手术阶段名称超过十二个字符"
            tracks.editCurrentFrame("phase", tracks)
            tryCompare(popup, "opened", true)
            wait(50)
            mouseClick(findChild(popup.contentItem, "addCustomTimelineLabel_phase"))
            var phaseInput = findChild(popup.contentItem, "customTimelineName_phase")
            tryVerify(function() { return phaseInput.visible })
            phaseInput.text = "  " + phaseName + "  "
            mouseClick(findChild(popup.contentItem, "applyCustomTimelineLabel_phase"))
            tryCompare(tracks, "editing", false)
            compare(library.currentTimelineLabel("phase"), phaseName)
            compare(library.timelineChoices("phase"), [phaseName])
            compare(JSON.parse(fileHelper.savedByPath["sample.mp4"]).customLabels.phase, [phaseName])

            tracks.editCurrentFrame("action", tracks)
            tryCompare(popup, "opened", true)
            wait(50)
            mouseClick(findChild(popup.contentItem, "addCustomTimelineLabel_action"))
            var actionInput = findChild(popup.contentItem, "customTimelineName_action")
            tryVerify(function() { return actionInput.visible })
            actionInput.text = "自定义动作"
            mouseClick(findChild(popup.contentItem, "applyCustomTimelineLabel_action"))
            tryCompare(tracks, "editing", false)
            compare(library.currentTimelineLabel("action"), "自定义动作")
            compare(library.timelineChoices("action"), ["自定义动作"])

            // Replacing all uses of a custom label must not remove it from the choices.
            tracks.editCurrentFrame("phase", tracks)
            tryCompare(popup, "opened", true)
            wait(50)
            popup.applyLabel("phase", "4")
            tracks.editCurrentFrame("action", tracks)
            popup.applyLabel("action", "1 0")
            compare(library.timelineChoices("phase"), [phaseName])
            compare(library.timelineChoices("action"), ["自定义动作"])

            library.activeHistoryVideoPath = "other.mp4"
            compare(library.timelineChoices("phase"), [])
            compare(library.timelineChoices("action"), [])
            library.activeHistoryVideoPath = "sample.mp4"
            compare(library.timelineChoices("phase"), [phaseName])
            compare(library.timelineChoices("action"), ["自定义动作"])

            tracks.editCurrentFrame("phase", tracks)
            var phaseChoice = findChild(popup.contentItem, "customTimelineChoice_phase_0")
            verify(phaseChoice && phaseChoice.visible)
            mouseClick(phaseChoice)
            tryCompare(tracks, "editing", false)
            compare(library.currentTimelineLabel("phase"), phaseName)
            compare(library.timelineChoices("phase"), [phaseName])

            tracks.editCurrentFrame("action", tracks)
            tryCompare(popup, "opened", true)
            wait(50)
            var actionChoice = findChild(popup.contentItem, "customTimelineChoice_action_0")
            verify(actionChoice && actionChoice.visible)
            mouseClick(actionChoice)
            tryCompare(tracks, "editing", false)
            compare(library.currentTimelineLabel("action"), "自定义动作")

            tracks.editRange("phase", 0, 3000)
            tryCompare(popup, "opened", true)
            wait(50)
            verify(!findChild(popup.contentItem, "timelineField_anatomy"))
            mouseClick(findChild(popup.contentItem, "timelineFieldButton_phase"))
            tryVerify(function() { return findChild(popup.contentItem, "customTimelineChoice_phase_0").visible })
            mouseClick(findChild(popup.contentItem, "customTimelineChoice_phase_0"))
            compare(library.timelineValue("phase", 0, 100), "custom:" + phaseName)
            compare(library.timelineValue("phase", 2, 2999), "custom:" + phaseName)
        }

        function test_legacyCustomLabelsAndFailedSave() {
            library.timelineEdits = {
                phase: [{ start: 700, end: 2300, value: "custom:旧阶段" }],
                action: [{ start: 700, end: 2300, value: "custom:旧动作" }],
                anatomy: [{ start: 700, end: 2300, value: "custom:旧解剖目标" }]
            }
            compare(library.timelineChoices("phase"), ["旧阶段"])
            compare(library.timelineChoices("action"), ["旧动作"])
            fileHelper.writable = false
            tracks.editCurrentFrame("phase", tracks)
            popup.applyLabel("phase", "custom:保存失败")
            verify(tracks.editing && popup.error.length > 0)
            compare(library.timelineChoices("phase"), ["旧阶段"])
            fileHelper.writable = true
            popup.applyLabel("phase", "4")
            tryCompare(tracks, "editing", false)
            compare(library.timelineChoices("phase"), ["旧阶段"])
            compare(library.timelineChoices("action"), ["旧动作"])
            compare(JSON.parse(fileHelper.savedByPath["sample.mp4"]).anatomy[0].value, "custom:旧解剖目标")
            library.activeHistoryVideoPath = "other.mp4"
            library.activeHistoryVideoPath = "sample.mp4"
            compare(library.timelineChoices("phase"), ["旧阶段"])
            compare(library.timelineChoices("action"), ["旧动作"])
        }
    }
}
