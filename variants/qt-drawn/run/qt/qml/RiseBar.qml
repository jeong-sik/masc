import QtQuick

// 반죽이 얼마나 부풀었는지. value는 0~100입니다. 보여 주기만 합니다.
Column {
    id: root

    property string name
    property int value: 0

    spacing: 8

    Accessible.role: Accessible.ProgressBar
    Accessible.name: name + " 부푼 정도 " + value + "%"

    Item {
        width: root.width
        height: 21

        Words {
            text: root.name
            font: typefaces.small
            line: 21
        }
        Words {
            anchors.right: parent.right
            text: root.value + "%"
            font: typefaces.percent
            line: 21
        }
    }

    Rectangle {
        width: root.width
        height: 10
        radius: 5
        color: "#ecd9b8"

        Rectangle {
            visible: root.value > 0
            width: parent.width * Math.max(0, Math.min(root.value, 100)) / 100
            height: parent.height
            radius: 5
            color: "#b06c34"
        }
    }
}
