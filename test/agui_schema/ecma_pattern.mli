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
    (patterns are not anchored implicitly). The string is read as UTF-8,
    except that the three bytes Yojson writes for an escaped lone surrogate
    (ED A0 80 to ED BF BF for [\uD800] to [\uDFFF]) read as that surrogate,
    the code point ECMA-262 sees. Any other byte that does not begin a valid
    sequence reads as U+FFFD.

    A pattern compiles to an automaton that {!search} runs over the string
    once, so time grows with the string length times the automaton's size.
    {!compile} refuses a pattern whose counted repetitions expand it past
    100 000 states, counting an iteration of an empty body as one. *)

type t

val compile : string -> (t, string) result
(** The error says where and why the pattern is refused. *)

val search : t -> string -> bool
