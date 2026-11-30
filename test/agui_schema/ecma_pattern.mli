(** JSON Schema [pattern]: the part of ECMA-262 regular expressions (with
    the [u] flag) this validator needs, matched over code points.

    Accepted syntax: literal characters; [\] followed by a syntax character
    or [/]; [.]; character classes [[...]] and [[^...]] of literals, ranges
    [a-z] and [\]-escapes (also [\-]); groups [( )]; alternation [|]; the
    greedy quantifiers [*], [+], [?], [{n}], [{n,}] and [{n,m}]; and the
    anchors [^] and [$]. {!compile} refuses everything else, among it class
    escapes such as [\w] or [\d], [\b], [(?...)], lazy quantifiers, and an
    unescaped [-] or [[] inside a class, so a pattern never runs with a
    meaning ECMA-262 does not give it.

    {!search} answers whether the pattern matches anywhere in the string
    (patterns are not anchored implicitly). The string is read as UTF-8; a
    byte that does not begin a valid sequence reads as U+FFFD. Matching
    backtracks, so a pattern with nested unbounded repetition can take time
    exponential in the string length. *)

type t

val compile : string -> (t, string) result
(** The error says where and why the pattern is refused. *)

val search : t -> string -> bool
