// 누르면 한 번에 끝나는 단추예요.
import QtQuick
import QtQuick.Controls.Basic

Button {
    id: control

    property string kind: ""   // "" 또는 "quiet"
    readonly property bool quiet: kind === "quiet"

    implicitWidth: label.implicitWidth + 42
    implicitHeight: 48
    padding: 0

    background: Box {
        fill: control.quiet ? "transparent" : Theme.ink
        stroke: Theme.ink
        radius: 10
        ring: control.visualFocus
    }

    contentItem: Item {
        Words {
            id: label
            anchors.centerIn: parent
            text: control.text
            weight: Font.DemiBold
            lead: 22.4
            ink: control.quiet ? Theme.ink : Theme.paper
        }
    }
}
