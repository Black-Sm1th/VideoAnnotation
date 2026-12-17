import QtQuick 2.15

Rectangle {
    id: root

    property string titleText: ""

    implicitWidth: 400
    implicitHeight: 42
    color: "#2A2A2B"
    radius: 6

    Text {
        anchors.fill: parent
        anchors.leftMargin: 18
        text: root.titleText
        color: "#F2F2F2"
        font.family: "Alibaba PuHuiTi 3.0"
        font.pixelSize: 17
        font.weight: Font.Medium
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }
}
