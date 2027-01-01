"""Draws the Qt screen that somebody wrote from the files for other apps alone, holds its words against where screen.json has them, and presses what can be pressed: draw.py <app folder> <screen.json> <out>"""
import json, os, re, sys
os.environ["QT_QPA_PLATFORM"], os.environ["QT_QUICK_BACKEND"] = "offscreen", "software"
folder, told, out = sys.argv[1:4]
sys.path.insert(0, folder)
import main as theirs
from PySide6.QtCore import QEventLoop, QPoint, QPointF, Qt, QTimer, qInstallMessageHandler
from PySide6.QtGui import QGuiApplication
from PySide6.QtQuick import QQuickItem
from PySide6.QtTest import QTest

qInstallMessageHandler(lambda kind, where, text: print("QT:", text))
app = QGuiApplication(sys.argv[:1])
engine = theirs.start(app)
if not engine.rootObjects(): sys.exit("it did not load")
window = engine.rootObjects()[0]

def wait(ms):
    loop = QEventLoop(); QTimer.singleShot(ms, loop.quit); loop.exec()
def items(one):
    yield one
    for kid in one.childItems(): yield from items(kid)
def nodes(one):
    if isinstance(one, dict):
        if one.get("is") == "words" and "runs" in one: yield one
        for value in one.values(): yield from nodes(value)
    elif isinstance(one, list):
        for value in one: yield from nodes(value)
plain = lambda text: re.sub(r"&(amp|lt|gt);", lambda m: {"amp": "&", "lt": "<", "gt": ">"}[m[1]], re.sub(r"<[^>]+>", "", text)).strip()

page = [("".join(run["text"] for run in node["runs"]).strip(), node) for node in nodes(json.load(open(told))["body"])]
for width in (360, 390, 440):
    window.setWidth(width); wait(300)
    flick = next(one for one in items(window.contentItem()) if "Flickable" in one.metaObject().className() or one.property("contentHeight") and one.property("flickableDirection") is not None)
    window.setHeight(int(flick.property("contentHeight"))); wait(500)
    window.grabWindow().save(f"{out}/qt.{width}.png")
    texts = [one for one in items(window.contentItem()) if one.metaObject().className().startswith("QQuickText") and one.isVisible() and one.property("text")]
    print(width, "high", flick.property("contentHeight"), "texts", len(texts))
    if width != 390: continue
    left, near = list(page), 0
    for one in texts:
        text, box = plain(one.property("text")), one.parentItem()
        at = box.mapToScene(QPointF(0, 0)); found = next((pair for pair in left if pair[0] == text), None)
        if not found: print("   not on the page:", text[:40]); continue
        left.remove(found); node = found[1]; its = node["at"]
        away = [round(at.x() - its["x"] - node["pad"]["left"], 1), round(at.y() - its["y"] - node["pad"]["top"], 1), round(one.property("contentWidth") - node["wide"], 1), one.property("lineCount") - node["rows"]]
        good = abs(away[0]) <= 2 and abs(away[1]) <= 2 and abs(away[2]) <= 2 and away[3] == 0; near += good
        if not good: print("   away:", text[:40], "x, y, width, lines:", away)
    print(f"   {near} of {len(page)} texts of the page within 2 px; not there: {[text[:30] for text, _ in left]}")

# -- Pressing --
window.setWidth(390); wait(300)
def press(one, x=None):
    at = one.mapToScene(QPointF(one.width() / 2 if x is None else x, one.height() / 2)); QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, QPoint(int(at.x()), int(at.y()))); wait(400)
every = list(items(window.contentItem()))
lists = [one for one in every if one.property("displayText") is not None and one.property("popup") is not None]
for i, one in enumerate(lists):
    was = one.property("displayText"); press(one)
    window.grabWindow().save(f"{out}/qt.list{i + 1}.png")
    opened = one.property("popup").property("visible")
    QTest.keyClick(window, Qt.Key_Down if one.property("currentIndex") == 0 else Qt.Key_Up); QTest.keyClick(window, Qt.Key_Return); wait(300)
    print(f"list {i + 1}: {was!r} opened: {opened} -> {one.property('displayText')!r}")
for one in every:
    if one.metaObject().className().startswith("TickRow"):
        was = one.property("isOn"); press(one, one.width() - 8); print("tick", one.property("text"), was, "->", one.property("isOn"))
fields = [one for one in every if one.metaObject().indexOfProperty("cursorPosition") >= 0 and one.metaObject().indexOfProperty("echoMode") >= 0]
for one in fields:
    was = one.property("text"); press(one); QTest.keyClicks(window, "24"); wait(100); print("field", repr(was), "->", repr(one.property("text")))
window.grabWindow().save(f"{out}/qt.pressed.png")
