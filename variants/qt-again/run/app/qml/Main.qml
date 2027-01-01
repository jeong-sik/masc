import QtQuick
import QtQuick.Controls
import "OrderDesk"

ApplicationWindow {
    width: 390
    height: 844
    visible: true
    title: "빵집"
    color: Theme.paper

    OrderDeskScreen {
        anchors.fill: parent
    }
}
