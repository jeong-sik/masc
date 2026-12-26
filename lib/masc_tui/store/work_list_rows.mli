(** How many rows the list in a pane of the open Work tab shows at once. A
    selection slides its list by this many. *)

val shown : pane_index:int -> Model.t -> int
(** An estimate for the inbox and for the verifications beside the Goals. *)
