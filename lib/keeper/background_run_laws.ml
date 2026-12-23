
type 'e worker =
| No_worker
| Working
| Ended_here of 'e

(** val end_to_settle :
    ('a1 -> 'a2) -> 'a2 worker -> 'a1 -> 'a2 option -> 'a2 option **)

let end_to_settle absence w opened saved =
  match w with
  | No_worker ->
    (match saved with
     | Some e -> Some e
     | None -> Some (absence opened))
  | Working -> None
  | Ended_here e ->
    (match saved with
     | Some earlier -> Some earlier
     | None -> Some e)
