import QtQuick 2.15
import QtQuick.Controls 2.15
import "./components"

Column {
    id: root
    property var library: null

    height: parent.height
    width: parent.width

    Row {
        id: historyTitleRow
        width: parent.width
        height: 54
        spacing: 8
        padding: 16
        Image {
            source: "qrc:/images/clock.png"
            anchors.verticalCenter: parent.verticalCenter
        }
        Text {
            text: qsTr("历史记录")
            font.weight: Font.Bold
            font.pixelSize: 18
            color: "#FFFFFF"
            font.family: "Alibaba PuHuiTi 3.0"
            anchors.verticalCenter: parent.verticalCenter
        }
    }

    ScrollView {
        id: historyListScrollView
        clip: true
        height: parent.height - historyTitleRow.height
        width: parent.width
        leftPadding: 16
        rightPadding: 16
        bottomPadding: 12
        ScrollBar.vertical.policy: ScrollBar.AsNeeded
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

        Column {
            id: historyItems
            width: historyListScrollView.availableWidth
            spacing: 8

            Repeater {
                model: inferenceController ? inferenceController.analysisHistory : []
                delegate: Rectangle {
                    id: historyItem
                    // analysisHistory is a QVariantList of QVariantMap values.
                    // Qt Quick exposes each list entry through modelData rather
                    // than creating one delegate role for every map key.
                    property var entry: modelData

                    width: historyItems.width
                    height: 72
                    radius: 9
                    color: historyMouse.containsMouse ? "#292929" : "#1A1A1A"
                    border.width: root.library &&
                                  root.library.activeHistoryResultDirectory === entry.resultDirectory ? 1 : 0
                    border.color: "#3C7EFF"

                    Column {
                        anchors.fill: parent
                        anchors.margins: 10
                        spacing: 5
                        Text {
                            width: parent.width
                            text: historyItem.entry.videoName
                            font.pixelSize: 13
                            font.family: "Alibaba PuHuiTi 3.0"
                            font.weight: Font.Bold
                            color: "#FFFFFF"
                            elide: Text.ElideMiddle
                        }
                        Text {
                            width: parent.width
                            text: qsTr("%1 帧 · %2 帧/秒 · %3")
                                 .arg(historyItem.entry.frameCount)
                                 .arg(Number(historyItem.entry.frameRate).toString())
                                 .arg(Qt.formatDateTime(new Date(historyItem.entry.createdMs), "yyyy-MM-dd HH:mm"))
                            font.pixelSize: 11
                            font.family: "Alibaba PuHuiTi 3.0"
                            color: "#8A8A8A"
                            elide: Text.ElideRight
                        }
                    }

                    MouseArea {
                        id: historyMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (!root.library || !root.library.openHistoryItem(
                                        historyItem.entry.videoPath, historyItem.entry.resultDirectory))
                                historyUnavailableDialog.open()
                        }
                    }
                }
            }

            Label {
                width: historyItems.width
                visible: !inferenceController || inferenceController.analysisHistory.length === 0
                text: qsTr("暂无历史记录")
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                font.pixelSize: 14
                color: "#80FFFFFF"
                topPadding: 14
            }
        }
    }

    Dialog {
        id: historyUnavailableDialog
        title: qsTr("视频不可用")
        modal: true
        anchors.centerIn: parent
        header: DialogHeader { titleText: historyUnavailableDialog.title }
        footer: DialogFooter {
            showReject: false
            onAccepted: historyUnavailableDialog.accept()
        }
        background: Rectangle { color: "#2A2A2B"; radius: 6; border.color: "#414143" }
        Label {
            text: qsTr("原视频可能已移动或删除，无法从历史记录打开。")
            wrapMode: Text.WordWrap
            color: "#E6E6E6"
        }
    }
}
