(** The story so far, as whoever is asked reads it. *)

val scene : Trpg_event.scene -> Yojson.Safe.t
val declarations : Trpg_state.t -> int -> Yojson.Safe.t
(** What each seat did in this round, and what its dice came to. *)

val result : Trpg_state.t -> int -> Yojson.Safe.t
(** What the round came to. [null] until it is counted. *)

val rounds : Trpg_state.t -> last:int -> most:int -> Yojson.Safe.t
(** This many rounds up to round [last], oldest first, each whole. *)

val character : Trpg_state.character -> Yojson.Safe.t
