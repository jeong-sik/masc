type t =
  | Unknown
  | Not_dispatched
  | No_visible_output
  | Response_observed
  | Tool_execution_observed

let all =
  [ Unknown
  ; Not_dispatched
  ; No_visible_output
  ; Response_observed
  ; Tool_execution_observed
  ]
;;

let to_string = function
  | Unknown -> "unknown"
  | Not_dispatched -> "not_dispatched"
  | No_visible_output -> "no_visible_output"
  | Response_observed -> "response_observed"
  | Tool_execution_observed -> "tool_execution_observed"
;;

(* Decoding goes through [to_string] over [all], so the two directions
   cannot drift: adding a constructor forces [to_string] to name it, and
   this search then accepts exactly the spellings [to_string] emits. *)
let of_string str =
  List.find_map
    (fun label ->
       if String.equal str (to_string label) then Some label else None)
    all
;;
