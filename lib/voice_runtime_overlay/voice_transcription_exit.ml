type t =
  | Not_sent
  | May_have_been_sent

(* Cmdliner ends with 124 and 125, and an unusable [--status-fd] with 2. *)
let not_sent = 3

let status = function
  | Not_sent -> not_sent
  | May_have_been_sent -> 1
;;

let of_status status = if status = not_sent then Not_sent else May_have_been_sent
