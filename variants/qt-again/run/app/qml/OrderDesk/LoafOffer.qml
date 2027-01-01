// 한 줄 제안과 그것을 받는 단추예요.
import QtQuick

Box {
    id: offer

    property string text
    property string word
    signal taken()

    implicitHeight: 26 + Math.max(pick.implicitHeight, message.implicitHeight)
    radius: 12
    stroke: Theme.crust
    dashed: true

    Words {
        id: message
        x: 15
        width: offer.width - 30 - 12 - pick.width
        anchors.verticalCenter: parent.verticalCenter
        text: offer.text
        size: 15
        lead: 22.5
    }

    PickButton {
        id: pick
        anchors.right: parent.right
        anchors.rightMargin: 15
        anchors.verticalCenter: parent.verticalCenter
        kind: "quiet"
        text: offer.word
        onClicked: offer.taken()
    }
}
