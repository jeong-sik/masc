
val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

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
