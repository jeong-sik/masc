
val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2

val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
 end

val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list

val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1

val forallb : ('a1 -> bool) -> 'a1 list -> bool

type dialog_member =
| No_dialog
| A_dialog
| Not_a_dialog

type said =
| A_receipt of bool * dialog_member
| Null
| Another_value

type resolution =
| Transient
| Permanent

type refusable_gesture =
| Click
| Double_click
| Drag_and_drop

type thrown =
| Target_not_resolved of resolution
| Another_error

type reach =
| Page_scope
| Space_scope

type pending = { generation : string; command_id : string;
                 page_label : string; scope : reach }

type origin =
| By_agent
| Origin_unknown

type page = { space : int; label : string option; target : string;
              opened : origin }

type binding = { of_command : string; of_generation : string; at_step : 
                 int; source : page; current : page }

type 'why unreleased =
| Receipt_with_dialog
| Void_answer
| Undeclared_answer
| Never_returned
| Native_window_unconfirmed of 'why
| Conflicting_evidence

type ('completion, 'why) step_answer =
| Receipt_without_dialog
| Native_window_tail of 'completion
| Refused_before_press of resolution
| Unreleased of 'why unreleased

val answer_of_said : said -> ('a1, 'a2) step_answer

val answer_of_error :
  refusable_gesture option -> thrown -> ('a1, 'a2) step_answer

type 'completion evidence =
| Receipt_step of int
| Window_step of 'completion

type 'completion proof =
| Released_by_receipts of int list
| Completed_by_evidence of 'completion evidence list

type 'completion settled =
| No_hold
| Released of 'completion proof

type 'why doubt = { index : int; answer : 'why unreleased }

type 'why unconfirmed =
| Step_not_released of 'why doubt
| Held_by_script_report

type ('completion, 'why) verdict =
| Settled of 'completion settled
| Unconfirmed of 'why unconfirmed

val stricter :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) step_answer -> ('a1, 'a2) step_answer ->
  ('a1, 'a2) step_answer

val put_answer :
  ('a1 -> 'a1 -> bool) -> int -> ('a1, 'a2) step_answer -> (int * ('a1, 'a2)
  step_answer) list -> (int * ('a1, 'a2) step_answer) list

val one_each :
  ('a1 -> 'a1 -> bool) -> (int * ('a1, 'a2) step_answer) list -> (int * ('a1,
  'a2) step_answer) list

val same_text : string option -> string option -> bool

val same_origin : origin -> origin -> bool

val same_page : page -> page -> bool

val same_command : binding -> binding -> bool

type ('completion, 'why) reading =
| Clear of 'completion evidence list
| Doubtful of 'why doubt

val and_then : 'a1 evidence -> ('a1, 'a2) reading -> ('a1, 'a2) reading

val read_steps :
  ('a1 -> binding) -> binding option -> (int * ('a1, 'a2) step_answer) list
  -> ('a1, 'a2) reading

val receipts_only : 'a1 evidence list -> int list option

val judge :
  ('a1 -> 'a1 -> bool) -> ('a1 -> binding) -> (int * ('a1, 'a2) step_answer)
  list -> ('a1, 'a2) verdict

type ('completion, 'why) report =
| Agreed of ('completion, 'why) verdict
| Contradicted of 'why unconfirmed

val heard :
  ('a1 -> 'a1 -> bool) -> ('a1 -> binding) -> bool -> (int * ('a1, 'a2)
  step_answer) list -> (int * ('a1, 'a2) step_answer) option -> ('a1, 'a2)
  report

type readiness =
| Command_settled
| Release_uncertain of pending

type state =
| Available of readiness
| Pending of pending * readiness

val begin_holding : state -> pending -> state

val says_settled : state -> bool

val windows_of : 'a1 settled -> 'a1 list

val closes : ('a1 -> binding) -> int -> pending -> 'a1 -> bool

type settlement =
| Now of state
| Another_input
| Not_its_evidence

val settle :
  ('a1 -> binding) -> int -> state -> string -> 'a1 settled -> settlement

val at_first : state
