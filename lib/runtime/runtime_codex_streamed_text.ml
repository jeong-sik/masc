(* The newest piece first. *)
type t = string list

let empty = []
let add piece t = piece :: t
let whole text = [ text ]
let contents t = String.concat "" (List.rev t)
let is_blank t = List.for_all (fun piece -> String.equal (String.trim piece) "") t

let rest t ~whole =
  let prefix = contents t in
  if String.starts_with ~prefix whole
  then (
    let held = String.length prefix in
    Some (String.sub whole held (String.length whole - held)))
  else None
;;
