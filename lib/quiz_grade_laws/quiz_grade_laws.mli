
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2



val add : int -> int -> int

module Nat :
 sig
  val leb : int -> int -> bool

  val ltb : int -> int -> bool
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val firstn : int -> 'a1 list -> 'a1 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type verdict =
| Correct
| Incorrect
| Skipped
| Awaiting_judgment
| Void

type 'id response =
| Chose of 'id list
| Wrote
| Left_out

type 'id key =
| Choices of 'id list
| Points

val all_in : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool

val same_choices : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool

type worth =
| Worth of verdict
| No_choices

val by_key : ('a1 -> 'a1 -> bool) -> 'a1 response -> 'a1 key -> worth

type judgment =
| Right
| Wrong
| Not_counted

val judged : judgment -> verdict

type 'request line =
| Asked_for of 'request
| Judged of 'request * judgment
| Could_not of 'request
| Objected

val last_judgment : 'a1 line list -> judgment option

val worth_of :
  ('a1 -> 'a1 -> bool) -> 'a1 response -> 'a1 key -> 'a2 line list -> worth

type 'request standing =
| Nothing_asked
| Waits_for of 'request
| Failed_for of 'request
| Settled
| Only_objected

val standing_of : 'a1 line list -> 'a1 standing

type 'request opening =
| Open_it
| While_one_waits of 'request
| Twice

val may_open : bool -> 'a1 line list -> 'a1 opening

val is_waited_for : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 line list -> bool

val wants_a_grade : 'a1 response -> 'a2 line list -> bool

val unheard : 'a1 line list -> bool

type asked =
| It_waits
| It_failed

val once_asked : bool -> asked

type 'request objection =
| Take_it
| Not_answered
| After of 'request

val object_to : bool -> 'a1 line list -> 'a1 objection

val replaces : worth -> verdict -> bool

val replaced :
  ('a1 -> 'a1 -> bool) -> 'a1 response -> 'a1 key -> 'a2 line list -> int

val missed : verdict -> bool

val graded : verdict -> bool

val is_a_try : verdict -> bool

val owed : verdict list -> bool

val streak : verdict list -> int

type tally = { right_ones : int; wrong_ones : int; left_out_ones : int;
               waiting_ones : int; void_ones : int }

val tallied : verdict list -> tally

val in_the_score : tally -> int

val later : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> bool

val first_on_a_later_day :
  ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * verdict) list -> verdict option

val after_a_miss : ('a1 -> 'a1 -> bool) -> ('a1 * verdict) list -> bool option

val recovered : ('a1 -> 'a1 -> bool) -> ('a1 * verdict) list -> bool option

val in_window : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> 'a1 -> bool

val scored_in :
  ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> ('a2 * ('a1 * verdict)) list
  -> ('a2 * verdict) list

val one_more :
  ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * int) list -> ('a1 * int) list

val misses_by_topic :
  ('a1 -> 'a1 -> bool) -> ('a1 * verdict) list -> ('a1 * int) list

val goes_first : ('a1 -> 'a1 -> bool) -> ('a1 * int) -> ('a1 * int) -> bool

val put :
  ('a1 -> 'a1 -> bool) -> ('a1 * int) -> ('a1 * int) list -> ('a1 * int) list

val sorted : ('a1 -> 'a1 -> bool) -> ('a1 * int) list -> ('a1 * int) list

val most_missed :
  ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 -> bool) -> int -> ('a1 * verdict) list
  -> ('a1 * int) list
