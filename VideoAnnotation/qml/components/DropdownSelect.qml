import QtQuick 2.15
import QtQuick.Controls 2.15

Item {
    id: root

    property var model: []
    property var itemColors: []
    property int currentIndex: 0
    property bool selectLocally: true
    property string currentText: model.length > 0 ? model[currentIndex] : ""
    property color textColor: "#E6E6E6"
    property color hoverColor: "#353535"
    property color pressedColor: "#414143"
    property color popupBorderColor: "#414143"
    property color popupBackgroundColor: "#2A2A2B"
    property color selectedItemColor: "#353A45"
    property int fontSize: 16
    property int dropdownRadius: 8
    property int itemHeight: 36
    property color borderColor: "transparent"
    property int borderWidth: 0
    property color chevronColor: "#B8B8B8"
    property int alignment: Qt.AlignHCenter
    property string icon: ""
    property int iconSize: 16
    /// 弹出层最大宽度（不小于按钮宽度）
    property int popupMaxWidth: 320
    /// 弹出层内容区最大高度，超出则出现纵向滚动条
    property int popupMaxHeight: 280

    signal selected(int index, string text)

    implicitWidth: 144
    implicitHeight: 40

    Rectangle {
        id: button
        anchors.fill: parent
        radius: dropdownRadius
        color: mouseArea.pressed ? root.pressedColor
             : mouseArea.containsMouse ? root.hoverColor
             : "transparent"
        border.color: root.borderColor
        border.width: root.borderWidth

        Behavior on color {
            ColorAnimation { duration: 100 }
        }

        Item {
            anchors.left: parent.left
            anchors.leftMargin: 12
            anchors.right: parent.right
            anchors.rightMargin: 12
            anchors.verticalCenter: parent.verticalCenter
            height: displayText.height

            Row {
                id: displayRow
                spacing: 6
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: root.alignment === Qt.AlignLeft ? parent.left : undefined
                anchors.horizontalCenter: root.alignment === Qt.AlignHCenter ? parent.horizontalCenter : undefined
                anchors.horizontalCenterOffset: root.alignment === Qt.AlignHCenter ? -chevron.width / 2 - 2 : 0
                Image {
                    id: displayIcon
                    source: root.icon
                    width: root.iconSize
                    height: root.iconSize
                    anchors.verticalCenter: parent.verticalCenter
                    visible: root.icon !== ""
                    fillMode: Image.PreserveAspectFit
                    sourceSize: Qt.size(root.iconSize, root.iconSize)
                }

                Text {
                    id: displayText
                    text: root.currentText
                    width: Math.max(0, root.width - (root.icon !== "" ? root.iconSize + 6 : 0) - 44)
                    elide: Text.ElideMiddle
                    font.pixelSize: root.fontSize
                    font.family: "Alibaba PuHuiTi 3.0"
                    color: root.textColor
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            Canvas {
                id: chevron
                width: 16
                height: 16
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                rotation: popup.visible ? 180 : 0

                Behavior on rotation {
                    NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
                }

                Connections {
                    target: root
                    function onChevronColorChanged() { chevron.requestPaint() }
                }

                onPaint: {
                    var ctx = getContext("2d")
                    ctx.reset()
                    ctx.strokeStyle = root.chevronColor
                    ctx.lineWidth = 1.5
                    ctx.lineCap = "round"
                    ctx.lineJoin = "round"
                    ctx.beginPath()
                    ctx.moveTo(4, 6)
                    ctx.lineTo(8, 10)
                    ctx.lineTo(12, 6)
                    ctx.stroke()
                }
            }
        }

        MouseArea {
            id: mouseArea
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                if (popup.visible) {
                    popup.close()
                } else {
                    popup.open()
                }
            }
        }
    }

    function calcMaxItemWidth() {
        var maxW = 0
        for (var i = 0; i < model.length; i++) {
            textMetrics.text = model[i]
            if (textMetrics.width > maxW)
                maxW = textMetrics.width
        }
        popup.maxItemWidth = maxW + (itemColors.length ? 40 : 24)
    }

    onModelChanged: calcMaxItemWidth()
    onItemColorsChanged: calcMaxItemWidth()
    Component.onCompleted: calcMaxItemWidth()

    AnchoredPopup {
        id: popup
        objectName: "dropdownPopup"
        anchorItem: root
        horizontalAlignment: Qt.AlignLeft
        preferredWidth: Math.min(root.popupMaxWidth, Math.max(root.width, maxItemWidth + 16))
        preferredHeight: Math.min(root.popupMaxHeight, Math.max(root.itemHeight, popupColumn.implicitHeight))
                         + topPadding + bottomPadding
        gap: 4
        padding: 4

        property real maxItemWidth: 0

        background: Rectangle {
            radius: 6
            color: root.popupBackgroundColor
            border.color: root.popupBorderColor
            border.width: 1
        }

        body: Column {
            id: popupColumn
            spacing: 2
            width: popup.availableWidth

            Repeater {
                model: root.model

                delegate: Rectangle {
                    width: popupColumn.width
                    height: root.itemHeight
                    radius: 6
                    color: itemMouse.pressed ? root.pressedColor
                         : index === root.currentIndex ? root.selectedItemColor
                         : itemMouse.containsMouse ? root.hoverColor
                         : (index % 2 === 0 ? "#2A2A2B" : "#252526")

                    Behavior on color {
                        ColorAnimation { duration: 100 }
                    }

                    Row {
                        spacing: 6
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        anchors.leftMargin: 8
                        width: parent.width - 16

                        Image {
                            source: root.icon
                            width: root.iconSize
                            height: root.iconSize
                            anchors.verticalCenter: parent.verticalCenter
                            visible: root.icon !== ""
                            fillMode: Image.PreserveAspectFit
                            sourceSize: Qt.size(root.iconSize, root.iconSize)
                        }
                        Rectangle {
                            width: visible ? 9 : 0
                            height: 9
                            radius: 5
                            anchors.verticalCenter: parent.verticalCenter
                            visible: index < root.itemColors.length
                            color: visible ? root.itemColors[index] : "transparent"
                        }

                        Text {
                            text: modelData
                            width: Math.max(0, parent.width - (root.icon !== "" ? root.iconSize + 6 : 0)
                                            - (index < root.itemColors.length ? 15 : 0))
                            elide: Text.ElideRight
                            font.pixelSize: root.fontSize
                            font.family: "Alibaba PuHuiTi 3.0"
                            color: root.textColor
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }

                    MouseArea {
                        id: itemMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (root.selectLocally) root.currentIndex = index
                            root.selected(index, modelData)
                            popup.close()
                        }
                    }
                }
            }
        }

        enter: Transition {
            NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 150 }
            NumberAnimation { property: "scale"; from: 0.95; to: 1; duration: 150; easing.type: Easing.OutCubic }
        }
        exit: Transition {
            NumberAnimation { property: "opacity"; from: 1; to: 0; duration: 100 }
        }
    }

    TextMetrics {
        id: textMetrics
        font.pixelSize: root.fontSize
        font.family: "Alibaba PuHuiTi 3.0"
    }
}
