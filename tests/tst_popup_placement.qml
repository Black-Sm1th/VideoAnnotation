import QtQuick 2.15
import QtQuick.Window 2.15
import QtTest 1.2
import "../VideoAnnotation/qml/components"

Item {
    width: 640
    height: 400

    Item {
        id: toolbar
        width: parent.width
        height: 32
        DropdownSelect { id: dropdown; x: 12; height: 32 }
        DatePicker { id: calendar; anchors.right: parent.right }
    }

    AnchoredPopup {
        id: confirmation
        modal: true
        anchorItem: dropdown
        header: DialogHeader { titleText: "确认" }
        footer: Item { implicitHeight: 52 }
        body: Item { implicitHeight: 250 }
    }

    TestCase {
        name: "PopupPlacement"
        when: windowShown
        property var popup

        function init() {
            toolbar.y = 200
            dropdown.currentIndex = 0
            dropdown.model = ["一", "二"]
            popup = findChild(dropdown, "dropdownPopup")
        }

        function cleanup() {
            popup.close()
            tryCompare(popup, "visible", false)
            toolbar.Window.window.height = 400
        }

        function checkPosition(button, above) {
            var bounds = button.mapToItem(popup.parent, 0, 0, button.width, button.height)
            verify(popup.height > 0)
            verify(popup.x >= 0 && popup.x + popup.width <= popup.parent.width)
            verify(popup.y >= 0 && popup.y + popup.height <= popup.parent.height)
            if (above) verify(popup.y + popup.height <= bounds.y - popup.gap)
            else verify(popup.y >= bounds.y + bounds.height + popup.gap)
        }

        function test_resizeWithHeaderAndFooter() {
            popup = confirmation
            popup.open()
            tryCompare(popup, "opened", true)
            checkPosition(dropdown, true)
            var list = popup.contentItem
            verify(list.height > 0 && list.height < list.contentHeight)
            verify(list.y >= popup.header.y + popup.header.height)
            verify(list.y + list.height <= popup.footer.y)

            toolbar.Window.window.height = 720
            tryCompare(popup.parent, "height", 720)
            checkPosition(dropdown, false)
            compare(list.height, list.contentHeight)

            toolbar.Window.window.height = 400
            tryCompare(popup.parent, "height", 400)
            checkPosition(dropdown, true)
            verify(list.height > 0 && list.height < list.contentHeight)
        }

        function test_growingListAndMovingToolbar() {
            mouseClick(dropdown)
            tryCompare(popup, "opened", true)
            checkPosition(dropdown, false)
            var choices = []
            for (var i = 0; i < 30; ++i) choices.push("工具 " + i)
            dropdown.model = choices
            tryVerify(function() { return popup.contentItem.contentHeight > popup.height })
            checkPosition(dropdown, true)
            toolbar.y = 132
            checkPosition(dropdown, false)
            toolbar.y = 360
            checkPosition(dropdown, true)
            compare(popup.availableHeight, dropdown.popupMaxHeight)

            var list = popup.contentItem
            mouseWheel(list, 30, 60, 0, -120)
            tryVerify(function() { return list.contentY > 0 })
            list.cancelFlick()
            list.contentY = list.contentHeight - list.height
            mouseClick(list, 30, list.height - dropdown.itemHeight / 2)
            tryCompare(dropdown, "currentIndex", choices.length - 1)
            tryCompare(popup, "visible", false)

            mouseClick(dropdown)
            tryCompare(popup, "opened", true)
            checkPosition(dropdown, true)
            compare(list.contentY, 0)
            mouseClick(dropdown)
            tryCompare(popup, "visible", false)
        }

        function test_calendarAtRightEdge() {
            popup = findChild(calendar, "datePickerPopup")
            mouseClick(calendar)
            tryCompare(popup, "opened", true)
            checkPosition(calendar, true)
            verify(popup.contentItem.contentHeight > popup.availableHeight)
            toolbar.y = 12
            checkPosition(calendar, false)
            verify(popup.contentItem.contentHeight <= popup.availableHeight)
        }
    }
}
