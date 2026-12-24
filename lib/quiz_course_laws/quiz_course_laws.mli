
val negb : bool -> bool

val app : 'a1 list -> 'a1 list -> 'a1 list

val pred : int -> int

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type ('answer, 'failure, 'name) state =
| Writing
| Asked
| Answered of 'answer
| Failed of 'failure
| Superseded of 'name

val still_writing : ('a1, 'a2, 'a3) state -> bool

val waits_for_an_answer : ('a1, 'a2, 'a3) state -> bool

val when_posed : ('a1, 'a2, 'a3) state -> ('a1, 'a2, 'a3) state option

val when_answered :
  'a1 -> ('a1, 'a2, 'a3) state -> ('a1, 'a2, 'a3) state option

val when_failed : 'a2 -> ('a1, 'a2, 'a3) state -> ('a1, 'a2, 'a3) state option

val when_another_opens : 'a3 -> ('a1, 'a2, 'a3) state -> ('a1, 'a2, 'a3) state

type ('answer, 'failure, 'name) posing =
| Pose_it of ('answer, 'failure, 'name) state
| Too_late
| Anothers_ask
| Under_two_asks
| Posed_before

val may_pose :
  ('a1, 'a2, 'a3) state -> bool option -> bool -> bool -> ('a1, 'a2, 'a3)
  posing

type 'request want =
| The_next_record
| The_questions of 'request
| The_grades
| The_answer

val wanted : ('a1, 'a2, 'a3) state -> 'a4 option -> 'a4 want option

val is_written : 'a1 want -> bool

val is_graded : 'a1 want -> bool

val is_answered : 'a1 want -> bool

val pick :
  ('a2 want -> bool) -> ('a1 -> 'a2 want option) -> 'a1 list -> ('a1 * 'a2
  want) list

val in_order : ('a1 -> 'a2 want option) -> 'a1 list -> ('a1 * 'a2 want) list

val free_to_ask :
  ('a4 -> ('a1, 'a2, 'a3) state) -> ('a4 -> 'a5 -> bool) -> 'a4 list -> 'a5
  list -> 'a5 list

type read_kind =
| A_page
| A_file
| A_piece

val refusal_ends_it : read_kind -> bool

type after_reading =
| Ask_for_questions
| Nothing_to_ask

val when_all_is_read : 'a1 list -> 'a2 list -> after_reading

type 'line once_read =
| The_request of 'line * 'line list
| The_reason of 'line

val with_the_last_read : 'a1 -> 'a1 once_read -> 'a1 list

type scope =
| All
| Open_debt_only

val told : ('a1 -> bool) -> scope -> 'a1 list -> 'a1 list

val drop_half : 'a1 list -> 'a1 list -> 'a1 list

val smaller : 'a1 list -> 'a1 list option

val after_a_refusal :
  ('a1 -> bool) -> 'a1 list -> scope -> 'a2 list -> (scope * 'a2 list) option

type ('item, 'checked, 'reason) looked =
| Unfit of 'reason
| Fits of 'item * 'checked

type ('question, 'reason) written =
| Unreadable of 'reason
| Readable of 'question

type ('item, 'reason) refusal =
| Is_unfit of 'reason
| One_too_many
| Asked_already of 'item
| Is_unreadable of 'reason

type ('item, 'question, 'reason) place =
| Refuse of ('item, 'reason) refusal
| Take of 'item * 'question

val place_of :
  ('a2 -> 'a2 -> bool) -> (int -> 'a1 -> ('a2, 'a3, 'a5) looked) -> (int ->
  'a2 -> 'a3 -> 'a1 -> ('a4, 'a5) written) -> int -> int -> int -> 'a2 list
  -> 'a1 -> ('a2, 'a4, 'a5) place

val choose :
  ('a2 -> 'a2 -> bool) -> (int -> 'a1 -> ('a2, 'a3, 'a5) looked) -> (int ->
  'a2 -> 'a3 -> 'a1 -> ('a4, 'a5) written) -> int -> int -> int -> 'a2 list
  -> 'a1 list -> (int * ('a2, 'a5) refusal) list * ('a2 * 'a4) list

type ending =
| No_question_left
| Too_large_to_ask
| Ask_them

val when_chosen : ('a1 list -> bool) -> 'a1 list -> ending
