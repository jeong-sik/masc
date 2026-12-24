
type 'p writer =
| Allowed of 'p
| Guest
| Refused
| Zone_unreadable
| Links_off
| No_environment
| Not_slack

type reason =
| Invocation_not_allowed
| Authorization_uncertain

type 'r verdict =
| Run of 'r
| Run_guest_turn
| Refuse of reason

(** val judge_person : 'a1 writer -> 'a1 verdict **)

let judge_person = function
| Allowed p -> Run p
| Guest -> Run_guest_turn
| Refused -> Refuse Invocation_not_allowed
| Zone_unreadable -> Refuse Authorization_uncertain
| Links_off -> Refuse Invocation_not_allowed
| No_environment -> Refuse Authorization_uncertain
| Not_slack -> Refuse Invocation_not_allowed

(** val judge_operator : 'a1 writer -> unit verdict **)

let judge_operator = function
| Allowed _ -> Run ()
| Guest -> Run_guest_turn
| Refused -> Refuse Invocation_not_allowed
| Zone_unreadable -> Refuse Authorization_uncertain
| Links_off -> Run ()
| No_environment -> Refuse Authorization_uncertain
| Not_slack -> Run ()
