(** Selection and dependent in-memory rows shared by the Board's sweeper
    and explicit deletion. Callers hold persistence and state locks. *)
open Board_types

type t = {
  posts : Set_util.StringSet.t;
  comments : Set_util.StringSet.t;
}

val expired : store -> now:float -> t
(** Select one bounded pass from the primary tables without mutation. Prefer
    expired threads, then standalone replies. A parent stays until every
    reply can be removed, including replies missing from the display index. *)

val may_have_expired : store -> now:float -> bool
(** Whether a row can have expired by [now]. [false] spares {!expired}'s
    walk over every post and comment. *)

val note_added : store -> expires_at:float -> unit
(** A row that expires at [expires_at] was added; [0.0] never expires. *)

val forget_scan : store -> unit
(** Rows were replaced from a file, so the next sweep has to look at all. *)

val record_scan : store -> unit
(** Remember the earliest expiry among the rows the store holds now. *)

val remove_dependents : store -> t -> int * int
(** Remove only reactions and votes pointing to selected targets. A missing
    target by itself is no evidence of deletion. Returns reactions, votes. *)
