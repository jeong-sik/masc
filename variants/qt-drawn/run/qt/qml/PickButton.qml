import QtQuick

// 누르면 한 번에 끝나는 단추. quiet는 바탕이 없는 모양입니다.
Item {
    id: root

    property string text
    property bool quiet: false
    signal picked

    implicitWidth: words.implicitWidth + 42
    implicitHeight: 48
    opacity: area.pressed ? 0.7 : 1

    Rectangle {
        anchors.fill: parent
        radius: 10
        color: root.quiet ? "transparent" : "#2b1a10"
        border.width: 1
        border.color: "#2b1a10"
    }

    Words {
        id: words
        anchors.centerIn: parent
        text: root.text
        font: typefaces.label
        line: 22.4
        color: root.quiet ? "#2b1a10" : "#faf3e6"
    }

    Press {
        id: area
        label: root.text
        onClicked: root.picked()
    }
}
