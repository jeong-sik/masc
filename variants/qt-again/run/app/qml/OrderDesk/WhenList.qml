// 둘 중 하나를 고르는 목록이에요. 누르면 열려요.
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Shapes

ComboBox {
    id: control

    property string name
    property string first
    property string second
    property string value   // 고른 글

    function showValue() {
        currentIndex = value === second ? 1 : 0
    }

    model: [first, second]
    onValueChanged: showValue()
    onModelChanged: showValue()
    onActivated: index => value = index === 0 ? first : second
    Component.onCompleted: showValue()

    implicitHeight: 48
    leftPadding: 13
    rightPadding: 41
    topPadding: 1
    bottomPadding: 1
    Accessible.name: name

    background: Box {
        fill: Theme.white
        stroke: Theme.crust
        radius: 8
        ring: control.visualFocus
    }

    contentItem: Item {
        Words {
            width: parent.width
            anchors.verticalCenter: parent.verticalCenter
            text: control.displayText
        }
    }

    indicator: Shape {
        x: control.width - width - 14
        y: 18
        width: 12
        height: 12
        layer.enabled: true
        layer.samples: 4

        ShapePath {
            strokeColor: Theme.ink
            strokeWidth: 1.5
            fillColor: "transparent"
            capStyle: ShapePath.FlatCap
            joinStyle: ShapePath.MiterJoin
            PathSvg { path: "M2 4l4 4 4-4" }
        }
    }

    // 열린 목록의 모양은 디자인에 없어서 입력칸의 색을 따랐습니다.
    delegate: ItemDelegate {
        id: option

        required property string modelData
        required property int index

        width: ListView.view.width
        height: 44
        leftPadding: 12
        highlighted: control.highlightedIndex === index

        contentItem: Item {
            Words {
                width: parent.width
                anchors.verticalCenter: parent.verticalCenter
                text: option.modelData
                weight: control.currentIndex === option.index ? Font.DemiBold : Font.Normal
            }
        }
        background: Rectangle {
            radius: 7
            color: option.highlighted ? Theme.highlight : Theme.white
        }
    }

    popup: Popup {
        y: control.height + 4
        width: control.width
        implicitHeight: contentItem.implicitHeight + topPadding + bottomPadding
        topMargin: 6
        bottomMargin: 6
        padding: 1

        contentItem: ListView {
            clip: true
            implicitHeight: contentHeight
            model: control.popup.visible ? control.delegateModel : null
            currentIndex: control.highlightedIndex
        }
        background: Box {
            fill: Theme.white
            stroke: Theme.crust
            radius: 8
        }
    }
}
