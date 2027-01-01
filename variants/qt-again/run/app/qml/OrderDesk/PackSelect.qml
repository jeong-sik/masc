// "포장" 옆의 작은 목록. 디자인의 부품이 아니라 브라우저 기본 select 라서,
// 글꼴은 시스템 것을 씁니다(DESIGN.md "What did not come along", Arial).
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Shapes

ComboBox {
    id: control

    model: ["종이봉투", "종이 상자"]
    currentIndex: 1

    font.family: Qt.application.font.family
    font.pixelSize: 13

    // 브라우저처럼 가장 긴 항목에 맞춥니다.
    implicitWidth: Math.ceil(Math.max(bag.advanceWidth, box.advanceWidth)) + leftPadding + rightPadding
    implicitHeight: 19
    leftPadding: 5
    rightPadding: 17
    topPadding: 2
    bottomPadding: 2
    Accessible.name: "포장"

    TextMetrics { id: bag; font: control.font; text: "종이봉투" }
    TextMetrics { id: box; font: control.font; text: "종이 상자" }

    background: Rectangle {
        color: "#efefef"
        border.width: control.visualFocus ? 2 : 1
        border.color: control.visualFocus ? Theme.ink : "#767676"
    }

    contentItem: Text {
        text: control.displayText
        textFormat: Text.PlainText
        font: control.font
        color: "#000000"
        verticalAlignment: Text.AlignVCenter
    }

    indicator: Shape {
        x: control.width - width - 4
        y: (control.height - height) / 2
        width: 10
        height: 8
        layer.enabled: true
        layer.samples: 4

        ShapePath {
            strokeColor: "#000000"
            strokeWidth: 2
            fillColor: "transparent"
            capStyle: ShapePath.FlatCap
            joinStyle: ShapePath.MiterJoin
            PathSvg { path: "M1 2l4 4 4-4" }
        }
    }

    delegate: ItemDelegate {
        id: option

        required property string modelData
        required property int index

        width: ListView.view.width
        height: 28
        padding: 0
        leftPadding: 5
        highlighted: control.highlightedIndex === index

        contentItem: Text {
            text: option.modelData
            textFormat: Text.PlainText
            font: control.font
            color: "#000000"
            verticalAlignment: Text.AlignVCenter
        }
        background: Rectangle {
            color: option.highlighted ? "#d6d6d6" : Theme.white
        }
    }

    popup: Popup {
        x: control.width - width
        y: control.height
        width: Math.max(control.width, 96)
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
        background: Rectangle {
            color: Theme.white
            border.color: "#767676"
        }
    }
}
