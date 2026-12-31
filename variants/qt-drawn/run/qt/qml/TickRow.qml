import QtQuick
import QtQuick.Shapes

// 켜고 끄는 한 줄. 브라우저의 13px 체크상자 모양이고, 줄 어디를 눌러도 바뀝니다.
Item {
    id: root

    property string text
    property bool checked: false

    implicitHeight: words.implicitHeight

    Rectangle {
        y: 5.5
        width: 13
        height: 13
        radius: root.checked ? 2 : 2.5
        color: root.checked ? "#0075ff" : "#ffffff"
        border.width: root.checked ? 0 : 1
        border.color: "#767676"

        Shape {
            anchors.fill: parent
            visible: root.checked

            ShapePath {
                strokeColor: "#ffffff"
                strokeWidth: 2.1
                fillColor: "transparent"
                PathSvg { path: "M 2.6 6.5 L 5.2 9.1 L 10.4 2.6" }
            }
        }
    }

    Words {
        id: words
        x: 13 + 10
        width: root.width - x
        wraps: true
        text: root.text
    }

    Press {
        label: root.text
        Accessible.role: Accessible.CheckBox
        Accessible.checkable: true
        Accessible.checked: root.checked
        onClicked: root.checked = !root.checked
    }
}
