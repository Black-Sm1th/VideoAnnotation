import QtQuick 2.15
import QtQuick.Window 2.15
import QtQuick.Controls 2.15
import QtQuick.Dialogs 1.3
import QtQml 2.15
import "./components"

Column {
    id: root
    property var library: null
    signal analyzeRequested()
    signal videoOpened()

    height: parent.height
    width: parent.width

    FileDialog {
        id: importDialog
        title: qsTr("选择视频文件")
        folder: shortcuts.movies
        selectExisting: true
        selectMultiple: true
        nameFilters: [
            qsTr("视频文件 (*.mp4 *.avi *.mov *.mkv *.wmv *.flv *.webm *.m4v *.ts *.hevc *.h265 *.265)"),
            qsTr("所有文件 (*)")
        ]
        onAccepted: {
            if (!root.library) return
            var urls = importDialog.fileUrls
            if (urls && urls.length > 0) root.library.addVideoUrls(urls)
            else if (importDialog.fileUrl) root.library.addVideoUrl(importDialog.fileUrl)
        }
    }

    Column {
        id: videoTitle
        width: parent.width
        padding: 16
        spacing: 16
        Label {
            text: qsTr("视频素材库")
            font.pixelSize: 22
            color: "#FFFFFF"
            font.weight: Font.Bold
        }
        Row {
            height: 38
            width: parent.width - 32
            spacing: 8
            CustomButton {
                width: 100
                height: 38
                backgroundColor: "#3C7EFF"
                text: qsTr("导入")
                iconSource: "qrc:/images/upload.png"
                textColor: "#FFFFFF"
                onClicked: importDialog.open()
            }
            CustomButton {
                objectName: "analyzeVideoButton"
                width: parent.width - 108
                height: 38
                backgroundColor: "transparent"
                text: inferenceController.activeJobCount > 0
                      ? qsTr("一键分析（%1）").arg(inferenceController.activeJobCount)
                      : qsTr("一键分析")
                iconSource: "qrc:/images/magic.png"
                textColor: "#4080FF"
                borderWidth: 1
                borderColor: "#165DFF"
                onClicked: root.analyzeRequested()
            }
        }
    }

    ScrollView {
        id: videoListScrollView
        clip: true
        height: parent.height - videoTitle.height - remindInfo.height
        width: parent.width
        padding: 16
        ScrollBar.vertical.policy: ScrollBar.AsNeeded
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        Column {
            id: videoItems
            width: videoListScrollView.availableWidth
            spacing: 8
            Repeater {
                objectName: "videoItemsRepeater"
                model: root.library ? root.library.videos : null
                delegate: Rectangle {
                    id: videoCard
                    objectName: "videoCard"
                    width: videoItems.width
                    height: 74
                    radius: 10
                    property bool selected: root.library && root.library.currentIndex === index
                    property bool checkedForDelete: root.library &&
                        root.library.selectedVideoPaths.indexOf(model.path) >= 0
                    color: selected ? "#23375A"
                                    : (videoItemMouse.containsMouse ? "#222533" : "#1A1A1A")
                    border.color: selected ? "#3C7EFF" : "transparent"
                    border.width: selected ? 1 : 0
                    Behavior on color { ColorAnimation { duration: 120 } }

                    Column {
                        z: 1
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        anchors.topMargin: 10
                        anchors.bottomMargin: 8
                        spacing: 4

                        Row {
                            width: parent.width
                            height: 24
                            spacing: 6

                            CheckBox {
                                id: deleteCheckBox
                                objectName: "videoDeleteCheckBox"
                                z: 2
                                visible: root.library && root.library.selectionMode
                                enabled: !model.analyzing
                                checked: videoCard.checkedForDelete
                                width: visible ? 20 : 0
                                height: 20
                                anchors.verticalCenter: parent.verticalCenter
                                indicator: Rectangle {
                                    implicitWidth: 18
                                    implicitHeight: 18
                                    x: 1
                                    y: 1
                                    radius: 2
                                    color: deleteCheckBox.checked ? "#F87171" : "#262626"
                                    border.color: !deleteCheckBox.enabled ? "#383838"
                                                  : deleteCheckBox.checked ? "#F87171" : "#777777"
                                    Text {
                                        anchors.centerIn: parent
                                        visible: deleteCheckBox.checked
                                        text: "✓"
                                        color: "#FFFFFF"
                                        font.pixelSize: 14
                                    }
                                }
                                background: Rectangle { color: "transparent" }
                                onClicked: root.library.toggleVideoSelection(model.path)
                            }

                            Image {
                                id: videoIcon
                                source: "qrc:/images/video.png"
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                id: videoNameText
                                objectName: "videoNameText"
                                text: model.name
                                font.pixelSize: 15
                                font.family: "Alibaba PuHuiTi 3.0"
                                font.weight: Font.Bold
                                anchors.verticalCenter: parent.verticalCenter
                                color: "#FFFFFF"
                                elide: Text.ElideMiddle
                                width: Math.max(0, parent.width - videoIcon.width - parent.spacing -
                                    (deleteCheckBox.visible ? deleteCheckBox.width + parent.spacing : 0) -
                                    (videoStatus.visible ? videoStatus.width + parent.spacing : 0))
                            }

                            Rectangle {
                                id: videoStatus
                                objectName: "videoStatus"
                                visible: !!model.analyzed || !!model.analyzing || !fileHelper.fileExists(model.path)
                                width: visible ? statusText.implicitWidth + 12 : 0
                                height: 22
                                radius: 4
                                color: model.analyzing ? "#33F0B100" : "#3300C950"
                                anchors.verticalCenter: parent.verticalCenter
                                Text {
                                    id: statusText
                                    objectName: "videoStatusText"
                                    readonly property var progress: model.analyzing && root.library
                                        ? root.library.analysisProgressByPath[model.path] : null
                                    anchors.centerIn: parent
                                    text: !fileHelper.fileExists(model.path) ? qsTr("文件不存在")
                                         : progress && progress.percent >= 0 ? qsTr("分析中 %1%").arg(progress.percent)
                                         : (model.analyzing ? qsTr("分析中") : qsTr("已完成"))
                                    color: !fileHelper.fileExists(model.path) ? "#F87171"
                                           : (model.analyzing ? "#FDC700" : "#05DF72")
                                    font.pixelSize: 14
                                    font.family: "Alibaba PuHuiTi 3.0"
                                }
                            }
                        }

                        Row {
                            height: 20
                            spacing: 12
                            Text {
                                text: model.timeText
                                font.pixelSize: 14
                                font.family: "Alibaba PuHuiTi 3.0"
                                anchors.verticalCenter: parent.verticalCenter
                                color: "#78787A"
                            }
                            Text {
                                text: model.sizeText
                                font.pixelSize: 14
                                font.family: "Alibaba PuHuiTi 3.0"
                                anchors.verticalCenter: parent.verticalCenter
                                color: "#78787A"
                            }
                        }
                    }

                    MouseArea {
                        id: videoItemMouse
                        anchors.fill: parent
                        z: 0
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (!root.library) return
                            if (root.library.selectionMode)
                                root.library.toggleVideoSelection(model.path)
                            else {
                                root.library.selectIndex(index)
                                root.videoOpened()
                            }
                        }
                    }
                }
            }
        }
    }

    Rectangle {
        id: remindInfo
        height: 44
        width: parent.width
        color: "transparent"
        Text {
            objectName: "videoCountText"
            anchors.verticalCenter: parent.verticalCenter
            anchors.left: parent.left
            anchors.leftMargin: 16
            anchors.right: root.library && root.library.selectionMode ? selectionButtons.left : enterDeleteButton.left
            anchors.rightMargin: 4
            elide: Text.ElideRight
            text: root.library && root.library.selectionMode
                  ? qsTr("已选择 %1 项").arg(root.library.selectedVideoPaths.length)
                  : root.library ? qsTr("本次共导入%1条视频").arg(root.library.importedCount)
                                 : qsTr("本次共导入0条视频")
            font.pixelSize: 14
            font.family: "Alibaba PuHuiTi 3.0"
            color: "#80FFFFFF"
        }
        CustomButton {
            id: enterDeleteButton
            objectName: "enterVideoDeletion"
            buttonHeight: 32
            buttonRadius: 4
            accessibleName: qsTr("选择或删除视频")
            backgroundColor: "transparent"
            hoverBackgroundColor: "#22FFFFFF"
            pressedBackgroundColor: "#33FFFFFF"
            anchors.verticalCenter: parent.verticalCenter
            anchors.right: parent.right
            anchors.rightMargin: 16
            visible: root.library && !root.library.selectionMode
            enabled: root.library && root.library.videos.count > 0
            disabledBackgroundColor: "transparent"
            buttonWidth: 70
            text: qsTr("删除")
            fontSize: 14
            iconSize: 28
            iconSpacing: 5
            iconSource: "qrc:/images/delete.png"
            onClicked: { root.library.selectedVideoPaths = []; root.library.selectionMode = true }
        }
        Row {
            id: selectionButtons
            objectName: "videoSelectionButtons"
            anchors.verticalCenter: parent.verticalCenter
            anchors.right: parent.right
            anchors.rightMargin: 12
            spacing: 4
            visible: root.library && root.library.selectionMode
            CustomButton {
                buttonWidth: 48; buttonHeight: 32; fontSize: 14
                objectName: "selectAllVideosForDeletion"
                text: qsTr("全选")
                backgroundColor: "transparent"
                hoverBackgroundColor: "#22FFFFFF"
                onClicked: root.library.selectAllAvailableVideos()
            }
            CustomButton {
                buttonWidth: 48; buttonHeight: 32; fontSize: 14
                text: qsTr("取消")
                backgroundColor: "transparent"
                hoverBackgroundColor: "#22FFFFFF"
                onClicked: { root.library.selectedVideoPaths = []; root.library.selectionMode = false }
            }
            CustomButton {
                buttonWidth: 52; buttonHeight: 32; fontSize: 14
                objectName: "deleteSelectedVideos"
                text: qsTr("删除")
                enabled: root.library && root.library.selectedVideoPaths.length > 0
                backgroundColor: "#B83E3E"
                disabledBackgroundColor: "#383838"
                disabledTextColor: "#888888"
                onClicked: deleteVideosDialog.open()
            }
        }
    }

    AnchoredPopup {
        id: deleteVideosDialog
        objectName: "deleteVideosDialog"
        centered: true
        preferredWidth: 420
        modal: true
        title: qsTr("删除视频素材")
        header: DialogHeader { titleText: deleteVideosDialog.title }
        footer: DialogFooter {
            objectName: "deleteVideosFooter"
            acceptText: qsTr("删除")
            onAccepted: { root.library.deleteSelectedVideos(); deleteVideosDialog.accept() }
            onRejected: deleteVideosDialog.reject()
        }
        background: Rectangle { color: "#2A2A2B"; radius: 6; border.color: "#414143" }
        body: Label {
            width: deleteVideosDialog.availableWidth
            text: qsTr("确定从素材库移除选中的 %1 条视频吗？原视频文件和历史分析记录将保留。分析中的视频无法移除。")
                  .arg(root.library ? root.library.selectedVideoPaths.length : 0)
            wrapMode: Text.WordWrap
            color: "#E6E6E6"
        }
    }
}
