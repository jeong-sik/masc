
val negb : bool -> bool



val enabled :
  ('a1 -> 'a2 -> bool) -> ('a1 -> 'a1 list list) -> 'a2 -> 'a1 -> bool

val replay :
  ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a1 list list) ->
  'a2 -> 'a1 list -> 'a2 option

val certify :
  ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a1 list list) ->
  'a2 -> 'a1 list -> 'a1 list -> bool

module Notification :
 sig
  type update =
  | Spent
  | Wait of int
  | Fire

  val receive : int -> update
 end

module Opening :
 sig
  type 'k evidence = { withdrawn : 'k list; touched : 'k list;
                       gained : 'k list; reported_premises : 'k list;
                       missing : 'k list }

  val withdrawn : 'a1 evidence -> 'a1 list

  val touched : 'a1 evidence -> 'a1 list

  val gained : 'a1 evidence -> 'a1 list

  val reported_premises : 'a1 evidence -> 'a1 list

  val missing : 'a1 evidence -> 'a1 list

  val mark : ('a1 -> 'a2 -> 'a2) -> 'a2 -> 'a1 list -> 'a2

  val undo :
    ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a2 -> 'a2) -> 'a2 -> 'a1 evidence -> 'a2

  val candidate :
    ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a2 -> 'a2) -> 'a2 -> 'a1 evidence list ->
    'a2
 end

module Frontier :
 sig
  val external_root : ('a1 -> bool) -> ('a1 -> bool) -> 'a1 -> bool
 end

module Seen :
 sig
  type 't limit =
  | Exact of 't
  | At_most of 't

  val accepts : ('a1 -> 'a1 -> bool) -> 'a1 limit option -> 'a1 -> bool

  val touch : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1

  val rewind : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 limit -> 'a1 limit option
 end

module Witness :
 sig
  val prior : 'a1 -> 'a1 option -> 'a1

  val restore :
    ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 option
    -> 'a1 Seen.limit option
 end

module Missing :
 sig
  val mark : ('a1 -> 'a2 -> 'a2) -> ('a1 -> bool) -> 'a2 -> 'a1 -> 'a2

  val collect :
    ('a1 -> 'a2 -> 'a2) -> ('a1 -> bool) -> ('a3 -> 'a1 list) -> 'a2 -> 'a3
    list -> 'a2
 end
