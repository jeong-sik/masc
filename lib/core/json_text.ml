let inline_bytes = 2048

(* Charges a string twice its length, for escapes, and stops at the first
   value past the bound, so a large value costs no more to ask about than a
   small one. *)
let fits ~bytes json =
  let text left s = left - 2 - (2 * String.length s) in
  let rec value left json =
    if left < 0
    then left
    else (
      match json with
      | `Null -> left - 4
      | `Bool _ -> left - 5
      | `Int _ -> left - 20
      | `Intlit digits -> left - String.length digits
      | `Float _ -> left - 24
      | `String s -> text left s
      | `List items -> list (left - 2) items
      | `Assoc fields -> assoc (left - 2) fields)
  and list left = function
    | [] -> left
    | item :: rest -> if left < 0 then left else list (value (left - 1) item) rest
  and assoc left = function
    | [] -> left
    | (name, item) :: rest ->
      if left < 0 then left else assoc (value (text left name - 2) item) rest
  in
  value bytes (json : Yojson.Safe.t) >= 0
;;

let encode ~name json f =
  let write () = f (Yojson.Safe.to_string json) in
  if fits ~bytes:inline_bytes json
  then write ()
  else Pool_work.submit (Pool_work.cpu ~name write)
;;

let encode_to_end ~name json f =
  let write () = encode ~name json f in
  match Eio_guard.execution_context () with
  | Eio_guard.Eio_fiber -> Eio.Cancel.protect write
  | Eio_guard.Non_eio -> write ()
;;
