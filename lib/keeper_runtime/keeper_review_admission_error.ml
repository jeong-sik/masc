type t =
  | Verifier_runtime_unsuitable of { detail : string }
  | Verifier_exact_slot_unadmitted of { detail : string }
  | Review_execution_owner_unavailable of { detail : string }

type Agent_core.Error.carrier += Review_admission_refused of t

let equal left right = left = right

let field = function
  | Verifier_runtime_unsuitable _ -> "verifier.runtime"
  | Verifier_exact_slot_unadmitted _ -> "verifier_exact.slots"
  | Review_execution_owner_unavailable _ -> "review.execution_owner"
;;

let detail = function
  | Verifier_runtime_unsuitable { detail }
  | Verifier_exact_slot_unadmitted { detail }
  | Review_execution_owner_unavailable { detail } -> detail
;;

let to_string refusal = Printf.sprintf "%s: %s" (field refusal) (detail refusal)

let is_lane_blocking = function
  | Verifier_exact_slot_unadmitted _ -> true
  | Verifier_runtime_unsuitable _ | Review_execution_owner_unavailable _ -> false
;;

let core_error refusal =
  Agent_core.Error.Internal_carried
    { message = to_string refusal; carrier = Review_admission_refused refusal }
;;

let of_core_error = function
  | Agent_core.Error.Internal_carried { carrier = Review_admission_refused refusal; _ } ->
    Some refusal
  | ( Agent_core.Error.Api _
    | Provider _
    | Agent _
    | Mcp _
    | Config _
    | Serialization _
    | Io _
    | Orchestration _
    | Media _
    | Internal _
    | Internal_carried _ ) -> None
;;
