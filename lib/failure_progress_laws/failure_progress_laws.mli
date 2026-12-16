
val negb : bool -> bool



val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

type 'a items =
| Items of 'a * 'a list

val named : 'a1 items -> 'a1 list

val keys : ('a1 -> 'a2) -> 'a1 items -> 'a2 list

type 'a progress =
| First
| Shrunk
| Not_shrinking of 'a items
| Unread

type 'a entry =
| Cleared
| Counted of 'a items
| Uncounted

type 'a record =
| Record_unread
| Record_read of 'a entry list

val mem : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool

val subset : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool

val proper_subset : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool

val classify :
  ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> 'a1 items option -> 'a1 items ->
  'a1 progress

val next_baseline : 'a1 items option -> 'a1 entry -> 'a1 items option

val baseline : 'a1 entry list -> 'a1 items option

val progress_of :
  ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> 'a1 record -> 'a1 items -> 'a1
  progress

val entry_of : 'a1 items -> 'a1 progress -> 'a1 entry
