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

    height: parent.height
    width: parent.width

    FileDialog {
        id: importDialog
        title: qsTr("选择视频文件")
        folder: shortcuts.movies
        selectExisting: true
        selectMultiple: true
        nameFilters: [
            qsTr("视频文件 (*.mp4 *.avi *.mov *.mkv *.wmv *.flv *.webm *.m4v *.ts)"),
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
            font.pixelSize: 20
            color: "#FFFFFF"
            font.weight: Font.Bold
        }
        Row {
            height: 38
            width: parent.width - 32
            spacing: 8
            CustomButton {
                width: (parent.width - 8) / 2
                height: 38
                backgroundColor: "#3C7EFF"
                text: qsTr("导入")
                iconSource: "qrc:/images/upload.png"
                textColor: "#FFFFFF"
                onClicked: importDialog.open()
            }
            CustomButton {
                width: (parent.width - 8) / 2
                height: 38
                color: "transparent"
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
                model: root.library ? root.library.videos : null
                delegate: Rectangle {
                    id: videoCard
                    width: videoItems.width
                    height: 64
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
                            height: 20
                            spacing: 6

                            CheckBox {
                                id: deleteCheckBox
                                z: 2
                                visible: root.library && root.library.selectionMode
                                checked: videoCard.checkedForDelete
                                width: visible ? 18 : 0
                                height: 18
                                anchors.verticalCenter: parent.verticalCenter
                                indicator: Rectangle {
                                    implicitWidth: 14
                                    implicitHeight: 14
                                    x: 2
                                    y: 2
                                    radius: 2
                                    color: deleteCheckBox.checked ? "#F87171" : "#262626"
                                    border.color: deleteCheckBox.checked ? "#F87171" : "#555555"
                                    Text {
                                        anchors.centerIn: parent
                                        visible: deleteCheckBox.checked
                                        text: "✓"
                                        color: "#FFFFFF"
                                        font.pixelSize: 10
                                    }
                                }
                                background: Rectangle { color: "transparent" }
                                onClicked: root.library.toggleVideoSelection(model.path)
                            }

                            Image {
                                source: "qrc:/images/video.png"
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                id: videoNameText
                                text: model.name
                                font.pixelSize: 13
                                font.family: "Alibaba PuHuiTi 3.0"
                                font.weight: Font.Bold
                                anchors.verticalCenter: parent.verticalCenter
                                color: "#FFFFFF"
                                elide: Text.ElideMiddle
                                width: Math.max(24, parent.width - 42 -
                                    (root.library && root.library.selectionMode ? 18 : 0) - videoStatus.width)
                            }

                            Rectangle {
                                id: videoStatus
                                visible: !!model.analyzed || !!model.analyzing || !fileHelper.fileExists(model.path)
                                width: visible ? statusText.implicitWidth + 12 : 0
                                height: 18
                                radius: 4
                                color: model.analyzing ? "#33F0B100" : "#3300C950"
                                anchors.verticalCenter: parent.verticalCenter
                                Text {
                                    id: statusText
                                    anchors.centerIn: parent
                                    text: !fileHelper.fileExists(model.path) ? qsTr("文件不存在")
                                         : (model.analyzing ? qsTr("分析中") : qsTr("已完成"))
                                    color: !fileHelper.fileExists(model.path) ? "#F87171"
                                           : (model.analyzing ? "#FDC700" : "#05DF72")
                                    font.pixelSize: 10
                                    font.family: "Alibaba PuHuiTi 3.0"
                                }
                            }
                        }

                        Row {
                            height: 16
                            spacing: 12
                            Text {
                                text: model.timeText
                                font.pixelSize: 12
                                font.family: "Alibaba PuHuiTi 3.0"
                                anchors.verticalCenter: parent.verticalCenter
                                color: "#78787A"
                            }
                            Text {
                                text: model.sizeText
                                font.pixelSize: 12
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
                            else
                                root.library.selectIndex(index)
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
            anchors.verticalCenter: parent.verticalCenter
            anchors.left: parent.left
            anchors.leftMargin: 16
            text: root.library && root.library.selectionMode
                  ? qsTr("已选择 %1 项").arg(root.library.selectedVideoPaths.length)
                  : root.library ? qsTr("本次共导入%1条视频").arg(root.library.importedCount)
                                 : qsTr("本次共导入0条视频")
            font.pixelSize: 12
            font.family: "Alibaba PuHuiTi 3.0"
            color: "#80FFFFFF"
        }
        ImageButton {
            anchors.verticalCenter: parent.verticalCenter
            anchors.right: parent.right
            anchors.rightMargin: 16
            source: "qrc:/images/delete.png"
            onClicked: {
                if (!root.library) return
                if (!root.library.selectionMode) {
                    root.library.selectionMode = true
                    root.library.selectedVideoPaths = []
                } else if (root.library.selectedVideoPaths.length > 0) {
                    root.library.deleteSelectedVideos()
                } else {
                    root.library.selectionMode = false
                }
            }
        }
    }
}
