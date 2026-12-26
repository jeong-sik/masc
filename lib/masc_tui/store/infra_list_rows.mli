(** How many rows the list in a pane of the open Infra tab shows at once. *)

val shown : pane:int -> Model.t -> int
(** A selection moves its list by this many. An estimate for the repositories
    and their changes. *)
