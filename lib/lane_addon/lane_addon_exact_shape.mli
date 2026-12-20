(** Partial consumer-schema guard for Exact Output. Applies also to JSON
    mode providers that only guarantee syntactically valid JSON. *)

type issue =
  | Missing_required_key of string
  | Incompatible_required_shape of string
  | Overlapping_one_of of string

val issue : at:string -> Yojson.Safe.t -> Yojson.Safe.t -> issue option
(** Check the visited properties, closed objects, [prefixItems],
    remaining [items], bounds, primitive
    constraints and sibling [allOf], [anyOf] and [oneOf] assertions.
    Respect the declared draft for tuple items, reference siblings and
    boolean exclusive bounds. An unspecified dialect uses 2020-12.
    Unchecked foreign keywords cannot establish a second definite match.
    [None] means no incompatibility was established, not full dialect
    validation. Consumer integer limits can exceed the native tool range. *)

val to_string : issue -> string
