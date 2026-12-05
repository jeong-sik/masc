type t =
  | Completed
  | Checkpointed
  | Input_required
  | Cancelled
  | Skipped
  | Failed
  | Rested
[@@deriving enumerate]

let to_string = function
  | Completed -> "completed"
  | Checkpointed -> "checkpointed"
  | Input_required -> "input_required"
  | Cancelled -> "cancelled"
  | Skipped -> "skipped"
  | Failed -> "failed"
  | Rested -> "rested"
;;

(* Exact inverse over the enumerated constructors, so a new way for a turn
   to end is spelled once in [to_string] and read back here unchanged. *)
let of_string token =
  List.find_opt (fun candidate -> String.equal (to_string candidate) token) all
;;
