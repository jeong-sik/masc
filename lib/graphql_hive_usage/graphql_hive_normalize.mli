(** The operation text Hive's usage report carries (RFC
    the-registry-knows-who-reads-each-field §3.4).

    It is the text [normalizeOperation] of [@graphql-hive/core] 0.24.0 prints
    with [hideLiterals] and [removeAliases] on
    ([esm/normalize/operation.js:8-70]):

    - every [Int] and [Float] literal becomes [0], every string [""];
    - aliases are dropped;
    - arguments of fields and directives, selections, definitions, variable
      definitions, and the directives of fragment spreads, inline fragments
      and fragment definitions are sorted. Directives on fields and on
      operations keep their order;
    - the result is graphql-js [print] with ignored characters stripped:
      tokens with no space between them unless two names, numbers or strings
      meet, or a name, number or string meets [...].

    Selections sort by kind (field, fragment spread, inline fragment), then by
    name; definitions sort fragments before operations, then by name. Nodes
    with no name sort after named ones of the same kind. Ties keep their
    order. *)

val document : Graphql_parser.document -> string
