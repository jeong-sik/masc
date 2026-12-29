(* The TUI and host share the normalized action input. Store records
   and other Lane values use the same object rules. *)
let canonical = Lane_action_wire.canonical
let unique = Lane_action_wire.unique

let text fields key = match List.assoc_opt key fields with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | _ -> Error (key ^ " requires a non-blank string")
let object_ = function `Assoc fields -> Ok fields | _ -> Error "expected an object"
