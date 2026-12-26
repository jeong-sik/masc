
val negb : bool -> bool



type ('name, 'heading, 'words) line = { key : 'name; sort : 'heading;
                                        needs : 'name list; text : 'words }

val keys : ('a1, 'a2, 'a3) line list -> 'a1 list

val among : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool

val line_of :
  ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2, 'a3) line list -> ('a1, 'a2, 'a3)
  line option

type 'name ordering =
| Ordered of 'name list
| Twice of 'name
| Missing of 'name * 'name
| Circle of 'name list

val twice :
  ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1, 'a2, 'a3) line list -> 'a1 option

val missing :
  ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1, 'a2, 'a3) line list ->
  ('a1 * 'a1) option

type 'name walk =
| Placed of 'name list
| Round of 'name list

val each : ('a1 -> 'a1 list -> 'a1 walk) -> 'a1 list -> 'a1 list -> 'a1 walk

val back_to : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> 'a1 list

val place :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2, 'a3) line list -> int -> 'a1 list -> 'a1
  -> 'a1 list -> 'a1 walk

val order : ('a1 -> 'a1 -> bool) -> ('a1, 'a2, 'a3) line list -> 'a1 ordering

type ('name, 'heading, 'words) change =
| Put of ('name, 'heading, 'words) line
| Drop of 'name

type ('name, 'heading, 'words) amended =
| Amended of ('name, 'heading, 'words) line list
| Not_there of 'name

val without :
  ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2, 'a3) line list -> ('a1, 'a2, 'a3)
  line list

val put :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2, 'a3) line -> ('a1, 'a2, 'a3) line list
  -> ('a1, 'a2, 'a3) line list

val amend :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2, 'a3) change list -> ('a1, 'a2, 'a3) line
  list -> ('a1, 'a2, 'a3) amended

val along :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2, 'a3) line list -> int -> 'a1 list -> 'a1
  list -> 'a1 list

val under :
  ('a2 -> bool) -> ('a1, 'a2, 'a3) line list -> ('a1, 'a2, 'a3) line list

val arrived :
  ('a1 -> 'a1 -> bool) -> ('a2 -> bool) -> ('a1, 'a2, 'a3) line list -> ('a1,
  'a2, 'a3) line list -> 'a1 list

val in_place_of :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2, 'a3) line list -> ('a1, 'a2, 'a3) line
  -> ('a1, 'a2, 'a3) line

val pushed :
  ('a1 -> 'a1 -> bool) -> int -> 'a1 list -> ('a1, 'a2, 'a3) line list -> 'a1
  list

val hangs_on :
  ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1, 'a2, 'a3) line -> bool

val unmoved :
  ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1, 'a2, 'a3) line list -> ('a1, 'a2,
  'a3) line list

val take :
  ('a1 -> 'a1 -> bool) -> ('a2 -> bool) -> ('a1, 'a2, 'a3) line list -> ('a1,
  'a2, 'a3) line list -> ('a1, 'a2, 'a3) line list * 'a1 list

type ('name, 'heading, 'words) telling = { asked : ('name, 'heading, 'words)
                                                   line list;
                                           followed : ('name, 'heading,
                                                      'words) line list;
                                           unasked : ('name, 'heading,
                                                     'words) line list }

val told :
  ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1, 'a2, 'a3) line list -> ('a1, 'a2,
  'a3) telling
