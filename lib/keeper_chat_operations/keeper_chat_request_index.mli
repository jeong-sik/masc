(** Immutable, generation-independent index of candidate identities. Sequence
    coverage and typed source validation belong to the operation store. *)

type cursor =
  { created_at : float
  ; operation_id : Keeper_operation_id.t
  }

type t

val empty : t

val add : t -> sender:string -> cursor -> (t, Keeper_operation_id.t) result
(** A queue reorder revisits an identical candidate. A changed admission
    for an already recorded operation ID returns that conflicting ID. *)

val select : t -> sender:string -> before:cursor option -> count:int -> cursor list
(** Descending creation time and operation ID. [before] is exclusive.
    Reads at most [count] keys without walking other senders or newer keys. *)
