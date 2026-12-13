
module Nat =
 struct
 end

(** val twice : int -> int -> int **)

let twice limit n =
  if (<) ((fun x y -> if x <= y then 0 else x - y) limit n) n
  then limit
  else (+) n n

(** val hard_limit : int -> int -> int **)

let hard_limit limit soft =
  twice limit (twice limit soft)

type 'reason verdict =
| Quiet
| Wake
| Refuse of int * 'reason

(** val growing : int -> int -> int -> bool **)

let growing soft before total =
  (&&) ((<) soft total) ((<) before total)

(** val classify :
    int -> int -> int -> int -> (unit -> 'a1 option) -> 'a1 verdict **)

let classify limit soft before total unavailable =
  if growing soft before total
  then (match unavailable () with
        | Some reason ->
          let bound = hard_limit limit soft in
          if (<) bound total then Refuse (bound, reason) else Wake
        | None -> Wake)
  else Quiet
