import QtQuick
import QtQuick.Shapes

// 빵 하나와 그 값.
Item {
    id: root

    property string name
    property string note
    property string price
    signal opened

    // 위 선 1 + 위 여백 14 + 내용 + 아래 여백 14
    readonly property real inner: Math.max(28, said.height, cost.height)
    implicitHeight: inner + 29
    opacity: area.pressed ? 0.7 : 1

    Rectangle {
        width: root.width
        height: 1
        color: "#ecd9b8"
    }

    // 48x32 그림을 40x28 자리에 비율대로 넣습니다.
    Shape {
        width: 48
        height: 32
        y: 15 + (root.inner - 28) / 2 + 2 / 3
        scale: 40 / 48
        transformOrigin: Item.TopLeft

        ShapePath {
            strokeColor: "transparent"
            fillColor: "#b06c34"
            PathSvg { path: "M 4 28 C 4 12 12 4 24 4 C 36 4 44 12 44 28 Z" }
        }
    }

    Column {
        id: said
        x: 40 + 14
        y: 15 + (root.inner - height) / 2
        width: root.width - x - 14 - cost.width
        spacing: 2

        Words {
            width: parent.width
            wraps: true
            text: root.name
            font: typefaces.loafName
            above: 0.9559
            below: 0.244
        }
        Words {
            width: parent.width
            wraps: true
            text: root.note
            font: typefaces.small
            line: 20.3
            color: "#6b4a33"
        }
    }

    Words {
        id: cost
        x: root.width - width
        y: 15 + (root.inner - height) / 2
        width: implicitWidth
        text: root.price + "원"
        font: typefaces.price
    }

    Press {
        id: area
        label: root.name + ", " + root.price + "원"
        Accessible.role: Accessible.Link
        onClicked: root.opened()
    }
}
