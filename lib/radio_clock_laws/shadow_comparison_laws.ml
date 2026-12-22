
type ('choice, 'reason) outcome =
| Drift of 'choice
| Matched
| Explained of 'reason * 'reason list
| Unexplained

(** val accepted : ('a1, 'a2) outcome -> bool **)

let accepted = function
| Drift _ -> false
| Matched -> true
| Explained (_, _) -> true
| Unexplained -> false

(** val validate_match :
    'a3 option -> ('a1, 'a2) outcome -> ('a1, 'a2) outcome **)

let validate_match missing result = match result with
| Drift _ -> result
| Matched -> (match missing with
              | Some _ -> Unexplained
              | None -> result)
| Explained (_, _) -> result
| Unexplained -> result

(** val assess :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 -> (unit -> 'a2 list) -> ('a1,
    'a2) outcome **)

let assess same current recorded observed explain =
  if same current recorded
  then if same recorded observed
       then Matched
       else (match explain () with
             | [] -> Unexplained
             | r :: rs -> Explained (r, rs))
  else Drift current
