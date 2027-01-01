// 이름표가 위에 있는 입력칸이에요.
import QtQuick
import QtQuick.Controls.Basic

Column {
    id: field

    property string name
    property alias value: input.text
    property string hint: "여기에 적어 주세요"

    spacing: 6

    Words {
        width: parent.width
        text: field.name
        weight: Font.DemiBold
    }

    TextField {
        id: input
        width: parent.width
        height: 48
        leftPadding: 13
        rightPadding: 13
        topPadding: 1
        bottomPadding: 1
        verticalAlignment: TextInput.AlignVCenter
        color: Theme.ink
        placeholderText: field.hint
        placeholderTextColor: Theme.hint
        font.family: Theme.sans(Font.Normal)
        font.pixelSize: 16
        Accessible.name: field.name

        background: Box {
            fill: Theme.white
            stroke: Theme.crust
            radius: 8
            ring: input.activeFocus
        }
    }
}
