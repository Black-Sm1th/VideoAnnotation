import QtQuick 2.15
import QtQuick.Controls 2.15
import QtQuick.Layouts 1.15
import QtQml 2.15
import QtMultimedia 5.15
import "./components"

Rectangle {
    id: root
    color: "#151515"
    property var folder: null
    property var items: []
    property var activeItem: null
    signal backRequested()
    signal locateRequested(var item)
    signal itemsChangedOnDisk()
    signal operationFailed(string message)

    function refresh() {
        items = folder ? fileHelper.masterShotItems(folder.directory) : []
        if (activeItem && !items.some(function(item) { return item.path === activeItem.path }))
            activeItem = null
    }

    function formatTime(ms) {
        var seconds = Math.floor(ms / 1000)
        var h = Math.floor(seconds / 3600)
        var m = Math.floor(seconds / 60) % 60
        var s = seconds % 60
        function pad(value) { return value < 10 ? "0" + value : String(value) }
        return (h > 0 ? pad(h) + ":" : "") + pad(m) + ":" + pad(s)
    }

    function timeText(item) {
        if (item.startMs < 0) return qsTr("时间未知")
        var result = formatTime(item.startMs)
        return item.endMs >= 0 ? result + " – " + formatTime(item.endMs) : result
    }

    onFolderChanged: refresh()
    onVisibleChanged: if (!visible) activeItem = null

    Shortcut {
        sequence: "Esc"
        enabled: !!root.activeItem
        onActivated: root.activeItem = null
    }

    Column {
        anchors.fill: parent
        anchors.margins: 18
        spacing: 16

        Row {
            id: heading
            width: parent.width
            height: 38
            spacing: 14
            CustomButton {
                objectName: "masterBackButton"
                buttonWidth: 78; buttonHeight: 34; fontSize: 14
                text: root.activeItem ? qsTr("返回列表") : qsTr("返回视频")
                backgroundColor: "#303030"
                onClicked: {
                    if (root.activeItem) root.activeItem = null
                    else root.backRequested()
                }
            }
            Text {
                width: Math.max(100, parent.width - 200)
                anchors.verticalCenter: parent.verticalCenter
                text: root.activeItem
                    ? (root.activeItem.isVideo ? qsTr("视频片段 · %1") : qsTr("图片 · %1")).arg(root.activeItem.name)
                    : root.folder ? root.folder.name + qsTr(" · 大师镜头") : qsTr("大师镜头")
                color: "white"; font.pixelSize: 18; font.bold: true
                elide: Text.ElideMiddle
            }
            Text {
                visible: !root.activeItem
                anchors.verticalCenter: parent.verticalCenter
                text: qsTr("医生保存 %1").arg(root.items.length)
                color: "#999999"; font.pixelSize: 14
            }
            CustomButton {
                objectName: "masterLocateSourceButton"
                visible: !!root.activeItem && root.activeItem.startMs >= 0 && !!root.folder && !!root.folder.videoPath
                text: qsTr("定位原视频")
                buttonHeight: 34; fontSize: 14
                backgroundColor: "#303030"
                onClicked: root.locateRequested(root.activeItem)
            }
        }

        ScrollView {
            id: masterScroll
            visible: !root.activeItem
            width: parent.width
            height: parent.height - heading.height - parent.spacing
            clip: true
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
            ScrollBar.vertical.policy: ScrollBar.AsNeeded

            Column {
                width: masterScroll.availableWidth
                spacing: 14
                Text { text: qsTr("AI 自动提取"); color: "#EEEEEE"; font.pixelSize: 16; font.bold: true }
                Text { text: qsTr("暂无自动提取的大师镜头"); color: "#8A8A8A"; font.pixelSize: 14 }
                Text { text: qsTr("医生保存"); color: "#EEEEEE"; font.pixelSize: 16; font.bold: true; topPadding: 8 }
                Text {
                    visible: root.items.length > 0
                    text: qsTr("双击图片查看大图，点击视频片段播放。")
                    width: parent.width
                    wrapMode: Text.Wrap
                    color: "#8A8A8A"; font.pixelSize: 13
                }
                Text {
                    visible: root.items.length === 0
                    text: qsTr("还没有保存的镜头，可在播放器或时间轴中保存。")
                    color: "#8A8A8A"; font.pixelSize: 14
                }

                Flow {
                    id: cards
                    width: parent.width
                    spacing: 12
                    property int columns: Math.max(1, Math.min(4, Math.floor((width + spacing) / 220)))
                    Repeater {
                        objectName: "masterCardsRepeater"
                        model: root.visible ? root.items : []
                        delegate: Rectangle {
                            id: card
                            objectName: "masterShotCard"
                            property var entry: modelData
                            property url previewUrl
                            width: Math.floor((cards.width - (cards.columns - 1) * cards.spacing) / cards.columns)
                            height: thumbnail.height + 104
                            color: "#242424"; radius: 6; border.color: "#393939"

                            Connections {
                                target: card.entry.isVideo ? fileHelper : null
                                function onVideoPreviewReady(videoPath, previewUrl) {
                                    if (videoPath === card.entry.path) card.previewUrl = previewUrl
                                }
                            }
                            Component.onCompleted: {
                                if (entry.isVideo) fileHelper.requestVideoPreview(entry.path, true)
                            }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (card.entry.isVideo) root.activeItem = card.entry
                                onDoubleClicked: root.activeItem = card.entry
                            }
                            Rectangle {
                                id: thumbnail
                                anchors.top: parent.top
                                width: parent.width
                                height: Math.max(100, width * 0.56)
                                color: "#101010"
                                Image {
                                    objectName: "masterShotPreview"
                                    anchors.fill: parent
                                    source: card.entry.isVideo ? card.previewUrl : card.entry.url
                                    sourceSize.width: card.entry.isVideo ? 480 : -1
                                    fillMode: Image.PreserveAspectFit
                                    asynchronous: true
                                    cache: false
                                }
                                Rectangle {
                                    anchors.centerIn: parent
                                    visible: card.entry.isVideo
                                    width: 44; height: 44; radius: 22; color: "#99000000"
                                    Text {
                                        anchors.centerIn: parent
                                        anchors.horizontalCenterOffset: 2
                                        text: "▶"; color: "white"; font.pixelSize: 22
                                    }
                                }
                            }
                            Column {
                                anchors.top: thumbnail.bottom
                                anchors.left: parent.left; anchors.right: parent.right
                                anchors.margins: 9
                                spacing: 5
                                Text {
                                    width: parent.width
                                    text: card.entry.name
                                    color: "#FFFFFF"; font.pixelSize: 14; font.bold: true
                                    elide: Text.ElideMiddle
                                }
                                Text {
                                    width: parent.width
                                    text: (card.entry.isVideo ? qsTr("视频片段") : qsTr("图片")) + " · " + root.timeText(card.entry)
                                    color: "#999999"; font.pixelSize: 14
                                    elide: Text.ElideRight
                                }
                                Row {
                                    spacing: 4
                                    Repeater {
                                        objectName: "masterCardActions"
                                        model: [card.entry.isVideo ? qsTr("播放") : qsTr("打开"),
                                                qsTr("重命名"), qsTr("定位文件"), qsTr("删除")]
                                        delegate: CustomButton {
                                            id: cardAction
                                            buttonWidth: Math.max(38, implicitContentWidth + 8)
                                            buttonHeight: 28; fontSize: 14
                                            text: modelData
                                            backgroundColor: "transparent"
                                            hoverBackgroundColor: "#444444"
                                            onClicked: {
                                                if (index === 0) {
                                                    root.activeItem = card.entry
                                                } else if (index === 1) {
                                                    renameDialog.anchorItem = cardAction
                                                    renameDialog.entry = card.entry
                                                    renameField.text = card.entry.name
                                                    renameDialog.open()
                                                    renameField.selectAll()
                                                } else if (index === 2) {
                                                    if (!fileHelper.revealInExplorer(card.entry.path))
                                                        root.operationFailed(qsTr("无法定位文件。"))
                                                } else {
                                                    deleteDialog.entry = card.entry
                                                    deleteDialog.open()
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        Loader {
            width: parent.width
            height: parent.height - heading.height - parent.spacing
            visible: !!root.activeItem
            sourceComponent: !root.activeItem ? null : root.activeItem.isVideo ? clipView : imageView
        }

        Component {
            id: imageView
            Rectangle {
                color: "#101010"
                Image {
                    id: savedImage
                    objectName: "masterShotImage"
                    anchors.fill: parent
                    source: root.activeItem ? root.activeItem.url : ""
                    fillMode: Image.PreserveAspectFit
                    asynchronous: true
                    cache: false
                }
                Text {
                    anchors.centerIn: parent
                    visible: savedImage.status === Image.Error
                    color: "#EEEEEE"; font.pixelSize: 15
                    text: qsTr("无法打开图片，请检查已保存的图片文件。")
                }
            }
        }

        // 视频片段已裁剪为独立文件，播放和拖动均使用片段自身的时间轴。
        Component {
            id: clipView
            Rectangle {
                color: "#101010"
                MediaPlayer {
                    id: clipPlayer
                    objectName: "masterClipPlayer"
                    source: root.activeItem ? root.activeItem.url : ""
                    autoPlay: true
                    notifyInterval: 50

                    function togglePlayback() {
                        if (playbackState === MediaPlayer.PlayingState) pause()
                        else {
                            if (status === MediaPlayer.EndOfMedia) seek(0)
                            play()
                        }
                    }
                }
                VideoOutput {
                    anchors.fill: parent
                    anchors.bottomMargin: controls.height + 20
                    source: clipPlayer
                    fillMode: VideoOutput.PreserveAspectFit
                    flushMode: VideoOutput.LastFrame
                }
                Text {
                    anchors.centerIn: parent
                    visible: clipPlayer.error !== MediaPlayer.NoError
                    color: "#EEEEEE"; font.pixelSize: 15
                    text: qsTr("无法播放该片段，请检查已保存的视频文件。")
                }
                RowLayout {
                    id: controls
                    anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom
                    anchors.margins: 10
                    spacing: 12
                    CustomButton {
                        text: clipPlayer.playbackState === MediaPlayer.PlayingState ? qsTr("暂停")
                            : clipPlayer.status === MediaPlayer.EndOfMedia ? qsTr("重播") : qsTr("播放")
                        buttonHeight: 32; fontSize: 14
                        enabled: clipPlayer.error === MediaPlayer.NoError
                        onClicked: clipPlayer.togglePlayback()
                    }
                    Slider {
                        id: progress
                        objectName: "masterClipProgress"
                        Layout.fillWidth: true
                        enabled: clipPlayer.seekable && clipPlayer.duration > 0
                        to: Math.max(1, clipPlayer.duration)
                        onMoved: if (!pressed) clipPlayer.seek(Math.round(value))
                        onPressedChanged: if (!pressed) clipPlayer.seek(Math.round(value))
                        Binding on value {
                            when: !progress.pressed
                            value: clipPlayer.position
                            restoreMode: Binding.RestoreNone
                        }
                    }
                    Text {
                        text: root.formatTime(progress.pressed ? progress.value : clipPlayer.position)
                            + " / " + root.formatTime(clipPlayer.duration)
                        color: "#EEEEEE"; font.pixelSize: 14
                    }
                }
                Shortcut { sequence: "Space"; onActivated: clipPlayer.togglePlayback() }
            }
        }
    }

    AnchoredPopup {
        id: renameDialog
        objectName: "renameMasterDialog"
        property var entry: null
        preferredWidth: 440
        modal: true
        title: qsTr("重命名大师镜头")
        header: DialogHeader { titleText: renameDialog.title }
        footer: DialogFooter {
            objectName: "renameMasterFooter"
            onAccepted: {
                var error = fileHelper.renameMasterShot(renameDialog.entry.path, renameField.text)
                if (error) root.operationFailed(error)
                else root.itemsChangedOnDisk()
                renameDialog.accept()
            }
            onRejected: renameDialog.reject()
        }
        background: Rectangle { color: "#2A2A2B"; radius: 6; border.color: "#414143" }
        body: TextField {
            id: renameField
            width: renameDialog.availableWidth
            objectName: "renameMasterField"
            selectByMouse: true
            color: "#FFFFFF"
            background: Rectangle { color: "#1B1B1B"; border.color: "#555555"; radius: 4 }
            onAccepted: renameDialog.footer.accepted()
        }
    }

    AnchoredPopup {
        id: deleteDialog
        objectName: "deleteMasterDialog"
        centered: true
        property var entry: null
        preferredWidth: 440
        modal: true
        title: qsTr("删除大师镜头")
        header: DialogHeader { titleText: deleteDialog.title }
        footer: DialogFooter {
            objectName: "deleteMasterFooter"
            acceptText: qsTr("删除")
            onAccepted: {
                var error = fileHelper.deleteMasterShot(deleteDialog.entry.path)
                if (error) root.operationFailed(error)
                else root.itemsChangedOnDisk()
                deleteDialog.accept()
            }
            onRejected: deleteDialog.reject()
        }
        background: Rectangle { color: "#2A2A2B"; radius: 6; border.color: "#414143" }
        body: Label {
            width: deleteDialog.availableWidth
            text: deleteDialog.entry ? qsTr("确定删除“%1”吗？此操作无法撤销。").arg(deleteDialog.entry.name) : ""
            wrapMode: Text.Wrap; color: "#E6E6E6"
        }
    }
}
