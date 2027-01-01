// 체크 상자 한 줄. 줄 어디를 눌러도 바뀝니다.
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Shapes

CheckBox {
    id: control

    property alias isOn: control.checked

    padding: 0
    spacing: 10
    implicitWidth: implicitContentWidth
    implicitHeight: implicitContentHeight

    // 브라우저의 기본 체크 상자를 그림(drawings/390.webp)에 맞춰 그립니다.
    indicator: Rectangle {
        implicitWidth: 13
        implicitHeight: 13
        x: 0
        y: (control.height - height) / 2
        radius: 2.5
        color: control.checked ? "#0075ff" : Theme.white
        border.width: control.checked ? 0 : 1
        border.color: "#767676"

        Shape {
            anchors.fill: parent
            visible: control.checked
            layer.enabled: true
            layer.samples: 4

            ShapePath {
                strokeColor: Theme.white
                strokeWidth: 2
                fillColor: "transparent"
                startX: 2.5
                startY: 6.5
                PathLine { x: 5.3; y: 9.3 }
                PathLine { x: 10.5; y: 3.5 }
            }
        }

        Box {
            anchors.fill: parent
            radius: 2.5
            ring: control.visualFocus
        }
    }

    contentItem: Item {
        implicitWidth: 13 + control.spacing + label.implicitWidth
        implicitHeight: Math.max(24, label.implicitHeight)

        Words {
            id: label
            x: 13 + control.spacing
            width: parent.width - x
            anchors.verticalCenter: parent.verticalCenter
            text: control.text
        }
    }
}
