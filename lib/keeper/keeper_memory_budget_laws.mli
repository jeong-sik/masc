
module Nat :
 sig
 end

val twice : int -> int -> int

val hard_limit : int -> int -> int

type 'reason verdict =
| Quiet
| Wake
| Refuse of int * 'reason

val growing : int -> int -> int -> bool

val classify : int -> int -> int -> int -> (unit -> 'a1 option) -> 'a1 verdict

module Routing :
 sig
  type ('workspace, 'dir, 'table) registry =
    'workspace -> ('dir * 'table) option

  val select :
    ('a2 -> 'a2 -> bool) -> ('a1, 'a2, 'a4) registry -> ('a4 -> 'a3 -> bool)
    -> 'a1 -> 'a2 -> 'a3 -> 'a4 option
 end
