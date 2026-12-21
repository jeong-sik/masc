(** Mutable collection of finite, nonnegative measurements. Use one
    writer per collection. Concurrent readers can use separate workspaces
    after the writer finishes. *)
type t
val create : unit -> t
val length : t -> int

val valid : float -> bool
(** Zero is measured. Negative and nonfinite inputs are unavailable. *)

val add : t -> float -> unit
(** Record a valid measurement. Other inputs leave the population unchanged. *)

type summary = { median : float; tail : float; maximum : float }

val reader : population:t -> t -> summary option
(** Return a reader with its own reusable scratch space. [population] is
    a sizing hint. The rounded p50 and p95 use {!Tool_rank_laws.rank}.
    An empty collection gives [None]. Reads preserve the input collection.
    A reader can be reused sequentially across collections. *)
