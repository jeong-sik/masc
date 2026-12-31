"""What assets/document-renderer/workbook_kept.py calls lost, on workbooks written by hand."""

import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest
from zipfile import ZipFile

SCRIPT = Path(__file__).parents[2] / "assets/document-renderer/workbook_kept.py"
spec = importlib.util.spec_from_file_location("excel_kept", SCRIPT)
assert spec is not None and spec.loader is not None
kept = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = kept
spec.loader.exec_module(kept)

MAIN = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
OFFICE = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"


def relations(*links: tuple[str, str, str]) -> str:
    rows = "".join(f'<Relationship Id="{i}" Type="{OFFICE}/{kind}" Target="{target}"/>' for i, kind, target in links)
    return f'<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">{rows}</Relationships>'


PLAIN = "<fonts><font/></fonts><fills><fill/></fills><cellXfs><xf/></cellXfs>"


def workbook(path: Path, cells: str, after: str = "", notes: tuple[str, str] | None = None, styles: str = PLAIN, table: str = "") -> Path:
    """`notes` is where the comments are kept, and the cell that has one."""
    with ZipFile(path, "w") as archive:
        archive.writestr("_rels/.rels", relations(("a", "officeDocument", "xl/workbook.xml")))
        archive.writestr("xl/workbook.xml", f'<workbook xmlns="{MAIN}" xmlns:r="{OFFICE}"><sheets><sheet name="S" r:id="s"/></sheets></workbook>')
        archive.writestr("xl/_rels/workbook.xml.rels", relations(("s", "worksheet", "worksheets/sheet1.xml"), ("t", "styles", "styles.xml")))
        archive.writestr("xl/styles.xml", f'<styleSheet xmlns="{MAIN}">{styles}</styleSheet>')
        archive.writestr("xl/worksheets/sheet1.xml", f'<worksheet xmlns="{MAIN}"><sheetData><row r="1">{cells}</row></sheetData>{after}</worksheet>')
        links = [("t", "table", "../tables/table1.xml")] if table else []
        if table:
            archive.writestr("xl/tables/table1.xml", f'<table xmlns="{MAIN}" displayName="T" ref="A1:B3">{table}</table>')
        if notes is not None:
            place, cell = notes
            links.append(("n", "comments", f"../{place}"))
            archive.writestr(f"xl/{place}", f'<comments xmlns="{MAIN}"><commentList><comment ref="{cell}"><text><t>note</t></text></comment></commentList></comments>')
        archive.writestr("xl/worksheets/_rels/sheet1.xml.rels", relations(*links))
    return path


CELLS = '<c r="A1"><v>1</v></c><c r="B1"><f>_xlfn.XLOOKUP(1, A1:A1, A1:A1)</f><v>0.30000000000000004</v></c>'
RULE = '<dataValidations><dataValidation type="list" sqref="{}"><formula1>"a,b"</formula1></dataValidation></dataValidations>'


class Kept(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.before = workbook(self.folder / "before.xlsx", CELLS, RULE.format("C1"), ("comments1.xml", "A1"))

    def lost(self, cells: str, after: str = "", notes: tuple[str, str] | None = None) -> dict[str, tuple[tuple[str, ...], ...]]:
        saved = workbook(self.folder / "after.xlsx", cells, after, notes)
        return {o.feature: o.lost for o in kept.compare(self.before, saved) if o.lost}

    def formulas(self, before: Path, after: Path) -> dict[str, tuple[tuple[str, ...], ...]]:
        return {o.feature: o.lost for o in kept.compare(before, after) if o.feature == "formulas"}

    def test_another_way_to_write_the_same_file_loses_nothing(self) -> None:
        cells = '<c r="A1"><v>1.0</v></c><c r="B1"><f>XLOOKUP(1,A1:A1,A1:A1)</f><v>0.3</v></c><c r="Z1"><v>1</v></c>'
        self.assertEqual({}, self.lost(cells, RULE.format("C1"), ("comments/comment9.xml", "A1")))

    def test_a_rule_written_as_an_extension_is_the_same_rule(self) -> None:
        rule = (
            '<extLst><ext xmlns:x14="urn:x14" xmlns:xm="urn:xm"><x14:dataValidations><x14:dataValidation type="list">'
            '<x14:formula1><xm:f>"a,b"</xm:f></x14:formula1><xm:sqref>C1</xm:sqref>'
            "</x14:dataValidation></x14:dataValidations></ext></extLst>"
        )
        self.assertEqual({}, self.lost(CELLS, rule, ("comments1.xml", "A1")))

    def test_a_formula_shared_by_cells_is_the_formula_of_each(self) -> None:
        alone = '<c r="A1"><f>B1*$D$1+SUM(C1:C3)&amp;"B1"</f></c><c r="A2"><f>B2*$D$1+SUM(C2:C4)&amp;"B1"</f></c>'
        shared = '<c r="A1"><f t="shared" ref="A1:A2" si="0">B1*$D$1+SUM(C1:C3)&amp;"B1"</f></c><c r="A2"><f t="shared" si="0"/></c>'
        before = workbook(self.folder / "alone.xlsx", alone)
        self.assertEqual({"formulas": ()}, self.formulas(before, workbook(self.folder / "shared.xlsx", shared)))

    def test_a_shared_formula_that_changed_is_lost(self) -> None:
        shared = '<c r="A1"><f t="shared" ref="A1:A2" si="0">{}</f></c><c r="A2"><f t="shared" si="0"/></c>'
        before = workbook(self.folder / "one.xlsx", shared.format("B1*2"))
        after = workbook(self.folder / "other.xlsx", shared.format("$B$1*2"))
        self.assertEqual({"formulas": (("S", "A1", "B1*2"), ("S", "A2", "B2*2"))}, self.formulas(before, after))

    def test_an_edit_that_was_not_saved_is_noticed(self) -> None:
        after = workbook(self.folder / "edited.xlsx", '<c r="Z1"><v>1</v></c>')
        self.assertEqual((True, False), (kept.says(after, "Z1", "1"), kept.says(self.before, "Z1", "1")))

    def test_a_color_and_a_number_format_named_by_number_are_the_same(self) -> None:
        said = "<fonts><font/></fonts><fills><fill><patternFill><fgColor {}/></patternFill></fill></fills>"
        named = "<cellXfs><xf numFmtId='49'/></cellXfs>"
        spelled = "<numFmts><numFmt numFmtId='164' formatCode='@'/></numFmts>"
        cell = '<c r="A1"><v>1</v></c>'
        before = workbook(self.folder / "numbers.xlsx", cell, styles=said.format('indexed="43"') + named)
        after = workbook(self.folder / "names.xlsx", cell, styles=spelled + said.format('rgb="FFFFFF99"') + named.replace("49", "164"))
        kept_formats = [o for o in kept.compare(before, after) if o.feature == "cell formats"]
        self.assertEqual([(2, ())], [(o.had, o.lost) for o in kept_formats])

    def test_what_a_table_fills_and_filters_with_is_lost(self) -> None:
        rows = '<autoFilter ref="A1:B3"><filterColumn colId="1">{}</filterColumn></autoFilter>'
        columns = '<tableColumns><tableColumn id="1" name="a"/><tableColumn id="2" name="b">{}</tableColumn></tableColumns>'
        icon, fills = '<iconFilter iconSet="3Arrows" iconId="1"/>', "<calculatedColumnFormula>A2*2</calculatedColumnFormula>"
        before = workbook(self.folder / "table.xlsx", CELLS, table=rows.format(icon) + columns.format(fills))
        after = workbook(self.folder / "bare.xlsx", CELLS, table=rows.format("") + columns.format(""))
        self.assertEqual({
            "filters": (("S", "A1:B3", "1", "iconFilter", "iconId=1", "iconSet=3Arrows"),),
            "tables": (("S", "T", "column 2", "calculatedColumnFormula", "A2*2"),),
        }, {o.feature: o.lost for o in kept.compare(before, after) if o.lost})

    def test_what_a_rule_paints_with_is_lost(self) -> None:
        rule = '<conditionalFormatting sqref="A1"><cfRule type="expression" dxfId="0"><formula>A1&gt;0</formula></cfRule></conditionalFormatting>'
        styles = PLAIN + "<dxfs><dxf>{}</dxf></dxfs>"
        red = '<font><b/><i val="0"/></font><fill><patternFill><bgColor rgb="FFFF0000"/></patternFill></fill>'
        before = workbook(self.folder / "red.xlsx", CELLS, rule, styles=styles.format(red))
        after = workbook(self.folder / "plain.xlsx", CELLS, rule, styles=styles.format(""))
        lost = {o.feature: o.lost for o in kept.compare(before, after) if o.lost}
        self.assertEqual({"conditional formats": (("S", "A1", "expression", "", "A1>0", "fill FF0000", "font b"),)}, lost)

    def test_a_rule_that_carries_its_own_paint_is_the_same_rule(self) -> None:
        paint = '<font><b/></font><fill><patternFill patternType="solid">{}<bgColor rgb="FFFF0000"/></patternFill></fill>'
        rule = '<conditionalFormatting sqref="A1"><cfRule type="expression"{}><formula>A1&gt;0</formula>{}</cfRule></conditionalFormatting>'
        before = workbook(self.folder / "by-number.xlsx", CELLS, rule.format(' dxfId="0"', ""), styles=PLAIN + f"<dxfs><dxf>{paint.format('')}</dxf></dxfs>")
        after = workbook(self.folder / "inside.xlsx", CELLS, rule.format("", f"<dxf>{paint.format('<fgColor rgb=&quot;FFFF0000&quot;/>'.replace('&quot;', chr(34)))}</dxf>"))
        self.assertEqual({}, {o.feature: o.lost for o in kept.compare(before, after) if o.lost})

    def test_a_kind_of_element_that_nothing_compares_is_named(self) -> None:
        before = workbook(self.folder / "controls.xlsx", CELLS, '<controls><control shapeId="1"/></controls>')
        self.assertEqual((("control", "controls"), ()), (kept.gone(before, self.before), kept.gone(before, before)))

    def test_what_is_gone_is_named_with_its_place(self) -> None:
        self.assertEqual({"comments": (("S", "A1", "note"),), "input rules": (("S", "C1", "list", '"a,b"'),)}, self.lost(CELLS))

    def test_a_feature_on_another_cell_is_lost(self) -> None:
        self.assertEqual({"comments", "input rules"}, set(self.lost(CELLS, RULE.format("C2"), ("comments1.xml", "A2"))))

    def test_a_formula_turned_into_its_value_is_lost(self) -> None:
        cells = '<c r="A1"><v>1</v></c><c r="B1"><v>0.3</v></c>'
        self.assertEqual({"formulas"}, set(self.lost(cells, RULE.format("C1"), ("comments1.xml", "A1"))))


if __name__ == "__main__":
    unittest.main()
