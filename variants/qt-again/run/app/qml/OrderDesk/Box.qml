// 둥근 상자. Rectangle 은 점선 테두리를 못 그려서 점선만 Shape 로 그립니다.
import QtQuick
import QtQuick.Shapes

Item {
    id: root

    property color fill: "transparent"
    property color stroke: "transparent"
    property real radius: 0
    property bool dashed: false
    property bool ring: false   // 키보드 초점 표시

    Rectangle {
        anchors.fill: parent
        radius: root.radius
        color: root.fill
        border.width: root.dashed || root.stroke.a === 0 ? 0 : 1
        border.color: root.stroke
    }

    Shape {
        anchors.fill: parent
        visible: root.dashed
        layer.enabled: root.dashed
        layer.samples: 4

        ShapePath {
            strokeColor: root.stroke
            strokeWidth: 1
            strokeStyle: ShapePath.DashLine
            dashPattern: [3, 3]
            capStyle: ShapePath.FlatCap
            fillColor: "transparent"

            PathRectangle {
                x: 0.5
                y: 0.5
                width: root.width - 1
                height: root.height - 1
                radius: Math.max(0, root.radius - 0.5)
            }
        }
    }

    Rectangle {
        visible: root.ring
        anchors.fill: parent
        anchors.margins: -3
        radius: root.radius + 3
        color: "transparent"
        border.width: 2
        border.color: Theme.ink
    }
}
