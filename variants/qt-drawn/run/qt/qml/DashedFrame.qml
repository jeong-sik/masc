import QtQuick
import QtQuick.Shapes

// 모서리가 둥근 1px 점선 테두리. Rectangle에는 점선이 없습니다.
Shape {
    id: root

    property color color: "#b06c34"
    property real radius: 12

    function outline(w, h, radius) {
        // 선의 가운데가 가장자리에서 0.5px 안쪽을 지나갑니다.
        const r = Math.max(0, Math.min(radius, w / 2, h / 2) - 0.5)
        const x0 = 0.5, y0 = 0.5, x1 = w - 0.5, y1 = h - 0.5
        const arc = (x, y) => `A ${r} ${r} 0 0 1 ${x} ${y}`
        return `M ${x0 + r} ${y0} H ${x1 - r} ${arc(x1, y0 + r)} `
             + `V ${y1 - r} ${arc(x1 - r, y1)} H ${x0 + r} ${arc(x0, y1 - r)} `
             + `V ${y0 + r} ${arc(x0 + r, y0)} Z`
    }

    ShapePath {
        strokeWidth: 1
        strokeColor: root.color
        fillColor: "transparent"
        capStyle: ShapePath.FlatCap
        strokeStyle: ShapePath.DashLine
        dashPattern: [3, 2]  // 선 굵기의 배수

        PathSvg { path: root.outline(root.width, root.height, root.radius) }
    }
}
