import QtQuick 2.15
import QtQuick.Controls 2.15

Item {
    id: dialog
    anchors.fill: parent
    z: 10000
    visible: opacity > 0
    opacity: progress ? 1 : 0

    property var progress: null
    // Keep the last update while fading out. Switching to a different running
    // video replaces the whole snapshot, including the percentage, at once.
    property var displayed: null
    readonly property int percent: displayed ? displayed.percent : -1
    onProgressChanged: if (progress) displayed = progress
    Behavior on opacity { NumberAnimation { duration: 180 } }

    Rectangle {
        anchors.fill: parent
        color: "#80000000"
    }

    Rectangle {
        id: panel
        objectName: "analysisProgressPanel"
        anchors.centerIn: parent
        width: Math.max(0, Math.min(380, parent.width - 32))
        height: content.implicitHeight + 44
        radius: 10
        color: "#2A2A2B"
        border.color: "#49494D"

        Column {
            id: content
            anchors.centerIn: parent
            width: Math.max(0, panel.width - 48)
            spacing: 14

            Item {
                width: parent.width
                height: Math.max(stage.implicitHeight, percentage.height)
                Text {
                    id: stage
                    objectName: "analysisStage"
                    anchors.left: parent.left
                    anchors.right: percentage.left
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    text: dialog.displayed ? dialog.displayed.status : ""
                    color: "#FFFFFF"
                    font.pixelSize: 18
                    font.weight: Font.DemiBold
                    wrapMode: Text.Wrap
                }
                Row {
                    id: percentage
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 6
                    visible: dialog.percent >= 0
                    Text {
                        visible: content.width >= 288
                        anchors.baseline: percentText.baseline
                        text: qsTr("总进度")
                        color: "#BCC4D0"
                        font.pixelSize: 14
                    }
                    Text {
                        id: percentText
                        objectName: "analysisPercent"
                        text: dialog.percent >= 0 ? dialog.percent + "%" : ""
                        color: "#80AFFF"
                        font.pixelSize: 20
                        font.weight: Font.DemiBold
                    }
                }
            }

            ProgressBar {
                id: bar
                objectName: "analysisProgressBar"
                width: parent.width
                height: 8
                padding: 0
                to: 100
                value: Math.max(0, dialog.percent)
                indeterminate: dialog.percent < 0
                Accessible.name: stage.text + "，" + detail.text
                background: Rectangle { radius: 4; color: "#464A51" }
                contentItem: Item {
                    clip: true
                    Rectangle {
                        radius: 4
                        color: "#478BFF"
                        height: parent.height
                        width: parent.width * (bar.indeterminate ? 0.32 : bar.position)
                        x: bar.indeterminate ? (parent.width + width) * sweep - width : 0
                        property real sweep: 0
                        NumberAnimation on sweep {
                            from: 0
                            to: 1
                            duration: 1200
                            loops: Animation.Infinite
                            running: bar.indeterminate && dialog.visible
                        }
                    }
                }
            }

            Text {
                id: detail
                objectName: "analysisProgressDetail"
                width: parent.width
                text: dialog.displayed ? dialog.displayed.detail : ""
                visible: text.length > 0
                color: "#C4CAD4"
                font.pixelSize: 15
                wrapMode: Text.Wrap
            }
        }
    }
}
