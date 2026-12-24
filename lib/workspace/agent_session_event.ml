type t =
  | Session_bound
  | Session_rebound
  | Session_ended

let to_string = function
  | Session_bound -> "session_bound"
  | Session_rebound -> "session_rebound"
  | Session_ended -> "session_ended"
;;
