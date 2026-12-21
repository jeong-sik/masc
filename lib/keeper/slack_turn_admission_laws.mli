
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

val judge_person : 'a1 writer -> 'a1 verdict

val judge_operator : 'a1 writer -> unit verdict
