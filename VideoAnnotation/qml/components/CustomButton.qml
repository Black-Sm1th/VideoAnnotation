import QtQuick 2.15
import QtQuick.Controls 2.15

AbstractButton {
    id: customButton
    
    // 可配置属性
    property int buttonWidth: implicitContentWidth + 20
    property int buttonHeight: 40
    property color borderColor: "#E0E0E0"
    property color textColor: "#E5FFFFFF"
    property color backgroundColor: "#3C7EFF"
    property int fontSize: 18
    text: qsTr("按钮")
    property string iconSource: ""  // 图标路径，为空则不显示图标
    property int borderWidth: 0
    property int buttonRadius: 8
    property int iconSize: 0
    property int iconSpacing: 8
    property real iconOpacity: 1
    readonly property bool containsMouse: hovered
    property color disabledBackgroundColor: "#EBEDF0"
    property color disabledTextColor: "#73000000"
    property bool animatePress: true
    property string accessibleName: text
    // 渐变相关属性
    property bool useGradient: false  // 是否使用渐变背景
    property color gradientStartColor: "#3C7EFF"
    property color gradientEndColor: "#572499"
    property bool animateGradient: false  // 是否动画渐变
    // hover和pressed状态的颜色
    property color hoverBackgroundColor: Qt.lighter(backgroundColor, 1.1)
    property color pressedBackgroundColor: Qt.darker(backgroundColor, 1.1)
    property color hoverBorderColor: Qt.darker(borderColor, 1.2)
    property color pressedBorderColor: Qt.darker(borderColor, 1.4)
    property color hoverTextColor: textColor
    property color pressedTextColor: textColor
    
    implicitWidth: buttonWidth
    implicitHeight: buttonHeight
    padding: 0
    hoverEnabled: true
    focusPolicy: Qt.TabFocus
    Accessible.name: accessibleName

    Keys.onShortcutOverride: function(event) {
        if (event.key === Qt.Key_Space) event.accepted = true
    }
    Keys.onReturnPressed: clicked()
    Keys.onEnterPressed: clicked()

    HoverHandler { cursorShape: Qt.PointingHandCursor }

    background: Rectangle {
        color: !customButton.enabled ? customButton.disabledBackgroundColor
             : customButton.down ? customButton.pressedBackgroundColor
             : customButton.hovered ? customButton.hoverBackgroundColor : customButton.backgroundColor
        border.color: !customButton.enabled ? "transparent"
                    : customButton.visualFocus ? "#8FB4E6"
                    : customButton.down ? customButton.pressedBorderColor
                    : customButton.hovered ? customButton.hoverBorderColor : customButton.borderColor
        border.width: customButton.enabled ? Math.max(customButton.visualFocus ? 1 : 0, customButton.borderWidth) : 0
        radius: customButton.buttonRadius

        Behavior on color {
            ColorAnimation { duration: 150; easing.type: Easing.OutQuad }
        }
        Behavior on border.color {
            ColorAnimation { duration: 150; easing.type: Easing.OutQuad }
        }
    }

    // 渐变背景层
    Item {
        id: gradientLayer
        anchors.fill: parent
        visible: customButton.useGradient
        z: -1
        
        Rectangle {
            id: gradientRect
            anchors.fill: parent
            radius: buttonRadius
            clip: true
            
            gradient: Gradient {
                orientation: Gradient.Horizontal  // 水平渐变（左到右）
                GradientStop { 
                    position: 0.0
                    color: gradientStartColor 
                }
                GradientStop { 
                    position: 1.0
                    color: gradientEndColor 
                }
            }
            
            // 动画光效层（水平移动）
            Rectangle {
                id: shineLayer
                width: parent.width * 2
                height: parent.height
                x: animateGradient ? shineAnimation.xPosition : -parent.width
                gradient: Gradient {
                    orientation: Gradient.Horizontal  // 水平渐变
                    GradientStop { position: 0.0; color: "transparent" }
                    GradientStop { position: 0.4; color: "transparent" }
                    GradientStop { position: 0.5; color: Qt.rgba(1, 1, 1, 0.2) }
                    GradientStop { position: 0.6; color: "transparent" }
                    GradientStop { position: 1.0; color: "transparent" }
                }
                
                SequentialAnimation {
                    id: shineAnimation
                    running: animateGradient
                    loops: Animation.Infinite
                    property real xPosition: -gradientRect.width
                    
                    PauseAnimation { duration: 300 }
                    NumberAnimation {
                        target: shineAnimation
                        property: "xPosition"
                        from: -gradientRect.width
                        to: gradientRect.width
                        duration: 1500
                        easing.type: Easing.InOutQuad
                    }
                    PauseAnimation { duration: 300 }
                }
            }
        }
    }
    
    // 按钮内容（图标+文字）
    contentItem: Item {
        implicitWidth: contentRow.implicitWidth
        implicitHeight: contentRow.implicitHeight

        Row {
            id: contentRow
            anchors.centerIn: parent
            spacing: customButton.iconSource !== "" ? customButton.iconSpacing : 0
        
            Image {
                source: customButton.iconSource
                visible: customButton.iconSource !== ""
                width: customButton.iconSize > 0 ? customButton.iconSize : implicitWidth
                height: customButton.iconSize > 0 ? customButton.iconSize : implicitHeight
                fillMode: Image.PreserveAspectFit
                opacity: customButton.iconOpacity
                anchors.verticalCenter: parent.verticalCenter
            }

            Text {
                text: customButton.text
                visible: text.length > 0
                font.pixelSize: customButton.fontSize
                font.family: "Alibaba PuHuiTi 3.0"
                color: !customButton.enabled ? customButton.disabledTextColor
                     : customButton.down ? customButton.pressedTextColor
                     : customButton.hovered ? customButton.hoverTextColor : customButton.textColor
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }

    Behavior on scale {
        NumberAnimation {
            duration: 100
            easing.type: Easing.OutQuad
        }
    }
    
    // 按下时的缩放效果
    states: [
        State {
            name: "pressed"
            when: customButton.down && customButton.animatePress
            PropertyChanges {
                target: customButton
                scale: 0.98
            }
        }
    ]
    
    transitions: [
        Transition {
            to: "pressed"
            NumberAnimation {
                property: "scale"
                duration: 50
                easing.type: Easing.OutQuad
            }
        },
        Transition {
            from: "pressed"
            NumberAnimation {
                property: "scale"
                duration: 100
                easing.type: Easing.OutBack
            }
        }
    ]
} 
