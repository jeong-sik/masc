type t = Live | Rehearsal | Off

let to_string = function
  | Live -> "live"
  | Rehearsal -> "rehearsal"
  | Off -> "off"

let of_string text = List.find_opt (fun mode -> String.equal (to_string mode) text) [ Live; Rehearsal; Off ]

let read db =
  Result.bind (Radio_store_database.meta db "mode") (function
    | None -> Ok Live
    | Some text -> Option.to_result (of_string text) ~none:(Printf.sprintf "%S is no mode of the station" text))

let on_air db = Result.map (fun mode -> mode = Live) (read db)
