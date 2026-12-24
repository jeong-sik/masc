
val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
 end

val existsb : ('a1 -> bool) -> 'a1 list -> bool

type ('k, 'p) waiter = { who : int; wants : 'k; has : int list; wake : 'p }

type ('k, 'p) lines = { holders : ('k * int) list;
                        standing : ('k, 'p) waiter list }

val nobody : ('a1, 'a2) lines

val holder_of : ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * int) list -> int option

val without_file :
  ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * int) list -> ('a1 * int) list

val first_wanting :
  ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) waiter list -> (('a1, 'a2)
  waiter * ('a1, 'a2) waiter list) option

val without_turn : int -> ('a1, 'a2) waiter list -> ('a1, 'a2) waiter list

val shares : int list -> int list -> bool

val first_having :
  int list -> ('a1, 'a2) waiter list -> (('a1, 'a2) waiter * ('a1, 'a2)
  waiter list) option

val waited_for :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) waiter list -> ('a1 * int) list -> int
  list -> ('a1, 'a2) waiter list -> int list

val closes_a_circle :
  ('a1 -> 'a1 -> bool) -> int list -> int -> ('a1, 'a2) lines -> bool

type answer =
| Taken
| Stands
| Refused

val ask :
  ('a1 -> 'a1 -> bool) -> int -> int list -> 'a1 -> 'a2 -> ('a1, 'a2) lines
  -> answer * ('a1, 'a2) lines

val ask_without_waiting :
  ('a1 -> 'a1 -> bool) -> int -> 'a1 -> ('a1, 'a2) lines -> ('a1, 'a2) lines
  option

val leave :
  ('a1 -> 'a1 -> bool) -> int -> 'a1 -> ('a1, 'a2) lines -> ('a1, 'a2) waiter
  option * ('a1, 'a2) lines
