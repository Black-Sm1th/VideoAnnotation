import QtQuick 2.9
import QtQuick.Controls 2.2
import QtGraphicalEffects 1.0
import "qrc:/components" as Shared

// 确认对话框组件
Item {
    id: confirmDialog
    anchors.fill: parent
    z: 10000
    visible: false
    // 可配置属性
    property string title: qsTr("提示")
    property string message: qsTr("确定要执行此操作吗？")
    property string confirmText: qsTr("确定")
    property string cancelText: qsTr("取消")
    property color maskColor: "#80000000"
    property color dialogBackgroundColor: "#2A2A2B"
    property color titleColor: "#F2F2F2"
    property color messageColor: "#C8C8C8"
    property color confirmButtonColor: "#006BFF"
    property color cancelButtonColor: "#3A3A3C"
    property color confirmTextColor: "#FFFFFF"
    property color cancelTextColor: "#E0E0E0"
    property int dialogWidth: 400
    property int dialogRadius: 6
    property int recRadius: 6
    // 信号
    signal confirmed()
    signal cancelled()
    signal closed()
    
    // 背景遮罩
    Rectangle {
        id: maskBackground
        anchors.fill: parent
        color: maskColor
        opacity: 0
        radius: recRadius
        // 点击遮罩关闭对话框
        MouseArea {
            anchors.fill: parent
            onClicked: {
                close()
            }
        }
        
        // 遮罩淡入动画
        Behavior on opacity {
            NumberAnimation {
                duration: 300
                easing.type: Easing.OutQuad
            }
        }
    }
    
    // 对话框主体
    Rectangle {
        id: dialogContainer
        width: dialogWidth
        height: Math.min(confirmDialog.height - 40, Math.max(240, titleText.implicitHeight + Math.min(messageText.implicitHeight, confirmDialog.height * 0.55) + 128))
        radius: dialogRadius
        color: dialogBackgroundColor
        anchors.centerIn: parent
        
        // 初始状态
        opacity: 0
        scale: 0.8
        
        // 轻微边框效果
        border.width: 1
        border.color: "#414143"
        
        Column {
            id: dialogContent
            anchors.fill: parent
            anchors.margins: 24
            spacing: 20
            
            // 标题
            Text {
                id: titleText
                text: title
                font.family: "Alibaba PuHuiTi 3.0"
                font.pixelSize: 18
                font.weight: Font.Medium
                color: titleColor
                width: parent.width
                wrapMode: Text.WrapAnywhere
            }
            
            // 消息内容
            Flickable {
                id: messageFlickable
                width: parent.width
                height: Math.max(80, Math.min(messageText.implicitHeight, dialogContainer.height - titleText.implicitHeight - 128))
                contentHeight: messageText.implicitHeight
                clip: true
                flickableDirection: Flickable.VerticalFlick
                boundsBehavior: Flickable.StopAtBounds

                Text {
                    id: messageText
                    width: messageFlickable.width
                    text: message
                    font.family: "Alibaba PuHuiTi 3.0"
                    font.pixelSize: 14
                    color: messageColor
                    wrapMode: Text.WrapAnywhere
                    lineHeight: 1.4
                }
            }
            
            // 按钮区域
            Row {
                width: parent.width
                height: 40
                spacing: 12
                layoutDirection: Qt.RightToLeft
                
                // 确定按钮
                Shared.CustomButton {
                    id: confirmButton
                    buttonWidth: 84
                    buttonHeight: 40
                    text: confirmText
                    fontSize: 14
                    buttonRadius: 6
                    borderWidth: 0
                    backgroundColor: confirmButtonColor
                    textColor: confirmTextColor
                    onClicked: {
                        confirmed()
                        close()
                    }
                }
                
                // 取消按钮
                Shared.CustomButton {
                    id: cancelButton
                    buttonWidth: 84
                    buttonHeight: 40
                    text: cancelText
                    fontSize: 14
                    buttonRadius: 6
                    borderWidth: 1
                    borderColor: "#4A4A4C"
                    backgroundColor: cancelButtonColor
                    textColor: cancelTextColor
                    onClicked: {
                        cancelled()
                        close()
                    }
                }
            }
        }
    }
    
    // 显示动画
    ParallelAnimation {
        id: showAnimation
        
        NumberAnimation {
            target: maskBackground
            property: "opacity"
            from: 0
            to: 1
            duration: 300
            easing.type: Easing.OutQuad
        }
        
        NumberAnimation {
            target: dialogContainer
            property: "opacity"
            from: 0
            to: 1
            duration: 300
            easing.type: Easing.OutQuad
        }
        
        NumberAnimation {
            target: dialogContainer
            property: "scale"
            from: 0.8
            to: 1.0
            duration: 300
            easing.type: Easing.OutBack
        }
    }
    
    // 隐藏动画
    ParallelAnimation {
        id: hideAnimation
        
        NumberAnimation {
            target: maskBackground
            property: "opacity"
            from: 1
            to: 0
            duration: 200
            easing.type: Easing.InQuad
        }
        
        NumberAnimation {
            target: dialogContainer
            property: "opacity"
            from: 1
            to: 0
            duration: 200
            easing.type: Easing.InQuad
        }
        
        NumberAnimation {
            target: dialogContainer
            property: "scale"
            from: 1.0
            to: 0.8
            duration: 200
            easing.type: Easing.InBack
        }
        
        onStopped: {
            confirmDialog.visible = false
            closed()
        }
    }
    
    // 键盘事件处理
    Keys.onPressed: {
        if (event.key === Qt.Key_Escape) {
            cancelled()
            close()
            event.accepted = true
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            confirmed()
            close()
            event.accepted = true
        }
    }
    
    // 显示对话框
    function show() {
        confirmDialog.visible = true
        confirmDialog.forceActiveFocus()
        showAnimation.start()
    }
    
    // 关闭对话框
    function close() {
        hideAnimation.start()
    }
}
