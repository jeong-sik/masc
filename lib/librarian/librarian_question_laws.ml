
module Nat =
 struct
 end

(** val number : int -> int -> int **)

let number limit last =
  if (<) last limit then Stdlib.Int.succ last else Stdlib.Int.succ 0

(** val current : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> bool **)

let current same =
  same

type 'a change =
| Keep
| Start of 'a
| Cancel
| Replace of 'a

(** val follow :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> 'a1 change **)

let follow same before after =
  match before with
  | Some was ->
    (match after with
     | Some now -> if current same was now then Keep else Replace now
     | None -> Cancel)
  | None -> (match after with
             | Some now -> Start now
             | None -> Keep)
