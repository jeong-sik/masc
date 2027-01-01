(** The public Board threads behind one complete proposal. A comment is
    evidence from its thread. Different turns or Keeper names alone do not
    establish distinct sources. No post body or ID leaves the snapshot. *)
type t

val trace :
  find:(string -> Keeper_memory_os_types.fact option) -> string list -> t option
(** Trace every cited fact through its premises in the exact snapshot shown
    to the Librarian. [None] if any origin is unknown, personal, missing,
    cyclic or a transcript without an external source identity. *)

val disjoint : t -> t -> bool
val union : t list -> t list -> t list
(** Preserve each complete proposal as a unit, deduplicating replays. *)

val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
