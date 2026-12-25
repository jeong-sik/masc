
type review =
| Person_only
| Judge_first

type lane =
| Workspace_lane
| External_service_lane

type operation =
| Scoped of review
| Plain of lane

type mode =
| Manual
| Auto_judge
| Always_allow

type decider =
| A_person
| The_judge
| A_standing_rule

type 'person answer =
| Answered_by_person of 'person
| Answered_by_judge

val asked_as : bool -> review

val mode_lets_judge_review : mode option -> bool

val judge_mode : mode option -> bool

val judge_takes : mode option -> mode option -> operation -> bool

val modes_decide : operation -> bool

val answer_of : review -> decider -> 'a1 option -> bool -> 'a1 answer option

val still_answers : review -> 'a1 answer -> bool

val same_answer : ('a1 -> 'a1 -> bool) -> 'a1 answer -> 'a1 answer -> bool

val may_spend :
  ('a1 -> 'a1 -> bool) -> operation -> 'a1 answer option -> 'a1 answer option
  -> bool -> bool

type standing =
| Eligible
| Ineligible
| Unverified

type refusal =
| Not_applicable
| Changed
| Not_verified

val objection : standing -> refusal option

type ('receipt, 'problem) spending =
| Spent_now of 'receipt
| Spent_before
| Not_this_one
| Could_not_spend of 'problem

type ('receipt, 'problem) verdict =
| Runs of 'receipt
| Refused of refusal
| Unavailable of 'problem

val attempt :
  (unit -> standing) -> (unit -> ('a1, 'a2) spending) -> (unit -> standing)
  -> ('a1, 'a2) verdict

type errand =
| Host_call
| Host_post
| Reviewed_call
| Unnamed_call

val may_share : errand -> errand -> bool

val first_answer : ('a1 -> bool) -> (unit -> 'a1) list -> (unit -> 'a1) -> 'a1
