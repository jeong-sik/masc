# The letters of a PDF, each with the start of its baseline, in px of the slide.
from dataclasses import dataclass
from math import atan2, degrees, hypot
from pdfminer.converter import PDFPageAggregator
from pdfminer.layout import LTChar, LTContainer
from pdfminer.pdfinterp import PDFPageInterpreter, PDFResourceManager
from pdfminer.pdfpage import PDFPage

@dataclass(frozen=True)
class Letter:
    text: str; x: float; y: float; turn: float; adv: float; size: float; font: str

def pages(path, width):
    """For each page its letters without the spaces, in the order that they are painted. A ligature gives its first letter the whole width."""
    manager, found = PDFResourceManager(), []
    with open(path, 'rb') as file:
        for page in PDFPage.get_pages(file):
            device = PDFPageAggregator(manager, laparams=None)
            PDFPageInterpreter(manager, device).process_page(page)
            layout, letters = device.get_result(), []
            scale, top, left = width / (layout.bbox[2] - layout.bbox[0]), layout.bbox[3], layout.bbox[0]
            def walk(item):
                if isinstance(item, LTChar):
                    a, b, c, d, e, f = item.matrix
                    # The size of the font is in its bounding box, which is as high as one em before it is turned.
                    long = item.adv * hypot(a, b); em = hypot(c, d) and (item.height - abs(b) * item.adv) / max(abs(d), 1e-9) * hypot(c, d) if abs(d) > 1e-6 else item.width
                    for i, letter in enumerate(item.get_text()):
                        if not letter.isspace(): letters.append(Letter(letter, (e - left) * scale, (top - f) * scale, -degrees(atan2(b, a)), 0 if i else long * scale, em * scale, item.fontname.split('+')[-1]))
                elif isinstance(item, LTContainer):
                    for one in item: walk(one)
            walk(layout); found.append(letters)
    return found

class Page:
    """Finds words among the letters of a page. Those that were asked for in the order of the file are looked for from where the last ones ended."""
    def __init__(self, letters): self.letters, self.said, self.at = letters, ''.join(l.text for l in letters), 0
    def find(self, words, anywhere=False):
        flat = ''.join(words.split()); at = self.said.find(flat, 0 if anywhere else self.at)
        if at < 0: return None
        if not anywhere: self.at = at + len(flat)
        return self.letters[at:at + len(flat)]
