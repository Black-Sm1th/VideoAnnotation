import QtQuick 2.15
import QtQuick.Window 2.15
import QtQuick.Controls 2.15
import QtQml 2.15
import "./components"

Column {
    id: root

    property var library: null
    signal editFrameRequested(string kind, Item anchor)

    height: parent.height
    width: parent.width

    // Keep these IDs and colors aligned with the model's class_mapping.py.
    readonly property var segmentationClasses: [
        { id: 1, color: "#FF3333", name: "抓取器" },
        { id: 2, color: "#FF6633", name: "双极 bipolar" },
        { id: 3, color: "#FF9933", name: "钩 hook" },
        { id: 4, color: "#FFBB33", name: "剪刀 scissors" },
        { id: 5, color: "#FFEE33", name: "夹子 clipper" },
        { id: 6, color: "#DDFF33", name: "冲洗器 irrigator" },
        { id: 7, color: "#FFAEAE", name: "纱布 gauze" },
        { id: 8, color: "#AAFF33", name: "胆囊" },
        { id: 9, color: "#3399FF", name: "肝脏" },
        { id: 10, color: "#9933FF", name: "标本袋" }
    ]
    property var legendGroups: {
        var data = root.library ? root.library.currentAnalysis : null
        var rows = data && data.segmentationRows ? data.segmentationRows : []
        var index = root.library ? root.library.activeFrameIndex : -1
        var ids = index >= 0 && index < rows.length ? String(rows[index]).split(/\s+/) : []
        var found = {}
        for (var i = 0; i < ids.length; ++i) {
            var id = Number(ids[i])
            if (id > 0) found[id] = true
        }
        var items = []
        for (var c = 0; c < segmentationClasses.length; ++c) {
            var item = segmentationClasses[c]
            if (found[item.id]) items.push(item)
        }
        if (data && items.length === 0)
            items.push({ color: "#A0A0A0", name: "本帧无目标" })
        else if (!data)
            items.push({ color: "#A0A0A0", name: "等待分析" })
        return [{ title: "本帧分割类别", expanded: true, items: items }]
    }

    property var surgeryInfo: {
        var data = root.library ? root.library.currentAnalysis : null
        var index = root.library ? root.library.activeFrameIndex : 0
        return [
        { label: "结果帧", value: data ? (index + 1) + " / " + data.frames.length : "--" },
        { label: "本帧分割", value: data && data.segmentationRows && data.segmentationRows[index]
                                  ? (function() {
                                      var ids = String(data.segmentationRows[index]).split(/\s+/)
                                      var names = []
                                      for (var i = 0; i < ids.length; ++i) {
                                          var id = Number(ids[i])
                                          for (var c = 0; c < root.segmentationClasses.length; ++c) {
                                              if (root.segmentationClasses[c].id === id)
                                                  names.push(root.segmentationClasses[c].name)
                                          }
                                      }
                                      return names.length ? names.join(" / ") : "无目标"
                                  })() : (data ? "无目标" : "等待分析") },
        { label: "AI分析", value: data ? "分割 / 动作 / 阶段" : "等待分析" }
        ]
    }

    // 标题栏
    Row {
        id: titleRow
        width: parent.width
        height: 62
        leftPadding: 16
        spacing: 8

        Rectangle {
            width: 18
            height: 18
            radius: 9
            color: "transparent"
            border.color: "#9A9A9A"
            border.width: 1.5
            anchors.verticalCenter: parent.verticalCenter
            Text {
                anchors.centerIn: parent
                text: "i"
                color: "#9A9A9A"
                font.pixelSize: 14
                font.weight: Font.Bold
                font.family: "Alibaba PuHuiTi 3.0"
            }
        }
        Text {
            text: "操作信息"
            font.weight: Font.Bold
            font.pixelSize: 22
            color: "#FFFFFF"
            font.family: "Alibaba PuHuiTi 3.0"
            anchors.verticalCenter: parent.verticalCenter
        }
    }

    ScrollView {
        id: scrollView
        clip: true
        width: parent.width
        height: parent.height - titleRow.height
        leftPadding: 16
        rightPadding: 16
        bottomPadding: 16
        ScrollBar.vertical.policy: ScrollBar.AsNeeded
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

        Column {
            width: scrollView.width - 32
            spacing: 16

            // 卡片一：标注图例
            Rectangle {
                width: parent.width
                color: "#2B2B2B"
                radius: 12
                height: legendColumn.height + 32

                Column {
                    id: legendColumn
                    width: parent.width - 32
                    x: 16
                    y: 16
                    spacing: 4

                    Text {
                        text: "标注图例"
                        font.pixelSize: 18
                        font.weight: Font.Bold
                        color: "#FFFFFF"
                        font.family: "Alibaba PuHuiTi 3.0"
                        bottomPadding: 8
                    }

                    Repeater {
                        model: root.legendGroups

                        delegate: Column {
                            id: groupColumn
                            width: legendColumn.width
                            property bool expanded: modelData.expanded

                            // 分组标题（可点击展开/收起）
                            Rectangle {
                                width: parent.width
                                height: 40
                                color: "transparent"

                                Text {
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: modelData.title
                                    font.pixelSize: 16
                                    color: "#C9C9C9"
                                    font.family: "Alibaba PuHuiTi 3.0"
                                }

                                Canvas {
                                    id: chevron
                                    width: 16
                                    height: 16
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    rotation: groupColumn.expanded ? 0 : 180
                                    Behavior on rotation {
                                        NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
                                    }
                                    onPaint: {
                                        var ctx = getContext("2d")
                                        ctx.reset()
                                        ctx.strokeStyle = "#9A9A9A"
                                        ctx.lineWidth = 1.5
                                        ctx.lineCap = "round"
                                        ctx.lineJoin = "round"
                                        ctx.beginPath()
                                        ctx.moveTo(4, 6)
                                        ctx.lineTo(8, 10)
                                        ctx.lineTo(12, 6)
                                        ctx.stroke()
                                    }
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: groupColumn.expanded = !groupColumn.expanded
                                }
                            }

                            // 分组内容（颜色 + 名称列表）
                            Column {
                                width: parent.width
                                visible: groupColumn.expanded
                                height: groupColumn.expanded ? implicitHeight : 0
                                Repeater {
                                    model: modelData.items
                                    delegate: Item {
                                        width: groupColumn.width
                                        height: 34
                                        Rectangle {
                                            width: 12
                                            height: 12
                                            radius: 6
                                            color: modelData.color
                                            anchors.left: parent.left
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        Text {
                                            text: modelData.name
                                            font.pixelSize: 16
                                            color: "#FFFFFF"
                                            font.family: "Alibaba PuHuiTi 3.0"
                                            anchors.right: parent.right
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 卡片二：手术信息增强
            Rectangle {
                width: parent.width
                color: "#2B2B2B"
                radius: 12
                height: infoColumn.height + 32

                Column {
                    id: infoColumn
                    width: parent.width - 32
                    x: 16
                    y: 16
                    spacing: 16

                    Text {
                        text: "手术信息增强"
                        font.pixelSize: 18
                        font.weight: Font.Bold
                        color: "#FFFFFF"
                        font.family: "Alibaba PuHuiTi 3.0"
                    }

                    Repeater {
                        model: ["phase", "action"]
                        delegate: Column {
                            width: infoColumn.width
                            spacing: 4
                            Item {
                                width: parent.width
                                height: 28
                                Text {
                                    id: fieldLabel
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: modelData === "phase" ? "手术阶段" : "当前动作"
                                    font.pixelSize: 18
                                    color: "#B8B8BA"
                                    font.family: "Alibaba PuHuiTi 3.0"
                                }
                                CustomButton {
                                    id: editButton
                                    objectName: "editFrame_" + modelData
                                    anchors.right: parent.right
                                    visible: root.library && root.library.currentAnalyzed && !root.library.historyLoading
                                    text: qsTr("修改")
                                    accessibleName: qsTr("修改当前结果帧的%1").arg(fieldLabel.text)
                                    buttonHeight: 28; buttonRadius: 4; fontSize: 14
                                    backgroundColor: "#283C57"; textColor: "#8FB4E6"
                                    onClicked: root.editFrameRequested(modelData, editButton)
                                }
                            }
                            Text {
                                objectName: "frameLabel_" + modelData
                                text: root.library ? root.library.currentTimelineLabel(modelData) : "等待分析"
                                width: parent.width
                                wrapMode: Text.Wrap
                                font.pixelSize: 22
                                color: "#FFFFFF"
                                font.family: "Alibaba PuHuiTi 3.0"
                            }
                        }
                    }

                    Repeater {
                        model: root.surgeryInfo
                        delegate: Column {
                            width: infoColumn.width
                            spacing: 4
                            Text {
                                text: modelData.label
                                font.pixelSize: 14
                                color: "#78787A"
                                font.family: "Alibaba PuHuiTi 3.0"
                            }
                            Text {
                                text: modelData.value
                                width: parent.width
                                wrapMode: Text.Wrap
                                font.pixelSize: 16
                                color: "#FFFFFF"
                                font.family: "Alibaba PuHuiTi 3.0"
                            }
                        }
                    }

                    Text {
                        visible: root.library && root.library.currentAnalysis
                        text: qsTr("打开本次分析结果文件夹")
                        font.pixelSize: 15
                        color: "#5794FF"
                        font.family: "Alibaba PuHuiTi 3.0"
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (root.library && root.library.currentAnalysis)
                                    fileHelper.openDir(root.library.currentAnalysis.resultDirectory)
                            }
                        }
                    }
                }
            }
        }
    }
}
