import QtQuick
import QtQuick.Window

Window {
    id: window

    width: 390
    // 화면이 낮으면 창을 줄입니다. 화면 높이를 아직 모르면 844입니다.
    height: Screen.desktopAvailableHeight > 0
            ? Math.min(844, Screen.desktopAvailableHeight - 40) : 844
    minimumWidth: 360
    minimumHeight: 320
    visible: true
    title: "Order Desk"
    color: "#faf3e6"

    property int pickedDay: 2

    // 묶음에는 누른 뒤에 할 일이 없습니다. 실제 동작은 여기에 잇습니다.
    function act(what) {
        console.log("누름:", what)
    }

    Flickable {
        id: scroller
        anchors.fill: parent
        contentWidth: width
        contentHeight: page.height
        boundsBehavior: Flickable.StopAtBounds

        Item {
            id: page
            width: scroller.width
            height: column.height + 24 + 40

            // 빈 곳을 누르면 입력칸에서 커서가 빠집니다.
            MouseArea {
                width: page.width
                height: Math.max(page.height, scroller.height)
                onClicked: page.forceActiveFocus()
            }

            Column {
                id: column
                x: 20
                y: 24
                width: page.width - 40
                spacing: 20

                Words {
                    text: "Order Desk"
                    font: typefaces.title
                    line: 34.5
                    above: 0.9559
                    below: 0.244
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }

                // 오늘은 [새로 구운] 빵이 있어요.
                Item {
                    width: column.width
                    height: 24

                    Words {
                        id: before
                        text: "오늘은"
                    }
                    Rectangle {
                        id: mark
                        x: before.implicitWidth + 4.2
                        y: 2
                        width: marked.implicitWidth + 12
                        height: 20
                        radius: 4
                        color: "#f3d9a4"

                        Words {
                            id: marked
                            x: 6
                            text: "새로 구운"
                            line: 20
                        }
                    }
                    Words {
                        x: mark.x + mark.width + 4.1
                        text: "빵이 있어요."
                    }
                }

                Flow {
                    width: column.width
                    spacing: 8

                    Repeater {
                        model: [
                            { day: "월", off: false },
                            { day: "화", off: false },
                            { day: "수", off: false },
                            { day: "목요일", off: false },
                            { day: "금", off: true }
                        ]

                        DayChip {
                            required property var modelData
                            required property int index

                            day: modelData.day
                            off: modelData.off
                            picked: window.pickedDay === index
                            onChosen: window.pickedDay = index
                        }
                    }
                }

                // 빵 목록. 줄 사이에는 간격이 없습니다.
                Column {
                    width: column.width

                    Repeater {
                        model: [
                            { name: "Rye 호밀빵", price: "7,200", to: "#rye",
                              note: "밤새 부풀린 반죽을 새벽 네 시에 화덕에 넣어요. 오후 두 시까지 맡아 둡니다." },
                            { name: "식빵", price: "4,500", to: "#plain",
                              note: "아침 여덟 시에 나와요." },
                            { name: "Baguette", price: "3,800", to: "#stick",
                              note: "화요일과 목요일에만 구워요." }
                        ]

                        LoafRow {
                            required property var modelData

                            width: column.width
                            name: modelData.name
                            note: modelData.note
                            price: modelData.price
                            onOpened: window.act(modelData.to)
                        }
                    }
                }

                RiseBar { width: column.width; name: "호밀 반죽"; value: 62 }
                RiseBar { width: column.width; name: "바게트 반죽"; value: 100 }
                RiseBar { width: column.width; name: "내일 반죽"; value: 0 }

                NoteCard {
                    width: column.width
                    title: "받는 분"

                    NameField {
                        width: parent.width
                        name: "이름"
                        value: "느린 화덕"
                    }
                    NameField {
                        width: parent.width
                        name: "전화"
                        hint: "숫자만 적어 주세요"
                    }
                }

                NoteCard {
                    width: column.width
                    title: "알아 두세요"

                    Words {
                        width: parent.width
                        wraps: true
                        text: "단체 주문은 사흘 전에 알려 주세요. 스무 개가 넘으면 화덕을 한 번 더 데워야 해요."
                    }
                }

                NoteCard {
                    width: column.width
                    title: "한마디"

                    Words {
                        width: parent.width
                        wraps: true
                        text: "남은 빵은 저녁에 반값으로 팝니다."
                    }
                }

                TickRow {
                    width: column.width
                    text: "종이로 싸 주세요"
                    checked: true
                }
                TickRow {
                    width: column.width
                    text: "영수증은 빼 주세요"
                }

                LoafOffer {
                    width: column.width
                    text: "바게트를 두 개 사면 버터를 드려요."
                    word: "담기"
                    onTaken: window.act(word)
                }
                LoafOffer {
                    width: column.width
                    text: "식빵과 호밀빵을 함께 사면 다음 주 화요일에 쓸 수 있는 반값 쿠폰을 드려요."
                    word: "쿠폰 받기"
                    onTaken: window.act(word)
                }

                // 첫 칸의 폭은 가장 긴 이름에 맞춰집니다.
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

                    PickButton {
                        quiet: true
                        text: "다음에 하기"
                        onPicked: window.act(text)
                    }
                    PickButton {
                        text: "더 담기"
                        onPicked: window.act(text)
                    }
                }

                PickButton {
                    width: column.width * 0.6
                    text: "예약하기"
                    onPicked: window.act(text)
                }
            }
        }
    }
}
