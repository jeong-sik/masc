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

val remove_dependents : store -> t -> int * int
(** Remove only reactions and votes pointing to selected targets. A missing
    target by itself is no evidence of deletion. Returns reactions, votes. *)
