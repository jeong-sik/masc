type error = Goal_id_blank | Goal_id_padded of string

let error_to_string = function
  | Goal_id_blank -> "goal id cannot be blank"
  | Goal_id_padded raw_id ->
    Printf.sprintf "goal id %S must not have leading or trailing whitespace" raw_id

let validate raw_id =
  let trimmed = String.trim raw_id in
  if String.equal trimmed "" then Error Goal_id_blank
  else if not (String.equal trimmed raw_id) then
    Error (Goal_id_padded raw_id)
  else Ok ()
