
type 'k change =
| Keep
| Removed
| Move of 'k
| Invalid

type 'k event =
| Anchor of 'k * 'k
| Inspect of ('k -> 'k change)

type 'k path =
| Waiting
| Following of 'k * 'k list
| Ended of 'k * 'k list
| Conflict

(** val advance : ('a1 -> 'a1 -> bool) -> 'a1 path -> 'a1 event -> 'a1 path **)

let advance eqb p e =
  match e with
  | Anchor (original, successor) ->
    (match p with
     | Waiting ->
       if eqb successor original
       then Conflict
       else Following (successor, (original :: []))
     | Following (_, _) -> Conflict
     | Ended (_, _) -> Conflict
     | Conflict -> Conflict)
  | Inspect lookup ->
    (match p with
     | Waiting -> Waiting
     | Following (current, earlier) ->
       (match lookup current with
        | Keep -> Following (current, earlier)
        | Removed -> Ended (current, earlier)
        | Move target ->
          if Stdlib.List.exists (eqb target) (current :: earlier)
          then Conflict
          else Following (target, (current :: earlier))
        | Invalid -> Conflict)
     | Ended (last, earlier) -> Ended (last, earlier)
     | Conflict -> Conflict)
