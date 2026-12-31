import QtQuick

// 빵을 받을 요일 하나. off는 고를 수 없는 날입니다.
Item {
    id: root

    property string day
    property bool picked: false
    property bool off: false
    signal chosen

    implicitWidth: Math.max(44, words.implicitWidth + 30)
    implicitHeight: 44

    Rectangle {
        anchors.fill: parent
        visible: !root.off
        radius: 22
        color: root.picked ? "#2b1a10" : "transparent"
        border.width: 1
        border.color: root.picked ? "#2b1a10" : "#b06c34"
    }

    DashedFrame {
        anchors.fill: parent
        visible: root.off
        radius: 22
    }

    Words {
        id: words
        anchors.centerIn: parent
        text: root.day
        font: root.off ? typefaces.labelStruck : typefaces.label
        color: root.off ? "#8a6a50" : root.picked ? "#faf3e6" : "#2b1a10"
    }

    Press {
        enabled: !root.off
        cursorShape: root.off ? Qt.ArrowCursor : Qt.PointingHandCursor
        label: root.day
        Accessible.checkable: true
        Accessible.checked: root.picked
        onClicked: root.chosen()
    }
}
