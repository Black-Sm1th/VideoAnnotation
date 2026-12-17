import QtQuick 2.15
import QtQuick.Controls 2.15

// Dialog 保留确认框的页眉和页脚，菜单只需提供可滚动的 body。
Dialog {
    id: popup

    property Item anchorItem
    property bool centered: false
    property real anchorRatio: 0.5
    property int horizontalAlignment: Qt.AlignHCenter
    property real preferredWidth: 300
    property real preferredHeight: implicitHeight
    property real gap: 6
    property Item body
    onBodyChanged: if (body) body.parent = scroll.contentItem

    parent: Overlay.overlay
    margins: 8
    header: null
    footer: null
    clip: true

    // mapToItem 不会自动订阅父项的位置变化。跟踪布局移动、滚动和按钮按压缩放。
    readonly property rect anchorRect: {
        if (centered || !visible || !parent || !anchorItem) return Qt.rect(0, 0, 0, 0)
        for (var item = anchorItem; item; item = item.parent) {
            item.x
            item.y
            item.scale
        }
        return anchorItem.mapToItem(parent, 0, 0, anchorItem.width, anchorItem.height)
    }
    readonly property real above: Math.max(0, Math.floor(anchorRect.y - gap - margins))
    readonly property real below: parent ? Math.max(0, Math.floor(parent.height - margins
                                                    - anchorRect.y - anchorRect.height - gap)) : 0
    readonly property bool opensAbove: below < preferredHeight && above > below

    width: parent ? Math.min(preferredWidth, Math.max(0, parent.width - 2 * margins)) : preferredWidth
    height: {
        if (!parent) return preferredHeight
        var limit = centered ? Math.max(0, parent.height - 2 * margins) : (opensAbove ? above : below)
        return Math.min(preferredHeight, limit)
    }
    x: {
        if (!parent) return 0
        if (centered) return Math.round((parent.width - width) / 2)
        var left = anchorRect.x
        if (horizontalAlignment === Qt.AlignRight) left += anchorRect.width - width
        else if (horizontalAlignment === Qt.AlignHCenter) left += anchorRect.width * anchorRatio - width / 2
        return Math.max(margins, Math.min(Math.round(left), parent.width - margins - width))
    }
    y: {
        if (!parent) return 0
        if (centered) return Math.round((parent.height - height) / 2)
        return opensAbove ? Math.floor(anchorRect.y - gap - height)
                          : Math.ceil(anchorRect.y + anchorRect.height + gap)
    }

    onAboutToShow: scroll.contentY = 0
    contentItem: Flickable {
        id: scroll
        clip: true
        implicitHeight: popup.body ? popup.body.implicitHeight : 0
        contentWidth: width
        contentHeight: implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {
            // 利用弹窗右侧的内边距，避免滚动条盖住选项文字和操作按钮。
            parent: scroll.parent
            anchors.top: scroll.top
            anchors.bottom: scroll.bottom
            anchors.right: scroll.right
            anchors.rightMargin: 1 - popup.rightPadding
            policy: scroll.contentHeight > scroll.height ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
        }
    }
}
