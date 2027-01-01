// 글 한 덩이. CSS 처럼 한 줄의 높이가 lead 이고, 글자는 그 가운데에 놓입니다.
import QtQuick

Item {
    id: root

    property alias text: label.text
    property alias textFormat: label.textFormat
    property int size: 16
    property real lead: 24
    property int weight: Font.Normal
    property color ink: Theme.ink
    property bool rye: false
    property bool struck: false
    property bool even: false   // 숫자 폭을 같게

    // Qt 는 rich text 에서 lineHeight 와 lineCount 를 지원하지 않습니다.
    readonly property bool rich: label.textFormat === Text.RichText
    // screen.json fonts[] 의 above. below 까지 더하면 두 글꼴 모두 1.2 입니다.
    readonly property real above: rye ? 0.956 : 0.97
    readonly property real baselineAt: (lead - 1.2 * size) / 2 + above * size

    implicitWidth: Math.ceil(label.implicitWidth)
    implicitHeight: rich ? label.contentHeight : label.lineCount * lead

    Text {
        id: label
        width: root.width
        // rich text 는 글꼴의 본래 줄 높이(1.2)를 씁니다.
        y: root.rich ? 0 : root.baselineAt - baselineOffset
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        lineHeightMode: Text.FixedHeight
        lineHeight: root.lead
        color: root.ink
        font.family: root.rye ? Theme.displayFace.name : Theme.sans(root.weight)
        font.pixelSize: root.size
        font.weight: root.weight
        font.strikeout: root.struck
        font.features: root.even ? ({ "tnum": 1 }) : ({})
        font.hintingPreference: Font.PreferNoHinting
    }
}
