// 반죽이 얼마나 부풀었는지 보여 줘요.
import QtQuick
import QtQuick.Controls.Basic

Column {
    id: rise

    property string name
    property int value   // 0 ~ 100

    spacing: 8
    Accessible.role: Accessible.Grouping
    Accessible.name: name

    Item {
        width: parent.width
        height: 21

        Words {
            text: rise.name
            size: 14
            lead: 21
        }
        Words {
            anchors.right: parent.right
            text: rise.value + "%"
            size: 14
            lead: 21
            weight: Font.Bold
            even: true
        }
    }

    ProgressBar {
        id: bar
        width: parent.width
        height: 10
        padding: 0
        from: 0
        to: 100
        value: rise.value
        Accessible.name: rise.name + " 부푼 정도"

        background: Rectangle {
            radius: 5
            color: Theme.rule
        }
        contentItem: Item {
            Rectangle {
                width: bar.visualPosition * parent.width
                height: parent.height
                radius: 5
                color: Theme.crust
            }
        }
    }
}
