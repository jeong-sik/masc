let said = function
  | Failure why -> why
  | End_of_file -> "the other side closed the connection"
  | Eio.Time.Timeout -> "there was no answer in time"
  | problem -> Printexc.to_string problem

let attempt act = match act () with
  | value -> Ok value
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception problem -> Error (said problem)

let or_fail = function Ok value -> value | Error why -> failwith why
