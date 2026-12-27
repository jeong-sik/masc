type t =
  | Turn_failed
  | Cycle_failed
  | Provider_context_overflow

let to_label = function
  | Turn_failed -> "turn_failed"
  | Cycle_failed -> "cycle_failed"
  | Provider_context_overflow -> "provider_context_overflow"
;;
