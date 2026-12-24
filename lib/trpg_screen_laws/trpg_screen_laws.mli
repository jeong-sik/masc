
val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
 end

type ('name, 'reason) served =
| Readable of 'name * int * int
| Unreadable of 'reason

type ('name, 'reason) message =
| Problem of 'reason
| Table of 'name * int * int
| List_changed of int
| Frames of int * int

type ('name, 'reason) page = { told : 'name option; told_list : int;
                               problem : 'reason option; shown : int;
                               just_opened : bool }

val opened : int -> ('a1, 'a2) page

val is_named : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) page -> 'a1 -> bool

val head :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) page -> 'a1 -> int -> int -> ('a1, 'a2)
  message list

val had : ('a1 -> 'a1 -> bool) -> ('a1, 'a2) page -> 'a1 -> int -> int

val tail : int -> ('a1, 'a2) page -> int -> int -> ('a1, 'a2) message list

val is_shown : ('a2 -> 'a2 -> bool) -> ('a1, 'a2) page -> 'a2 -> bool

val follow :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> int -> ('a1, 'a2) page ->
  ('a1, 'a2) served -> ('a1, 'a2) page * ('a1, 'a2) message list
