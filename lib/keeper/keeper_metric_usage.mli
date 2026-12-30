(** Read the resolved usage projection of one Keeper metrics row. The
    terminal response, the resolved delta and the timing are separate facts. *)
type 'a reading = Reported of 'a | Unreported | Unread
type tokens = { input : int; output : int; total : int }
type t = private
  { tokens : tokens reading
  ; cache : Prompt_cache_counts.t reading
  ; resolution : Keeper_usage_resolution.t reading
  }

val read : Yojson.Safe.t -> t
(** A declared resolution must agree with the projection. A damaged
    optional split cannot invalidate an independent token total. *)

val values : string -> Yojson.Safe.t -> Yojson.Safe.t list
(** Keep all occurrences so ambiguous observations cannot silently win. *)
