import QtQuick

// 글 한 덩어리. 브라우저처럼 줄 높이(line) 안에서 글자를 세로 가운데에 놓습니다.
// wraps가 true면 width를 꼭 정해 주어야 합니다.
Item {
    id: root

    property alias text: label.text
    property alias color: label.color
    property alias font: label.font
    property real line: 24
    // 1px 글자에서 기준선 위·아래로 뻗는 길이. 기본값은 본문 글꼴입니다.
    property real above: 0.9697
    property real below: 0.2304
    property bool wraps: false

    readonly property real up: Math.round(above * label.font.pixelSize)
    readonly property real down: Math.round(below * label.font.pixelSize)
    readonly property real firstBaseline: up + Math.floor((line - up - down) / 2)

    implicitWidth: label.implicitWidth
    implicitHeight: label.lineCount * line

    Text {
        id: label
        y: root.firstBaseline - baselineOffset
        width: root.wraps ? root.width : undefined
        // 한글은 음절 사이에서 줄이 바뀝니다(디자인과 같음).
        wrapMode: root.wraps ? Text.Wrap : Text.NoWrap
        textFormat: Text.PlainText
        lineHeightMode: Text.FixedHeight
        lineHeight: root.line
        color: "#2b1a10"
        font: typefaces.body
    }
}
