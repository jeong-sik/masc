"""Read, work out and write the formulas that a page gives the cells of a table.

A formula is read into the terms below and written from them, never copied. What
they cannot hold, such as a link, another file or another program, has no way
into a workbook.
"""

from collections.abc import Iterator, Mapping
from dataclasses import dataclass
from decimal import ROUND_HALF_UP, Context, Decimal, DecimalException
from enum import Enum, auto
from graphlib import CycleError, TopologicalSorter
import re
from typing import Literal, Union

# A 64-bit float keeps this many decimal digits, and Excel rounds what it has to them.
EXACT_DIGITS = 15
EXACT = Context(prec=EXACT_DIGITS)
# Limits of Excel.
LONGEST_FORMULA = 8192
DEEPEST_NESTING = 64
MOST_ARGUMENTS = 255

LETTERS = 26

Place = tuple[int, int]  # row, column, both from 0


@dataclass(frozen=True, slots=True)
class Cell:
    row: int
    column: int
    row_fixed: bool = False
    column_fixed: bool = False


@dataclass(frozen=True, slots=True)
class Area:
    first: Cell  # the top left corner
    last: Cell


@dataclass(frozen=True, slots=True)
class Amount:
    value: Decimal


@dataclass(frozen=True, slots=True)
class Percent:
    of: "Term"


@dataclass(frozen=True, slots=True)
class Negative:
    of: "Term"


@dataclass(frozen=True, slots=True)
class Multiplied:
    first: "Term"
    rest: tuple[tuple[Literal["*", "/"], "Term"], ...]


@dataclass(frozen=True, slots=True)
class Added:
    first: "Term"
    rest: tuple[tuple[Literal["+", "-"], "Term"], ...]


@dataclass(frozen=True, slots=True)
class Round:
    of: "Term"
    digits: "Term"


@dataclass(frozen=True, slots=True)
class Over:
    name: Literal["SUM", "AVERAGE", "MIN", "MAX"]
    given: tuple[Union["Term", Area], ...]


Term = Amount | Cell | Percent | Negative | Multiplied | Added | Round | Over


class Held(Enum):
    """What a cell without a number holds."""

    NOTHING = auto()
    WORDS = auto()
    DAY = auto()


Content = Decimal | Held


@dataclass(frozen=True, slots=True)
class Kept:
    term: Term
    value: Decimal


@dataclass(frozen=True, slots=True)
class Refused:
    why: str
    gives: Decimal | None = None


class Unworkable(Exception):
    """Why a formula cannot be read or worked out, told to whoever opens the sheet."""


TOKEN = re.compile(
    r"\s*(?:(?P<cell>\$?[A-Z]{1,3}\$?[1-9][0-9]{0,6})|(?P<name>[A-Z]+)"
    r"|(?P<number>[0-9]{1,15}(?:\.[0-9]{1,15})?)|(?P<mark>[-+*/%(),:]))",
    re.ASCII,
)
ADDRESS = re.compile(r"(\$?)([A-Z]+)(\$?)([0-9]+)")
ONE_CELL = re.compile(r"=\s*(?:(?:'(?P<quoted>(?:[^']|'')+)'|(?P<bare>[^\s'!]+))\s*!\s*)?(?P<cell>\$?[A-Za-z]{1,3}\$?[1-9][0-9]{0,6})")


def address(cell: Cell) -> str:
    letters, left = "", cell.column + 1
    while left:
        left, letter = divmod(left - 1, LETTERS)
        letters = chr(ord("A") + letter) + letters
    return f"{'$' * cell.column_fixed}{letters}{'$' * cell.row_fixed}{cell.row + 1}"


def cell_at(name: str) -> Cell:
    match = ADDRESS.fullmatch(name)
    if match is None:
        raise ValueError(f"not the address of a cell: {name}")
    column = 0
    for letter in match[2]:
        column = column * LETTERS + ord(letter) - ord("A") + 1
    return Cell(int(match[4]) - 1, column - 1, row_fixed=match[3] == "$", column_fixed=match[1] == "$")


def area(one: Cell, other: Cell) -> Area:
    """The cells between two corners, whichever two were named."""
    top, bottom = sorted([(one.row, one.row_fixed), (other.row, other.row_fixed)])
    left, right = sorted([(one.column, one.column_fixed), (other.column, other.column_fixed)])
    return Area(Cell(top[0], left[0], top[1], left[1]), Cell(bottom[0], right[0], bottom[1], right[1]))


class Reader:
    """Reads one formula, a level of the grammar in each method."""

    def __init__(self, source: str) -> None:
        text = source.strip()
        if not text.startswith("="):
            raise Unworkable("수식은 =로 시작해야 합니다")
        if len(text) > LONGEST_FORMULA:
            raise Unworkable(f"엑셀 수식은 {LONGEST_FORMULA:,}자를 넘을 수 없습니다")
        self.source = text
        self.depth = 0
        self.place = 0
        self.tokens: list[tuple[str, str, int]] = []
        # Only these letters: some others turn into two when they are made large.
        text = re.sub("[a-z]+", lambda letters: letters[0].upper(), text)
        at = 1
        while at < len(text):
            match = TOKEN.match(text, at)
            if match is None:
                break
            kind = str(match.lastgroup)
            self.tokens.append((kind, match[kind], match.start(kind)))
            at = match.end()
        self.tokens.append(("end" if at == len(text) else "unknown", "", at))

    def unread(self, at: int) -> Unworkable:
        rest = self.source[at:].strip()
        return Unworkable(f"여기부터 읽지 못했습니다: {quoted(rest)}" if rest else "수식이 중간에 끝났습니다")

    def next_is(self, *marks: str) -> bool:
        kind, text, _ = self.tokens[self.place]
        return kind == "mark" and text in marks

    def take(self) -> tuple[str, str, int]:
        token = self.tokens[self.place]
        self.place += 1
        return token

    def expect(self, mark: str) -> None:
        if not self.next_is(mark):
            raise self.unread(self.tokens[self.place][2])
        self.place += 1

    def formula(self) -> Term:
        term = self.added()
        kind, _, at = self.tokens[self.place]
        if kind != "end":
            raise self.unread(at)
        return term

    def added(self) -> Term:
        first = self.multiplied()
        rest: list[tuple[Literal["+", "-"], Term]] = []
        while self.next_is("+", "-"):
            sign: Literal["+", "-"] = "+" if self.take()[1] == "+" else "-"
            rest.append((sign, self.multiplied()))
        return Added(first, tuple(rest)) if rest else first

    def multiplied(self) -> Term:
        first = self.signed()
        rest: list[tuple[Literal["*", "/"], Term]] = []
        while self.next_is("*", "/"):
            sign: Literal["*", "/"] = "*" if self.take()[1] == "*" else "/"
            rest.append((sign, self.signed()))
        return Multiplied(first, tuple(rest)) if rest else first

    def signed(self) -> Term:
        if not self.next_is("-"):
            return self.percent()
        self.take()
        return Negative(self.percent())

    def percent(self) -> Term:
        term = self.unit()
        if not self.next_is("%"):
            return term
        self.take()
        return Percent(term)

    def unit(self) -> Term:
        kind, text, at = self.take()
        match kind, text:
            case "number", _:
                value = Decimal(text)
                if len(value.as_tuple().digits) > EXACT_DIGITS:
                    raise Unworkable(f"숫자가 {EXACT_DIGITS}자리를 넘습니다: {text}")
                return Amount(value)
            case "cell", _:
                return cell_at(text)
            case "mark", "(":
                self.deeper()
                term = self.added()
                self.expect(")")
                self.depth -= 1
                return term
            case "name", "ROUND":
                self.expect("(")
                self.deeper()
                of = self.added()
                self.expect(",")
                digits = self.added()
                self.expect(")")
                self.depth -= 1
                return Round(of, digits)
            case "name", ("SUM" | "AVERAGE" | "MIN" | "MAX") as name:
                self.expect("(")
                self.deeper()
                given = [self.argument()]
                while self.next_is(","):
                    self.take()
                    given.append(self.argument())
                self.expect(")")
                self.depth -= 1
                if len(given) > MOST_ARGUMENTS:
                    raise Unworkable(f"{name}에 넣을 수 있는 것은 {MOST_ARGUMENTS}개까지입니다")
                return Over(name, tuple(given))
            case _:
                raise self.unread(at)

    def argument(self) -> Term | Area:
        if self.tokens[self.place][0] != "cell" or self.tokens[self.place + 1][1] != ":":
            return self.added()
        first = cell_at(self.take()[1])
        self.expect(":")
        kind, text, at = self.take()
        if kind != "cell":
            raise self.unread(at)
        return area(first, cell_at(text))

    def deeper(self) -> None:
        self.depth += 1
        if self.depth > DEEPEST_NESTING:
            raise Unworkable(f"괄호가 {DEEPEST_NESTING}겹을 넘습니다")


LONGEST_QUOTE = 120


def quoted(text: str) -> str:
    """Words of the page on one line, without the characters that XML cannot hold."""
    line = "".join(letter if letter.isprintable() else " " for letter in text)
    return line if len(line) <= LONGEST_QUOTE else line[:LONGEST_QUOTE] + "…"


def read(source: str) -> Term:
    return Reader(source).formula()


def read_one_cell(source: str) -> tuple[str | None, Cell]:
    """The sheet, if it is named, and the cell of a formula that names a cell and nothing else."""
    match = ONE_CELL.fullmatch(source.strip())
    if match is None:
        raise Unworkable("글 속 숫자는 표의 한 칸만 가리킬 수 있습니다: ='표 이름'!B2")
    quoted_name = match["quoted"]
    return match["bare"] if quoted_name is None else quoted_name.replace("''", "'"), cell_at(match["cell"].upper())


def in_sheet(name: str, cell: Cell) -> str:
    return "'" + name.replace("'", "''") + "'!" + address(cell)


def written(term: Term | Area, beside: int = 0) -> str:
    """The formula in Excel's own words. [beside] is how tightly the term around it binds."""
    match term:
        case Amount(value):
            return format(value, "f")
        case Cell():
            return address(term)
        case Area(first, last):
            return f"{address(first)}:{address(last)}"
        case Round(of, digits):
            return f"ROUND({written(of)},{written(digits)})"
        case Over(name, given):
            return f"{name}({','.join(written(one) for one in given)})"
        case Percent(of):
            binds, text = 4, written(of, 4) + "%"
        case Negative(of):
            binds, text = 3, "-" + written(of, 3)
        case Multiplied(first, rest):
            binds, text = 2, written(first, 2) + "".join(sign + written(one, 2) for sign, one in rest)
        case Added(first, rest):
            binds, text = 1, written(first, 1) + "".join(sign + written(one, 1) for sign, one in rest)
    return text if binds > beside else f"({text})"


def references(term: Term | Area) -> Iterator[Area]:
    """Every cell and area that the formula names, a single cell as the area it is."""
    match term:
        case Amount():
            return
        case Cell():
            yield Area(term, term)
        case Area():
            yield term
        case Percent(of) | Negative(of):
            yield from references(of)
        case Round(of, digits):
            yield from references(of)
            yield from references(digits)
        case Multiplied(first, rest) | Added(first, rest):
            yield from references(first)
            for _, one in rest:
                yield from references(one)
        case Over(_, given):
            for one in given:
                yield from references(one)


def places(named: Area) -> Iterator[Place]:
    for row in range(named.first.row, named.last.row + 1):
        for column in range(named.first.column, named.last.column + 1):
            yield row, column


def exact(value: Decimal) -> Decimal:
    return EXACT.plus(value)


def rounded(value: Decimal, digits: int) -> Decimal:
    value = exact(value)
    exponent = value.as_tuple().exponent
    if not isinstance(exponent, int) or -exponent <= digits:
        return value
    return value.quantize(Decimal(1).scaleb(-digits), ROUND_HALF_UP)


def number(term: Term, held: Mapping[Place, Content]) -> Decimal:
    match term:
        case Amount(value):
            return value
        case Cell(row, column):
            match held[row, column]:
                case Decimal() as value:
                    return value
                case Held.NOTHING:
                    return Decimal(0)
                case Held.WORDS | Held.DAY:
                    raise Unworkable(f"숫자가 아닌 칸이 들어 있습니다: {address(term)}")
        case Percent(of):
            return number(of, held) / 100
        case Negative(of):
            return -number(of, held)
        case Multiplied(first, rest):
            value = number(first, held)
            for sign, one in rest:
                other = number(one, held)
                if sign == "*":
                    value *= other
                elif other == 0:
                    raise Unworkable(f"0으로 나눕니다: {quoted(written(one))}")
                else:
                    value /= other
            return value
        case Added(first, rest):
            value = number(first, held)
            for sign, one in rest:
                value = value + number(one, held) if sign == "+" else value - number(one, held)
            return value
        case Round(of, digits):
            return rounded(number(of, held), int(number(digits, held)))
        case Over(name, given):
            found = [value for one in given for value in numbers(one, held)]
            match name:
                case "SUM":
                    return sum(found, Decimal(0))
                case "AVERAGE":
                    if not found:
                        raise Unworkable("평균을 낼 숫자가 없습니다")
                    return sum(found, Decimal(0)) / len(found)
                case "MIN":
                    return min(found, default=Decimal(0))
                case "MAX":
                    return max(found, default=Decimal(0))


def numbers(given: Term | Area, held: Mapping[Place, Content]) -> Iterator[Decimal]:
    """What SUM and its like count: of the cells they are given, only the numbers."""
    match given:
        case Cell() | Area():
            for named in references(given):
                for place in places(named):
                    match held[place]:
                        case Decimal() as value:
                            yield value
                        case Held.NOTHING | Held.WORDS:
                            pass
                        case Held.DAY:
                            # Excel would count the days since 1900.
                            raise Unworkable(f"날짜 칸이 들어 있습니다: {address(Cell(*place))}")
        case _:
            yield number(given, held)


def outside(term: Term, held: Mapping[Place, Content]) -> str | None:
    """The first cell that the formula names and the table does not have."""
    for named in references(term):
        for corner in (named.first, named.last):
            if (corner.row, corner.column) not in held:
                return address(corner)
    return None


def in_order(needs: dict[Place, set[Place]]) -> tuple[list[Place], set[Place]]:
    """The formulas in the order they are worked out, and those that lead back to themselves."""
    # A running sum that takes in its own row would cost a new order for each of its rows.
    circular = {place for place, named in needs.items() if place in named}
    needs = {place: named - circular for place, named in needs.items() if place not in circular}
    while True:
        try:
            return list(TopologicalSorter(needs).static_order()), circular
        except CycleError as found:
            circular |= set(found.args[1])
            needs = {place: named - circular for place, named in needs.items() if place not in circular}


def settle(terms: Mapping[Place, Term], held: Mapping[Place, Content]) -> dict[Place, Kept | Refused]:
    """Keep each formula that gives the number its cell shows.

    [held] is what the cells show, with as many decimals as they show. A formula
    that is not kept leaves its cell with the shown number, which the others use."""
    found: dict[Place, Kept | Refused] = {}
    ready: dict[Place, Term] = {}
    for place, term in terms.items():
        missing = outside(term, held)
        if missing is not None:
            found[place] = Refused(f"표에 없는 칸을 가리킵니다: {missing}")
        elif not isinstance(held[place], Decimal):
            found[place] = Refused("이 칸에 보이는 것이 숫자가 아닙니다")
        else:
            ready[place] = term
    needs = {
        place: {other for named in references(term) for other in places(named) if other in ready}
        for place, term in ready.items()
    }
    order, circular = in_order(needs)
    for place in circular:
        found[place] = Refused("수식을 따라가면 이 칸으로 되돌아옵니다")
    now = dict(held)
    for place in order:
        shown = held[place]
        try:
            # The next formula takes the value whole: a third three times is one.
            whole = number(ready[place], now)
            value = exact(whole)
            # Excel shows a small number below zero as -0, which is not the 0 of the page.
            same = isinstance(shown, Decimal) and value.quantize(shown, ROUND_HALF_UP).compare_total(shown) == 0
        except Unworkable as problem:
            found[place] = Refused(str(problem))
        except DecimalException:
            found[place] = Refused("계산하기에 너무 크거나 작은 값이 나옵니다")
        else:
            if same:
                found[place] = Kept(ready[place], value)
                now[place] = whole
            else:
                found[place] = Refused("계산한 값이 보이는 숫자와 다릅니다", value)
    return found


def survives_sorting(term: Term, row: int, body: range) -> bool:
    """Whether the formula means the same after Excel sorts the rows of the body.

    A formula that moves takes its unfixed rows along, and the cells it names do
    not move with it unless they stand in its own row."""

    def stays(named: Area) -> bool:
        first, last = named.first, named.last
        if row in body and first.row == last.row == row:
            return not (first.row_fixed or last.row_fixed)
        whole = first.row <= body[0] and body[-1] <= last.row
        apart = last.row < body[0] or body[-1] < first.row
        return (whole or apart) and (row not in body or (first.row_fixed and last.row_fixed))

    return all(stays(named) for named in references(term))
