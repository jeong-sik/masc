// 빵을 받을 요일 하나예요. 누르는 것이 아닙니다.
import QtQuick

Box {
    id: chip

    property string day
    property string mode: ""   // "", "on", "off" (디자인의 state. Item.state 와 겹쳐 이름을 바꿨습니다)

    implicitWidth: Math.max(44, label.implicitWidth + 30)
    implicitHeight: 44
    radius: 22
    fill: mode === "on" ? Theme.ink : "transparent"
    stroke: mode === "on" ? Theme.ink : Theme.crust
    dashed: mode === "off"

    Words {
        id: label
        anchors.centerIn: parent
        text: chip.day
        weight: Font.DemiBold
        ink: chip.mode === "on" ? Theme.paper : chip.mode === "off" ? Theme.muted : Theme.ink
        struck: chip.mode === "off"
    }
}
