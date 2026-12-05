(** The keys of a Task row's ["unanswered_rejection"] object. The server
    writes all of them and a reader names the ones it reads through the same
    list. *)
type t =
  | Verification_id
  | Authority
  | Committed_at
  | Delivery
[@@deriving enumerate]

val to_string : t -> string
