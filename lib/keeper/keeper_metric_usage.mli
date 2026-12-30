(** Read the resolved usage projection of one Keeper metrics row. The
    terminal response, the resolved delta and the timing are separate facts. *)
type 'a reading = Reported of 'a | Unreported | Unread
type tokens = { input : int; output : int; total : int }
type t = private
  { tokens : tokens reading
  ; cache : Prompt_cache_counts.t reading
  ; resolution : Keeper_usage_resolution.t reading
  }

val projection : Keeper_usage_resolution.t -> Yojson.Safe.t
(** The nested [usage] field of a turn. It is written alongside the
    full resolution, including when the resolution has no delta. *)

val read : Yojson.Safe.t -> t
(** A resolution without its projection cannot establish a cache
    reading. The projection's token triple must agree with the resolution.
    A damaged optional split cannot invalidate an independent token total. *)

val values : string -> Yojson.Safe.t -> Yojson.Safe.t list
(** Keep all occurrences so ambiguous observations cannot silently win. *)
