// 형광펜으로 칠한 말.
import QtQuick

Box {
    property alias text: label.text

    implicitWidth: label.implicitWidth + 12
    implicitHeight: 20
    radius: 4
    fill: Theme.highlight

    Words {
        id: label
        x: 6
        lead: 20
    }
}
