import QtQuick

// 이름표가 위에 있는 입력칸.
Column {
    id: root

    property string name
    property string hint: "여기에 적어 주세요"
    property alias value: input.text

    spacing: 6

    Item {
        width: root.width
        height: 24

        Words {
            text: root.name
            font: typefaces.label
        }
        // 이름표를 눌러도 칸에 커서가 갑니다.
        MouseArea {
            anchors.fill: parent
            onClicked: input.forceActiveFocus()
        }
    }

    Rectangle {
        width: root.width
        height: 48
        radius: 8
        color: "#ffffff"
        border.width: 1
        border.color: "#b06c34"

        // 커서가 있을 때의 테두리
        Rectangle {
            anchors.fill: parent
            anchors.margins: -2
            visible: input.activeFocus
            radius: 10
            color: "transparent"
            border.width: 2
            border.color: "#0075ff"
        }

        // 글자 양옆 여백을 눌러도 입력칸을 누른 것입니다.
        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.IBeamCursor
            onClicked: input.forceActiveFocus()
        }

        TextInput {
            id: input
            anchors.fill: parent
            anchors.leftMargin: 13
            anchors.rightMargin: 13
            verticalAlignment: TextInput.AlignVCenter
            clip: true
            selectByMouse: true
            activeFocusOnTab: true
            font: typefaces.body
            color: "#2b1a10"
            selectionColor: "#f3d9a4"
            selectedTextColor: "#2b1a10"
            Accessible.name: root.name
        }

        // 안내 글. 한글을 조합하는 동안에도 숨깁니다.
        Item {
            anchors.fill: input
            clip: true
            visible: input.text.length === 0 && input.preeditText.length === 0

            Words {
                anchors.verticalCenter: parent.verticalCenter
                text: root.hint
                color: "#757575"
            }
        }
    }
}
