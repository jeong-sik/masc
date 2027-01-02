"""The colors that an exported document takes from its page, as they stand on white paper."""

from collections.abc import Sequence
from dataclasses import dataclass
import re

WHITE = 255
# WCAG AA asks for this much of letters of any size.
READABLE = 4.5


@dataclass(frozen=True, slots=True)
class Color:
    """Red, green and blue, each to 255."""

    red: int
    green: int
    blue: int

    @property
    def code(self) -> str:
        return f"{self.red:02X}{self.green:02X}{self.blue:02X}"

    def tint(self, share: float) -> str:
        """The color of paper that takes this share of the ink."""
        return Color(*(round(WHITE + (part - WHITE) * share) for part in (self.red, self.green, self.blue))).code

    def readable_on_paper(self) -> bool:
        """WCAG 2.2, contrast against white."""
        red, green, blue = (
            part / 12.92 if part <= 0.04045 else ((part + 0.055) / 1.055) ** 2.4
            for part in (value / WHITE for value in (self.red, self.green, self.blue))
        )
        return 1.05 / (0.2126 * red + 0.7152 * green + 0.0722 * blue + 0.05) >= READABLE


def read(said: str) -> Color | None:
    """A color that the browser wrote as six digits."""
    if re.fullmatch(r"[0-9a-f]{6}", said) is None:
        return None
    return Color(*bytes.fromhex(said))


def read_all(said: str) -> Sequence[Color]:
    """Several of them with a space between, or none if one cannot be read."""
    colors = [read(one) for one in said.split()]
    return tuple(color for color in colors if color is not None) if all(colors) else ()
