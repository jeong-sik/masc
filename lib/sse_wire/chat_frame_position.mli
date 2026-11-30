(** Where a Keeper chat frame sits on the wire: the journal seq of the event
    that produced it, and its index among that event's frames, counted from
    0 (RFC-agui-1-0-conformance D2, frame position and resume). One journal
    event can produce several frames, so the seq alone does not name a frame.

    Positions are ordered by seq, then index. Both parts are non-negative:
    the server builds them from a journal seq and a frame count, and the
    readers below refuse anything else. *)

type t = { seq : int; index : int }

val first : seq:int -> t
(** The first frame the event at [seq] produced. *)

val compare : t -> t -> int
val equal : t -> t -> bool

val to_sse_id : t -> string
(** The chat stream's SSE [id] field: [<seq>:<index>] in decimal. *)

val of_sse_id : string -> t option
(** Inverse of {!to_sse_id}. Each part is a non-negative decimal integer
    written with digits only: no sign, no space, no leading zero except a
    lone [0]. Anything else, and a part past [max_int], is [None]. *)

val to_observer_fields : t -> (string * Yojson.Safe.t) list
(** The observer stream's spelling: integer fields [seq] and [frame_index]. *)

val of_observer_fields :
  seq:int option -> frame_index:int option -> (t option, string) result
(** Inverse of {!to_observer_fields}: both fields or neither. A frame without
    a position carries neither. One field alone, or a negative value, is an
    error. *)
