
module Nat =
 struct
 end

type 'a slot =
| Unfilled
| Filled of 'a

(** val settle_slot : 'a1 slot -> ('a1 -> 'a1 option) -> 'a1 slot **)

let settle_slot old follow =
  match old with
  | Unfilled -> Unfilled
  | Filled v ->
    (match follow v with
     | Some next -> Filled next
     | None -> Unfilled)

(** val display_next : int -> int -> int **)

let display_next limit shown =
  if (<=) limit shown then limit else Stdlib.Int.succ shown

(** val cache_allowed : bool -> bool -> bool **)

let cache_allowed =
  (&&)
