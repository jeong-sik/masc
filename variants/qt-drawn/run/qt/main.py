#!/usr/bin/env python3
"""Order Desk 화면을 Qt Quick으로 띄웁니다: python3 qt/main.py"""

import sys
from pathlib import Path

from PySide6.QtCore import QUrl
from PySide6.QtGui import QFont, QFontDatabase, QGuiApplication, QSurfaceFormat
from PySide6.QtQml import QQmlApplicationEngine

HERE = Path(__file__).resolve().parent


def load_family(file_name):
    """글꼴 파일 하나를 올리고, Qt가 부르는 family 이름을 돌려줍니다."""
    font_id = QFontDatabase.addApplicationFont(str(HERE / "fonts" / file_name))
    families = QFontDatabase.applicationFontFamilies(font_id)
    if not families:
        sys.exit(f"글꼴을 읽지 못했습니다: {file_name}")
    return families[0]


def make_font(families, pixel_size, weight, *, tabular=False, strike=False):
    font = QFont()
    # 앞의 글꼴에 없는 글자(Rye의 한글)는 뒤의 글꼴에서 가져옵니다.
    font.setFamilies(families)
    font.setPixelSize(pixel_size)
    font.setWeight(weight)
    font.setStrikeOut(strike)
    font.setHintingPreference(QFont.HintingPreference.PreferNoHinting)
    if tabular:
        try:
            font.setFeature(QFont.Tag.fromString("tnum"), 1)
        except (AttributeError, TypeError, ValueError):
            pass  # 이 API가 없는 PySide6에서는 숫자 폭만 조금 달라집니다.
    return font


def typefaces():
    rye = load_family("OrderDeskDisplay-Regular.ttf")
    regular = load_family("OrderDeskSansKR-Regular.ttf")
    semibold = load_family("OrderDeskSansKR-SemiBold.ttf")
    bold = load_family("OrderDeskSansKR-Bold.ttf")

    normal = QFont.Weight.Normal
    demi = QFont.Weight.DemiBold
    heavy = QFont.Weight.Bold
    return {
        "title": make_font([rye, regular], 30, normal),
        "loafName": make_font([rye, regular], 20, normal),
        "body": make_font([regular], 16, normal),
        "offer": make_font([regular], 15, normal),
        "small": make_font([regular], 14, normal),
        "label": make_font([semibold], 16, demi),
        "labelStruck": make_font([semibold], 16, demi, strike=True),
        "price": make_font([semibold], 16, demi, tabular=True),
        "cardTitle": make_font([bold], 17, heavy),
        "percent": make_font([bold], 14, heavy, tabular=True),
    }


def main():
    # 점선과 빵 그림(Shape)의 가장자리를 부드럽게 합니다.
    surface = QSurfaceFormat.defaultFormat()
    surface.setSamples(4)
    QSurfaceFormat.setDefaultFormat(surface)

    app = QGuiApplication(sys.argv)
    engine = QQmlApplicationEngine()
    engine.rootContext().setContextProperty("typefaces", typefaces())
    engine.load(QUrl.fromLocalFile(str(HERE / "qml" / "Main.qml")))
    if not engine.rootObjects():
        return 1
    status = app.exec()
    del engine  # QML 객체를 app보다 먼저 없앱니다.
    return status


if __name__ == "__main__":
    sys.exit(main())
