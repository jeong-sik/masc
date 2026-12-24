
(** val add : int -> int -> int **)

let rec add = (+)



module Nat =
 struct
 end

type budget = { left_over : int; counted : int }

(** val spend : int -> int -> int -> budget -> bool * budget **)

let spend cost most now has =
  let left =
    Stdlib.min most
      (add has.left_over ((fun n m -> Stdlib.max 0 (n-m)) now has.counted))
  in
  if (<=) cost left
  then (true, { left_over = ((fun n m -> Stdlib.max 0 (n-m)) left cost);
         counted = now })
  else (false, { left_over = left; counted = now })

(** val retry : int -> int -> int -> bool -> int -> int * int **)

let retry first longest next healthy asked =
  let next0 = if healthy then first else next in
  ((Stdlib.max first (Stdlib.min longest (Stdlib.max next0 asked))),
  (Stdlib.min longest (add next0 next0)))
