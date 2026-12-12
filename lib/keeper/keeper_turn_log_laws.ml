
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
 end

type witness = (bool * int) option

(** val replacement : bool -> int -> witness -> int -> bool **)

let replacement same_trace point opening through =
  (||) ((||) (negb same_trace) ((<) through point))
    (match opening with
     | Some p ->
       let (same, baseline) = p in (||) (negb same) ((<) through baseline)
     | None -> false)

(** val named_below : bool -> int -> witness -> int -> int **)

let named_below same_trace point opening through =
  if replacement same_trace point opening through then 0 else point

(** val split_at : bool -> int -> int -> int -> int **)

let split_at reset start baseline through =
  if reset
  then through
  else Stdlib.Int.max start (Stdlib.Int.min baseline through)
