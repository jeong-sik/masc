// 색과 글꼴. 값은 order-desk/screen.json 에서 옮겼습니다.
// 주의: screen.json 은 #rrggbbaa, QML 은 #aarrggbb 입니다.
pragma Singleton
import QtQuick

QtObject {
    readonly property color paper: "#faf3e6"
    readonly property color ink: "#2b1a10"
    readonly property color crust: "#b06c34"
    readonly property color rule: "#ecd9b8"
    readonly property color soft: "#6b4a33"
    readonly property color muted: "#8a6a50"
    readonly property color highlight: "#f3d9a4"
    readonly property color white: "#ffffff"
    readonly property color hint: "#757575"
    readonly property color shadow: "#222b1a10"

    // 글꼴은 복사하지 않고 order-desk 폴더의 것을 그대로 씁니다.
    // 파일 안의 이름은 "OrderDesk Display", "OrderDesk Sans KR" 입니다.
    readonly property FontLoader displayFace: FontLoader {
        source: "../../../order-desk/fonts/OrderDeskDisplay-Regular.ttf"
    }
    readonly property FontLoader regularFace: FontLoader {
        source: "../../../order-desk/fonts/OrderDeskSansKR-Regular.ttf"
    }
    readonly property FontLoader semiBoldFace: FontLoader {
        source: "../../../order-desk/fonts/OrderDeskSansKR-SemiBold.ttf"
    }
    readonly property FontLoader boldFace: FontLoader {
        source: "../../../order-desk/fonts/OrderDeskSansKR-Bold.ttf"
    }

    // 굵기마다 파일이 따로라서 패밀리 이름도 그 파일에서 읽습니다.
    function sans(weight) {
        if (weight >= Font.Bold)
            return boldFace.name
        if (weight >= Font.DemiBold)
            return semiBoldFace.name
        return regularFace.name
    }

    // CSS 의 "Rye, Pretendard" 처럼: 라틴 글자는 Rye, 그 밖(한글)은 Pretendard.
    // Text.RichText 로 보여 줄 HTML 을 돌려줍니다.
    function mixed(text) {
        return text.split(/([^\u0000-\u024F\u2000-\u206F]+)/)
            .filter(part => part.length > 0)
            .map(part => {
                const latin = /^[\u0000-\u024F\u2000-\u206F]/.test(part)
                const family = latin ? displayFace.name : regularFace.name
                const safe = part.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
                return "<span style=\"font-family:'" + family + "'; white-space:pre-wrap\">" + safe + "</span>"
            })
            .join("")
    }
}
