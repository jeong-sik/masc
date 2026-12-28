(** Source locations in a sheet's user messages. A citation is the model's
    explanation, never a verdict about whether the request was met. *)
type line
type t
type citations

val lines : turn:int -> string -> line list
val lines_json : line list -> Yojson.Safe.t
val citation_schema : Yojson.Safe.t
val read : line list -> Yojson.Safe.t -> (citations, string) result

(** Attach the model's citations to the validated, renumbered changes.
    [previous] is the prior displayed edit relative to the same original
    draft, empty before the first proposal. Additions follow a route
    across renumbering. Removals refer to a specific original id. *)
val resolve :
  lines:line list ->
  previous:Patchbay_cable_changes.t ->
  added:(Patchbay_signal.cable * citations) list ->
  removed:(string * citations) list ->
  Patchbay_cable_changes.t -> (t, string) result

val to_json : t -> Yojson.Safe.t
