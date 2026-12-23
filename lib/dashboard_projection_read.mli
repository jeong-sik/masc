(** A projection of a Keeper and whether its sources read. *)

type completeness = Complete | Partial of string
(** [Partial detail] stands beside the rows that did read. [detail] is
    diagnostic data; consumers branch on the constructor, never its text. *)

type observation = {
  json : Yojson.Safe.t;
  completeness : completeness;
}

val combine_completeness : completeness -> completeness -> completeness

val json_with_read_diagnostics : observation -> Yojson.Safe.t
(** Preserve the body and merge two fields into [projection_diagnostics]:
    [read_completeness] is exactly ["complete"] or ["partial"], and
    [read_error] is respectively [null] or the actual diagnostic string.
    These values come from the producer's typed read outcome. Complete reads
    explicitly clear the previous read error. *)
