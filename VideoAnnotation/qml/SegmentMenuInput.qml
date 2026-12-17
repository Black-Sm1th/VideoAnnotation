import QtQuick 2.15
import QtQuick.Controls 2.15

TextField {
    selectByMouse: true
    color: "#EEEEEE"
    placeholderTextColor: "#9A9A9A"
    font.pixelSize: 14
    implicitHeight: 32
    background: Rectangle {
        color: "#161616"
        radius: 4
        border.color: parent.activeFocus ? "#5595E8" : "#3D3D3D"
    }
}
