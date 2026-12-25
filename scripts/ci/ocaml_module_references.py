# pyright: strict
"""Which modules an OCaml source refers to, read without the compiler."""

from __future__ import annotations

from collections.abc import Iterator
from functools import cache
from pathlib import Path
import re


# Retain identifiers, but consume strings, quoted strings and character
# literals whole. Track comment depth because OCaml comments can nest.
OCAML_TOKENS = re.compile(
    r'\(\*|\*\)|"(?:\\[\s\S]|[^"\\])*"|'
    r"\{([a-z_]*)\|[\s\S]*?\|\1\}|"
    r"'(?:\\(?:[0-9]{3}|x[0-9a-fA-F]{2}|o[0-7]{3}|.)|[^'\\\n])'|"
    r"[A-Za-z_][A-Za-z_0-9']*"
)


# A constructor is spelled like a module, and `Error` is both: a change to
# error.ml selected every suite that matches a result (1782 suites, #62568).
# A name is a module when a dot follows it or when it stands where OCaml takes
# only a module: after open, include, `module type of` or `(module`, on the
# right of `module X =`, or alone between the parentheses of an application.
# There the name may end a path, as in `module Log = Masc.Keeper_turn_log`.
DOT_AFTER = re.compile(r"\s*\.")
CLOSING_AFTER = re.compile(r"\s*\)")
PATH_BEFORE = re.compile(r"(?:[A-Z][\w']*\s*\.\s*)+$")
MODULE_KEYWORDS = ("open", "open!", "include", "of", "module")
KEYWORD_BEFORE = re.compile(r"(?<![\w'])(?:open!?|include|of|module)$")
BINDING_BEFORE = re.compile(r"\bmodule\s[^=]*=$")
# How far back to look for the words before a name.
WORDS_BEFORE = 200


def names_a_module(source: str, start: int, end: int) -> bool:
    if DOT_AFTER.match(source, end):
        return True
    before = source[max(0, start - WORDS_BEFORE):start].rstrip()
    if before.endswith("."):
        before = PATH_BEFORE.sub("", before).rstrip()
    if before.endswith("("):
        before = before[:-1].rstrip()
        applied = bool(before) and (before[-1].isalnum() or before[-1] in "_')")
        if applied and CLOSING_AFTER.match(source, end):
            return True
    if before.endswith("="):
        return bool(BINDING_BEFORE.search(before))
    return before.endswith(MODULE_KEYWORDS) and bool(KEYWORD_BEFORE.search(before))


def module_references(source: str) -> Iterator[str]:
    comment_depth = 0
    for match in OCAML_TOKENS.finditer(source):
        token = match.group()
        if token == "(*":
            comment_depth += 1
        elif token == "*)" and comment_depth:
            comment_depth -= 1
        elif (comment_depth == 0 and "A" <= token[0] <= "Z"
              and names_a_module(source, match.start(), match.end())):
            yield token


@cache
def references_in(path: Path) -> frozenset[str]:
    return frozenset(module_references(path.read_text(encoding="utf-8")))
