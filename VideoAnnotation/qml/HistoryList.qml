import QtQuick 2.15
import QtQuick.Controls 2.15
import "./components"

Column {
    id: root
    property var library: null
    property bool showTitle: true
    signal deletionFailed(string message)
    signal historyOpened()

    height: parent.height
    width: parent.width

    Row {
        id: historyTitleRow
        width: parent.width
        height: root.showTitle ? 54 : 0
        visible: root.showTitle
        spacing: 8
        padding: 16
        Image {
            source: "qrc:/images/clock.png"
            anchors.verticalCenter: parent.verticalCenter
        }
        Text {
            text: qsTr("历史记录")
            font.weight: Font.Bold
            font.pixelSize: 20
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
                objectName: "historyRepeater"
                model: inferenceController ? inferenceController.analysisHistory : []
                delegate: Rectangle {
                    id: historyItem
                    // analysisHistory is a QVariantList of QVariantMap values.
                    // Qt Quick exposes each list entry through modelData rather
                    // than creating one delegate role for every map key.
                    property var entry: modelData

                    width: historyItems.width
                    height: Math.max(80, historyContent.implicitHeight + 20)
                    radius: 9
                    color: historyMouse.containsMouse ? "#292929" : "#1A1A1A"
                    border.width: root.library &&
                                  root.library.activeHistoryResultDirectory === entry.resultDirectory ? 1 : 0
                    border.color: "#3C7EFF"

                    Column {
                        id: historyContent
                        objectName: "historyContent"
                        anchors.fill: parent
                        anchors.margins: 10
                        anchors.rightMargin: 48
                        spacing: 5
                        Text {
                            objectName: "historyNameText"
                            width: parent.width
                            text: historyItem.entry.videoName
                            font.pixelSize: 15
                            font.family: "Alibaba PuHuiTi 3.0"
                            font.weight: Font.Bold
                            color: "#FFFFFF"
                            elide: Text.ElideMiddle
                        }
                        Text {
                            objectName: "historyDetailsText"
                            width: parent.width
                            text: qsTr("%1 帧 · %2 帧/秒\n%3")
                                 .arg(historyItem.entry.frameCount)
                                 .arg(Number(historyItem.entry.frameRate).toString())
                                 .arg(Qt.formatDateTime(new Date(historyItem.entry.createdMs), "yyyy-MM-dd HH:mm"))
                            font.pixelSize: 14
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
                                        historyItem.entry.videoPath, historyItem.entry.resultDirectory)) {
                                historyUnavailableDialog.anchorItem = historyItem
                                historyUnavailableDialog.open()
                            } else {
                                root.historyOpened()
                            }
                        }
                    }

                    CustomButton {
                        objectName: "deleteHistoryButton"
                        anchors.right: parent.right
                        anchors.rightMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        z: 2
                        buttonWidth: 36
                        buttonHeight: 36
                        buttonRadius: 4
                        text: ""
                        accessibleName: qsTr("删除 %1 的历史记录").arg(historyItem.entry.videoName)
                        iconSource: "qrc:/images/delete.png"
                        iconSize: 28
                        backgroundColor: "transparent"
                        hoverBackgroundColor: "#553F3F"
                        pressedBackgroundColor: "#704343"
                        ToolTip.visible: hovered
                        ToolTip.text: qsTr("删除历史记录")
                        onClicked: {
                            deleteHistoryDialog.videoPath = historyItem.entry.videoPath
                            deleteHistoryDialog.videoName = historyItem.entry.videoName
                            deleteHistoryDialog.resultDirectory = historyItem.entry.resultDirectory
                            deleteHistoryDialog.open()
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
                font.pixelSize: 16
                color: "#80FFFFFF"
                topPadding: 14
            }
        }
    }

    AnchoredPopup {
        id: deleteHistoryDialog
        objectName: "deleteHistoryDialog"
        centered: true
        property string videoPath: ""
        property string videoName: ""
        property string resultDirectory: ""
        preferredWidth: 420
        title: qsTr("删除历史记录")
        modal: true
        header: DialogHeader { titleText: deleteHistoryDialog.title }
        footer: DialogFooter {
            objectName: "deleteHistoryFooter"
            acceptText: qsTr("删除")
            onAccepted: {
                var error = inferenceController.deleteAnalysisHistory(deleteHistoryDialog.resultDirectory)
                if (error) root.deletionFailed(error)
                else if (root.library)
                    root.library.forgetHistoryResult(deleteHistoryDialog.videoPath,
                                                     deleteHistoryDialog.resultDirectory)
                deleteHistoryDialog.accept()
            }
            onRejected: deleteHistoryDialog.reject()
        }
        background: Rectangle { color: "#2A2A2B"; radius: 6; border.color: "#414143" }
        body: Label {
            width: deleteHistoryDialog.availableWidth
            text: qsTr("确定删除“%1”的这条历史记录及对应分析结果吗？此操作无法撤销，原视频文件和素材库记录将保留。")
                  .arg(deleteHistoryDialog.videoName)
            wrapMode: Text.Wrap
            color: "#E6E6E6"
        }
    }

    AnchoredPopup {
        id: historyUnavailableDialog
        title: qsTr("视频不可用")
        modal: true
        preferredWidth: 420
        header: DialogHeader { titleText: historyUnavailableDialog.title }
        footer: DialogFooter {
            showReject: false
            onAccepted: historyUnavailableDialog.accept()
        }
        background: Rectangle { color: "#2A2A2B"; radius: 6; border.color: "#414143" }
        body: Label {
            width: historyUnavailableDialog.availableWidth
            text: qsTr("原视频可能已移动或删除，无法从历史记录打开。")
            wrapMode: Text.WordWrap
            color: "#E6E6E6"
        }
    }
}
