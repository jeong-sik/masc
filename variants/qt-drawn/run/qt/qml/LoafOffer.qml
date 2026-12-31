import QtQuick

// 한 줄 제안과 그것을 받는 단추.
Item {
    id: root

    property string text
    property string word
    signal taken

    // 테두리 1 + 여백 12, 위아래 두 번
    implicitHeight: 26 + Math.max(words.implicitHeight, button.height)

    DashedFrame {
        anchors.fill: parent
        radius: 12
    }

    Words {
        id: words
        x: 15
        y: (root.height - height) / 2
        width: root.width - 30 - 12 - button.width
        wraps: true
        text: root.text
        font: typefaces.offer
        line: 22.5
    }

    PickButton {
        id: button
        x: root.width - 15 - width
        y: (root.height - height) / 2
        width: implicitWidth
        height: implicitHeight
        quiet: true
        text: root.word
        onPicked: root.taken()
    }
}
