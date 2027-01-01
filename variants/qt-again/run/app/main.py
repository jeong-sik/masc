"""빵집 앱을 켭니다: python3 app/main.py"""
import sys
from pathlib import Path

from PySide6.QtCore import QUrl
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlApplicationEngine

HERE = Path(__file__).resolve().parent


def start(app: QGuiApplication) -> QQmlApplicationEngine:
    engine = QQmlApplicationEngine()
    engine.load(QUrl.fromLocalFile(str(HERE / "qml" / "Main.qml")))
    return engine


if __name__ == "__main__":
    app = QGuiApplication(sys.argv)
    engine = start(app)
    sys.exit(app.exec() if engine.rootObjects() else 1)
