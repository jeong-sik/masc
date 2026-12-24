
type 'name slot =
| Named of 'name
| Current_autosave
| Previous_autosave

val callers_own : 'a1 slot -> 'a1 option

type consent =
| Keep_previous_autosave
| Discard_previous_autosave

type 'held discard = { previous : 'held; current : 'held }

val would_lose :
  consent -> (unit -> 'a1 option) -> (unit -> 'a1 option) -> 'a1 discard
  option

val restore_would_lose :
  'a1 slot -> (unit -> bool) -> consent -> (unit -> 'a2 option) -> (unit ->
  'a2 option) -> 'a2 discard option

type 'held objection =
| Slot_saved_again
| Previous_replaced
| Would_discard of 'held discard

val restore_objection :
  'a1 slot -> bool -> bool -> consent -> (unit -> 'a2 option) -> (unit -> 'a2
  option) -> 'a2 objection option

type notes = { kept : bool; marked : bool }

val first_notes : 'a1 slot option -> notes

type deed =
| Keep_autosave
| Write_autosave
| Set_mark
| Drop_mark

type 'answer plan =
| Say of notes * 'answer
| Try of notes * deed * 'answer plan * (string -> 'answer plan)

val unmarked : notes -> notes

val drop_mark : notes -> (string option -> 'a1) -> 'a1 plan

val leave : notes -> string option plan

val before_restore : notes -> 'a1 slot -> string option plan

type autosave =
| Saved
| Exited
| Exited_still_marked of string
| Not_kept of string * string option
| Not_written of string * string option
| Saved_not_marked of string

val write_autosave : notes -> autosave plan

val after_run : notes -> bool -> autosave plan

type start =
| Already_running
| Nothing_to_resume
| Resume_autosave

val at_start : bool -> (unit -> bool) -> (unit -> bool) -> start
