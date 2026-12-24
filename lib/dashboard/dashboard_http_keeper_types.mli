(** The bound shared by the dashboard reads of a Keeper's decision log. *)

val decision_tail_max_bytes : int
(** Maximum bytes one dashboard read takes from a Keeper's active decision log. *)
