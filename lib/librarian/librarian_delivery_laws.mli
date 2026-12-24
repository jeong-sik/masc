
val negb : bool -> bool



module Nat :
 sig
 end

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val seek :
  ('a1 -> bool) -> 'a1 list -> 'a1 list -> (('a1 list * 'a1) * 'a1 list)
  option

val select : ('a1 -> bool) -> 'a1 list -> (('a1 list * 'a1) * 'a1 list) option

val pending : ('a1 -> bool) -> bool -> 'a1 list -> bool

val read_through :
  ('a1 -> 'a2 option) -> ('a1 * 'a2) list -> 'a1 list -> ('a1 * 'a2) list

val successful_after : ('a1 -> 'a2 option) -> 'a1 list -> ('a1 * 'a2) list

type tail_read =
| Ends_at of int
| Rejected_at of int
| Cannot_read
| No_log

type verdict =
| Revalidate
| Wrong_line
| Repair
| Retry

val same_line : int -> int -> int -> bool

val tail_check : int -> int -> tail_read -> verdict

type ('m, 'd) stop =
| Exhausted
| Unknown of int * int * 'm * 'm
| Bad of int * int * 'm * 'd

type ('s, 'm, 'd) passage =
| Finished
| Question of 's list * 's * 's list
| Record_gap of int * int * 'm * 'm
| Require_operator of int * int * 'm * 'd

val at_stop : ('a2, 'a3) stop -> ('a1, 'a2, 'a3) passage

val dispatch :
  ('a1 -> bool) -> 'a1 list -> ('a2, 'a3) stop -> ('a1, 'a2, 'a3) passage

val retained : tail_read -> int -> bool

val confirm : tail_read -> int -> bool -> bool -> bool

val confirm_window : tail_read -> bool -> int option -> bool

type 'file diagnosis =
| Different of 'file
| Lost_position of int * int
| No_fault

type 'file restart =
| Begin_file of 'file * 'file
| Begin_again of int * int
| Check_again
| Refuse

val recover :
  ('a1 -> 'a1 -> bool) -> 'a1 -> int -> 'a1 -> 'a1 -> int -> 'a1 diagnosis ->
  'a1 restart

val still_lost : int -> int -> 'a1 diagnosis -> bool

val seal_position : int -> int -> 'a1 diagnosis -> bool -> int -> bool

val number_after : int -> int -> int option

type boundary =
| Complete
| Partial of bool

val progression : int -> int -> int -> boundary -> bool

type conversation =
| Goes_on
| Starts_over
| Ended

val update : 'a1 option -> 'a1 option -> 'a1 option

val shown_work : conversation -> 'a1 option -> 'a1 option

val left_work : conversation -> 'a1 option -> 'a1 option -> 'a1 option

val ends_range : bool -> bool -> bool

val follow :
  ('a1 -> bool) -> ('a1 -> bool) -> bool -> conversation -> 'a1 list ->
  conversation

val conversation_of :
  ('a1 -> bool) -> ('a1 -> bool) -> 'a1 list -> conversation

type ('file, 'mark, 'within, 'text) position = { identity : 'file;
                                                 offset : int;
                                                 through : (int * 'within)
                                                           option;
                                                 covered : 'mark;
                                                 working : 'text option }

type ('file, 'mark, 'within, 'text) movement =
| Keep of 'text option
| Move of int * 'within * int * 'mark * boundary * conversation * 'text option
| Restart of 'file * 'mark

val move :
  ('a1, 'a2, 'a3, 'a4) position -> ('a1, 'a2, 'a3, 'a4) movement -> ('a1,
  'a2, 'a3, 'a4) position option

type ('f, 'm) cause =
| Content
| Unknown_span of 'm
| Refused_line of int
| Replaced of 'f * 'f
| Cut of int

val allows_pass :
  ('a2 -> 'a2 -> bool) -> ('a1, 'a2) cause -> int -> 'a2 -> boundary -> bool

val allows_restart :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) cause -> 'a1 -> int -> 'a1 -> bool

val item_advanced : bool -> bool -> int -> int -> bool

type resolution =
| Recorded
| Did_not_land
| Diverged

val resolve : int -> int -> int -> bool -> bool -> resolution

type 'row observation =
| Unconfirmed
| Unreadable
| Empty
| Synced_row of int * int * 'row

type 'row acknowledgement =
| Committed of int
| Need_boot
| Broken
| Conflict of 'row option

val same_previous : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> bool

val reconcile :
  ('a1 -> 'a1 -> bool) -> int -> 'a1 option -> 'a1 -> 'a1 observation -> 'a1
  acknowledgement
