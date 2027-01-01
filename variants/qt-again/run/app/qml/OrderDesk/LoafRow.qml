// 빵 하나와 그 값이에요. 누르면 그 빵으로 가요.
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Shapes

Button {
    id: control

    property string name
    property string note
    property string price   // "원" 은 부품이 붙입니다
    property string to      // 어디로 가는지

    implicitHeight: topPadding + bottomPadding + implicitContentHeight
    topPadding: 15          // 윗줄 1 + 여백 14
    bottomPadding: 14
    leftPadding: 0
    rightPadding: 0

    Accessible.role: Accessible.Link
    Accessible.name: name + ", " + note + ", " + price + "원"

    HoverHandler {
        cursorShape: Qt.PointingHandCursor
    }

    background: Item {
        Rectangle {
            width: parent.width
            height: 1
            color: Theme.rule
        }
        Box {
            anchors.fill: parent
            anchors.margins: 3
            ring: control.visualFocus
        }
    }

    contentItem: Item {
        implicitHeight: Math.max(28, said.implicitHeight, cost.implicitHeight)

        Shape {
            // viewBox 48x32 를 40x28 에 맞추면 위아래에 2/3 px 씩 남습니다.
            y: (parent.height - 28) / 2 + 2 / 3
            width: 40
            height: 27
            layer.enabled: true
            layer.samples: 4

            ShapePath {
                scale: Qt.size(40 / 48, 40 / 48)
                strokeColor: "transparent"
                fillColor: Theme.crust
                PathSvg { path: "M4 28C4 12 12 4 24 4s20 8 20 24z" }
            }
        }

        Column {
            id: said
            x: 40 + 14
            width: cost.x - 14 - x
            anchors.verticalCenter: parent.verticalCenter
            spacing: 2

            Words {
                width: parent.width
                rye: true
                textFormat: Text.RichText
                text: Theme.mixed(control.name)
                size: 20
                lead: 24
            }
            Words {
                width: parent.width
                text: control.note
                size: 14
                lead: 20.3
                ink: Theme.soft
            }
        }

        Words {
            id: cost
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: control.price + "원"
            weight: Font.DemiBold
            even: true
        }
    }
}
