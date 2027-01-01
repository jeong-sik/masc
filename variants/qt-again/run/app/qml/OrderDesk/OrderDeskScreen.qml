// order-desk 화면. screen.json 의 body 를 위에서부터 옮겼습니다.
import QtQuick
import QtQuick.Controls.Basic

Flickable {
    id: screen

    // 빵 줄을 누르면 알립니다. 갈 곳(#rye 등)은 아직 앱에 없습니다.
    signal linkActivated(string to)

    contentWidth: width
    contentHeight: page.height
    boundsBehavior: Flickable.StopAtBounds
    clip: true
    ScrollBar.vertical: ScrollBar {}

    Rectangle {
        width: screen.width
        height: Math.max(screen.height, page.height)
        color: Theme.paper
    }

    Column {
        id: page

        readonly property real inner: width - leftPadding - rightPadding

        width: screen.width
        topPadding: 24
        leftPadding: 20
        rightPadding: 20
        bottomPadding: 40
        spacing: 20

        Words {
            width: page.inner
            text: "Order Desk"
            rye: true
            size: 30
            lead: 34.5
            Accessible.role: Accessible.Heading
            Accessible.name: text
        }

        Item {
            width: page.inner
            height: 24

            Words { id: before; text: "오늘은" }
            HotMark {
                id: hot
                x: before.width + 4.2
                y: 2
                text: "새로 구운"
            }
            Words { x: hot.x + hot.width + 4.1; text: "빵이 있어요." }
        }

        Flow {
            width: page.inner
            spacing: 8

            DayChip { day: "월" }
            DayChip { day: "화" }
            DayChip { day: "수"; mode: "on" }
            DayChip { day: "목요일" }
            DayChip { day: "금"; mode: "off" }
        }

        Column {
            width: page.inner

            LoafRow {
                width: parent.width
                to: "#rye"
                name: "Rye 호밀빵"
                note: "밤새 부풀린 반죽을 새벽 네 시에 화덕에 넣어요. 오후 두 시까지 맡아 둡니다."
                price: "7,200"
                onClicked: screen.linkActivated(to)
            }
            LoafRow {
                width: parent.width
                to: "#plain"
                name: "식빵"
                note: "아침 여덟 시에 나와요."
                price: "4,500"
                onClicked: screen.linkActivated(to)
            }
            LoafRow {
                width: parent.width
                to: "#stick"
                name: "Baguette"
                note: "화요일과 목요일에만 구워요."
                price: "3,800"
                onClicked: screen.linkActivated(to)
            }
        }

        RiseBar { width: page.inner; name: "호밀 반죽"; value: 62 }
        RiseBar { width: page.inner; name: "바게트 반죽"; value: 100 }
        RiseBar { width: page.inner; name: "내일 반죽"; value: 0 }

        NoteCard {
            width: page.inner
            title: "받는 분"

            NameField { width: parent.width; name: "이름"; value: "느린 화덕" }
            NameField { width: parent.width; name: "전화"; hint: "숫자만 적어 주세요" }
            WhenList {
                width: parent.width
                name: "받는 때"
                first: "아침 여덟 시"
                second: "낮 열두 시"
                value: "아침 여덟 시"
            }
            WhenList {
                width: parent.width
                name: "맡길 곳"
                first: "문 앞"
                second: "가게"
                value: "문 앞"
            }
        }

        NoteCard {
            width: page.inner
            title: "알아 두세요"

            Words {
                width: parent.width
                text: "단체 주문은 사흘 전에 알려 주세요. 스무 개가 넘으면 화덕을 한 번 더 데워야 해요."
            }
        }

        NoteCard {
            width: page.inner
            title: "한마디"

            Words {
                width: parent.width
                text: "남은 빵은 저녁에 반값으로 팝니다."
            }
        }

        TickRow { width: page.inner; text: "종이로 싸 주세요"; isOn: true }
        TickRow { width: page.inner; text: "영수증은 빼 주세요"; isOn: false }

        // 아래 단추들이 하는 일은 디자인에 없어서 비워 두었습니다.
        LoafOffer {
            width: page.inner
            text: "바게트를 두 개 사면 버터를 드려요."
            word: "담기"
        }
        LoafOffer {
            width: page.inner
            text: "식빵과 호밀빵을 함께 사면 다음 주 화요일에 쓸 수 있는 반값 쿠폰을 드려요."
            word: "쿠폰 받기"
        }

        Item {
            width: page.inner
            height: 24

            Words { anchors.verticalCenter: parent.verticalCenter; text: "포장" }
            PackSelect {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        Grid {
            columns: 2
            columnSpacing: 16
            rowSpacing: 4

            Words { text: "빵" }
            Words { text: "15,500원" }
            Words { text: "배송" }
            Words { text: "3,000원" }
        }

        Row {
            spacing: 10

            PickButton { kind: "quiet"; text: "다음에 하기" }
            PickButton { text: "더 담기" }
        }

        PickButton {
            width: page.inner * 0.6
            text: "예약하기"
        }
    }
}
