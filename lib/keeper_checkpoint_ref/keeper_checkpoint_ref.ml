type t =
  { trace_id : Keeper_id.Trace_id.t
  ; turn_count : int
  ; sha256 : Agent_core_sha256.t
  }

type create_error = Negative_turn_count of int

(* A 13-109 MB checkpoint hashed in one digestif call held every other domain
   at the next stop-the-world barrier. Agent_core_sha256 feeds bounded slices,
   so the hash answers those requests between slices. *)
let sha256_of_canonical_bytes bytes = Agent_core_sha256.digest_string bytes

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
