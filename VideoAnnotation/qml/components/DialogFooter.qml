import QtQuick 2.15
import QtQuick.Controls 2.15
import "qrc:/components" as Shared

Item {
    id: root

    property string acceptText: qsTr("确定")
    property string rejectText: qsTr("取消")
    property bool showReject: true
    property int buttonGroupRightMargin: 16

    signal accepted()
    signal rejected()

    width: parent ? parent.width : 180
    height: 52
    implicitWidth: 180
    implicitHeight: 52

    Row {
        anchors.right: parent.right
        anchors.rightMargin: root.buttonGroupRightMargin
        anchors.verticalCenter: parent.verticalCenter
        spacing: 8
        layoutDirection: Qt.RightToLeft

        Shared.CustomButton {
            buttonWidth: 84
            buttonHeight: 34
            text: root.acceptText
            fontSize: 15
            buttonRadius: 6
            borderWidth: 0
            backgroundColor: "#3C7EFF"
            textColor: "#FFFFFF"
            onClicked: root.accepted()
        }

        Shared.CustomButton {
            visible: root.showReject
            buttonWidth: 84
            buttonHeight: 34
            text: root.rejectText
            fontSize: 15
            buttonRadius: 6
            borderWidth: 1
            borderColor: "#4A4A4C"
            backgroundColor: "#373739"
            textColor: "#E0E0E0"
            onClicked: root.rejected()
        }
    }
}
