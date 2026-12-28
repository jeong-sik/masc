open Board_types

type t
val prepare :
  Direct_submission.t option -> confirmed_targets:Agent_id.t list option ->
  ttl_hours:int -> post -> (t, board_error) result

type decision = Append of post | Existing of post
val decide :
  store -> policy:sub_boards_source_observation option -> t ->
  (decision, board_error) result
(** Hold persistence from this decision through the append. A lookup never
    returns [Append], even when a previous send has since been deleted. *)
