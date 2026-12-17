import QtQuick 2.15
import QtQuick.Controls 2.15
import "./components"
import QtQuick.Layouts 1.15

CustomButton {
    id: menuRow
    property string value: ""
    property bool selected: false
    property bool danger: false

    Layout.fillWidth: true
    buttonHeight: 34
    buttonRadius: 4
    leftPadding: 8
    rightPadding: 8
    animatePress: false
    backgroundColor: selected ? "#2E2E2E" : "transparent"
    hoverBackgroundColor: danger ? "#5A2420" : "#2E2E2E"
    pressedBackgroundColor: hoverBackgroundColor
    textColor: danger ? "#FF9D92" : selected ? "#8FB4E6" : "#D5D5D5"
    accessibleName: value.length ? text + " " + value : text
    contentItem: RowLayout {
        spacing: 7
        Text {
            text: menuRow.text
            color: menuRow.textColor
            font.pixelSize: 15
            elide: Text.ElideRight
            verticalAlignment: Text.AlignVCenter
            Layout.fillWidth: true
        }
        Text {
            visible: text.length > 0
            text: menuRow.value
            color: "#8FB4E6"
            font.pixelSize: 14
            elide: Text.ElideRight
            Layout.maximumWidth: 115
        }
    }
    ToolTip.visible: hovered && value.length > 0
    ToolTip.text: value
}
