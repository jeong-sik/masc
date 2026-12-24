
val sub : int -> int -> int

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type 'text word =
| Slot
| Cursor
| Limit
| Beside_a_slot of 'text
| Unknown_word of 'text

type 'text refusal =
| Pages_a_list
| Goes_with_a_slot of 'text
| Not_of_a_restore of 'text
| Not_of_a_list of 'text
| Not_of_a_delete of 'text word
| Not_of_a_save of 'text word
| Names_nothing
| Names_several

type ('text, 'value) restore_asked =
| Restores of 'value
| Lists of 'value option * 'value option
| Restore_refused of 'text refusal

type ('text, 'value) delete_asked =
| Deletes of 'value
| Delete_refused of 'text refusal

type ('text, 'value) save_asked =
| Saves_as of 'value option
| Save_refused of 'text refusal

val value_of : ('a1 word -> bool) -> ('a1 word * 'a2) list -> 'a2 option

val is_slot : 'a1 word -> bool

val is_cursor : 'a1 word -> bool

val is_limit : 'a1 word -> bool

val first_refused :
  ('a1 word -> 'a1 refusal option) -> ('a1 word * 'a2) list -> 'a1 refusal
  option

val stray_in_a_restore : 'a1 word -> 'a1 refusal option

val stray_in_a_list : 'a1 word -> 'a1 refusal option

val stray_in_a_delete : 'a1 word -> 'a1 refusal option

val stray_in_a_save : 'a1 word -> 'a1 refusal option

val restore_call : ('a1 word * 'a2) list -> ('a1, 'a2) restore_asked

val delete_call : ('a1 word * 'a2) list -> ('a1, 'a2) delete_asked

val save_call : ('a1 word * 'a2) list -> ('a1, 'a2) save_asked

type 'reason counted =
| Counted of int
| Not_counted of 'reason

type 'reason room =
| Fits
| Is_full of int * int
| Cannot_tell of 'reason

val room_for : bool -> int -> (unit -> 'a1 counted) -> 'a1 room

val callers_own : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 -> 'a1 option

val counting : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list

val first_of : ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> 'a1 list -> 'a1 option

val later :
  ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> 'a2 option -> 'a1 list -> 'a1 list

val next_rows :
  ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> int -> 'a2 option -> 'a1 list ->
  'a1 list * 'a2 option

val page :
  ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> 'a2 option -> int -> 'a1 list ->
  'a1 list * 'a2 option
