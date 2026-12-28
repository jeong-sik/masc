
val negb : bool -> bool

type ('a, 'b) sum =
| Inl of 'a
| Inr of 'b

val app : 'a1 list -> 'a1 list -> 'a1 list

val eqb : bool -> bool -> bool

module Nat :
 sig
 end

type witness = (bool * int) option

val replacement : bool -> int -> witness -> int -> bool

val named_below : bool -> int -> witness -> int -> int

val split_at : bool -> int -> int -> int -> int

type phase =
| Blank
| Between
| In_turn of int * bool

type row =
| Start
| Admission of int
| End_turn of int * bool
| Reset

type fault =
| Missing_start
| Duplicate_start
| Duplicate_open of int
| Missing_open
| Wrong_turn of int * int
| Claim_after_reset of int

val advance : phase -> row -> (phase, fault) sum

type 't file =
| Empty
| Written of 't option

type ('entry, 'change, 'outcome) event =
| Admit of 'entry
| Finish of int option * 'outcome
| Process_start
| Announce of 'change

type ('t, 'entry, 'change, 'outcome) instruction =
| Begin
| Gap
| Open of 'entry
| Close of 't * 'outcome
| Announced of 'change

val empty_file : 'a1 file -> bool

val schedule :
  ('a1 -> int) -> 'a4 -> 'a4 -> 'a1 file -> bool -> ('a2, 'a3, 'a4) event ->
  ('a1, 'a2, 'a3, 'a4) instruction list

val predecessor : int -> int -> bool -> int option

val count : ('a1 -> int) -> int -> int -> 'a1 list -> int option

val collect :
  ('a1 -> int) -> ('a1 -> int -> int -> 'a2) -> 'a1 list -> int -> int -> 'a2
  list -> 'a2 list

val slices :
  ('a1 -> int) -> ('a1 -> int -> int -> 'a2) -> 'a1 list -> int -> int -> 'a2
  list

type 'job requirement =
| Unchanged
| Remove of 'job
| Shrink of 'job

type ('plan, 'job) directive =
| Recheck
| Seal of 'plan * 'job
| Write_line of 'plan * 'job
| Install of 'plan

val prepare_change : bool -> 'a1 -> 'a2 requirement -> ('a1, 'a2) directive

val sealed : 'a1 -> 'a2 -> bool -> ('a1, 'a2) directive

val recovering : int -> bool

val rewrite_below : int -> int -> int option -> int

val preserve_system : bool -> ('a1 -> bool) -> 'a1 list -> 'a1 list

val before_rejected : ('a1 -> bool) -> 'a1 list -> 'a1 list option

val admitted_offset : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> int -> int option

type 'outcome saved =
| Nothing_saved
| Left_open
| Closing_save of 'outcome

type 'o end_action =
| Seal_exit
| Finish_with of 'o option

val close_at_exit : 'a1 saved -> bool -> 'a1 end_action

val close_at_boot : 'a1 file -> bool -> bool

module Settlement :
 sig
  type closing_save =
  | Saved
  | Saved_leaving_last_round_open
  | Stale
  | Failed

  type exit =
  | Returned_ok
  | Returned_error
  | Raised
  | Cancelled

  module Label :
   sig
    type outcome =
    | Completed
    | Errored
    | Cancelled
    | Save_failed
    | Stale_save
    | Rolled_over
   end

  val of_exception : 'a1 option -> exit

  val after_save : bool -> closing_save option -> Label.outcome

  val ending : exit -> closing_save option -> Label.outcome

  val checkpoint :
    bool -> ('a1 option, 'a2) result -> closing_save * ('a1 option, 'a2)
    result
 end
