// 제목 아래에 무엇이든 담는 상자예요.
// 안에 넣는 것은 width: parent.width 를 주세요.
import QtQuick
import QtQuick.Effects

Item {
    id: card

    property string title
    default property alias content: body.data

    implicitHeight: body.implicitHeight + 18 + 20

    Rectangle {
        anchors.fill: parent
        radius: 12
        color: Theme.white

        // box-shadow: 0 1px 3px #2b1a1022
        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: Theme.shadow
            shadowVerticalOffset: 1
            blurMax: 4
            shadowBlur: 0.75
        }
    }

    Column {
        id: body
        x: 16
        y: 18
        width: card.width - 32
        spacing: 12

        Words {
            width: parent.width
            text: card.title
            size: 17
            lead: 22.1
            weight: Font.Bold
            Accessible.role: Accessible.Heading
            Accessible.name: card.title
        }
    }
}
