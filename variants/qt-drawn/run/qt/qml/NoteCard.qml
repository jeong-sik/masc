import QtQuick

// 제목 아래에 무엇이든 담는 상자. 안에 넣는 것은 width: parent.width를 줍니다.
Item {
    id: root

    property string title
    default property alias content: body.data

    implicitHeight: 18 + body.implicitHeight + 20

    // box-shadow: 0 1px 3px #2b1a1022 를 옅은 층 셋으로 흉내 냅니다.
    // (QML의 색은 #AARRGGBB 순서입니다.)
    Repeater {
        model: 3

        Rectangle {
            required property int index
            readonly property int grow: index - 1

            x: -grow
            y: 1 - grow
            width: root.width + 2 * grow
            height: root.height + 2 * grow
            radius: 12 + grow
            color: "#0b2b1a10"
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: 12
        color: "#ffffff"
    }

    Column {
        id: body
        x: 16
        y: 18
        width: root.width - 32
        spacing: 12

        Words {
            width: parent.width
            wraps: true
            text: root.title
            font: typefaces.cardTitle
            line: 22.1
            Accessible.role: Accessible.Heading
            Accessible.name: root.title
        }
    }
}
