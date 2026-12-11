type t = Claim | Start | Done_action | Cancel | Release | Submit_for_verification
[@@deriving enumerate]

let to_string = function
  | Claim -> "claim"
  | Start -> "start"
  | Done_action -> "done"
  | Cancel -> "cancel"
  | Release -> "release"
  | Submit_for_verification -> "submit_for_verification"

let of_string tag = List.find_opt (fun action -> String.equal (to_string action) tag) all
let to_yojson action = `String (to_string action)
let of_yojson = function
  | `String tag -> Option.to_result ~none:("unknown committed Task action: " ^ tag) (of_string tag)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
      Error "committed Task action requires a string"
