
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

type ('k, 's, 'c) sender =
| Sent_by_keeper of 'k
| Sent_by_session of 's
| Sent_by_route of 'c * bool

type ('k, 's, 'c) spoken_by =
| By_keeper of 'k
| By_session of 's
| By_guest of 'c
| By_owner_account of 'c
| By_account of 'c
| By_owner

val spoken_by_of :
  ('a2, 'a3, 'a4) sender -> 'a1 writer -> ('a2, 'a3, 'a4) spoken_by

val person_of : 'a1 writer -> 'a1 option
