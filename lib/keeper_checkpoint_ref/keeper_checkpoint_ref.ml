type t =
  { trace_id : Keeper_id.Trace_id.t
  ; turn_count : int
  ; sha256 : Agent_core_sha256.t
  }

type create_error = Negative_turn_count of int

let of_persisted ~trace_id ~turn_count ~sha256 =
  if turn_count < 0
  then Error (Negative_turn_count turn_count)
  else Ok { trace_id; turn_count; sha256 }
;;

let equal left right =
  Keeper_id.Trace_id.equal left.trace_id right.trace_id
  && Int.equal left.turn_count right.turn_count
  && Agent_core_sha256.equal left.sha256 right.sha256
;;
