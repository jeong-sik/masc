import QtQuick

// 누를 수 있는 자리. 끌어서 화면을 밀면 누른 것으로 치지 않습니다(Flickable이 가져감).
MouseArea {
    id: root

    property string label

    anchors.fill: parent
    cursorShape: Qt.PointingHandCursor

    Accessible.role: Accessible.Button
    Accessible.name: label
    Accessible.onPressAction: root.clicked(null)
}
