(** Observations attached to a World search or question result. Capture
    reads only the recorded tool row. It must never refresh any of the
    three stores or grant history access to the other end of a link. *)
type t

val source_fields
  :  Workspace_memory_context.original_state list
  -> World_memory_sources.alignment
  -> (string * Yojson.Safe.t) list

val conflict_field : string list -> string * Yojson.Safe.t

val present : (string * Yojson.Safe.t) list -> bool
(** These fact fields never belong on an indexed resource. *)

val recorded : fact_id:string -> (string * Yojson.Safe.t) list -> t option
(** Missing fields from earlier tools stay absent. Malformed data,
    including a duplicate or self-referential peer, refuses the row. *)

val consistent : (string * t) list -> bool
(** A page records peers on every fact or on none. Two returned
    endpoints must name one another. A peer may be outside this page. *)

val fields : t -> (string * Yojson.Safe.t) list
